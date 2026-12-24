import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../ble/mtu_manager.dart';
import '../utils/sdk_log.dart';
import 'json_object_framer.dart';

/// AT(JSON) protocol transport over BLE (GATT) for SenseCraft Voice Clip
/// devices.
///
/// Spec summary:
/// - App writes AT commands to the *command* characteristic (Write or
///   WriteWithoutResponse).
/// - Device pushes JSON responses / progress on the *response* characteristic
///   (Notify), possibly chunked across multiple notifications.
///
/// Higher layers reassemble complete JSON objects via [_JsonObjectFramer] and
/// match each command with its reply through a serial send queue.
class AtTransport {
  final BluetoothCharacteristic commandRx;
  final BluetoothCharacteristic responseTx;
  final MtuManager mtu;

  AtTransport({
    required this.commandRx,
    required this.responseTx,
    required this.mtu,
  }) {
    // The OS can reuse the remote ID and characteristic handles after OTA.
    // Never let a listener or a queued command follow them to the next link.
    _incoming = _buildJsonStream()
        .listen(_messages.add, onError: _messages.addError, onDone: _close);
    unawaited(commandRx.device.connectionState
        .firstWhere((s) => s == BluetoothConnectionState.disconnected)
        .then<void>((_) => _close(), onError: (Object _) => _close()));
  }

  final _messages = StreamController<Map<String, dynamic>>.broadcast();
  late final StreamSubscription<Map<String, dynamic>> _incoming;

  void _close() {
    if (_messages.isClosed) return;
    unawaited(_messages.close());
    unawaited(_incoming.cancel());
  }

  /// Raw notify bytes on the response characteristic (chunked JSON).
  Stream<List<int>> get responseNotifyBytes => responseTx.onValueReceived;

  /// Broadcast stream of complete JSON objects parsed from notify traffic.
  ///
  /// Broadcast because the SDK has both long-lived listeners (UI / state) and
  /// short-lived per-command waiters; a single-subscription stream would throw
  /// `Bad state: Stream has already been listened to.`.
  Stream<Map<String, dynamic>> get jsonMessages => _messages.stream;

  final _SerialQueue _sendQueue = _SerialQueue();

  bool _desynchronized = false;

  /// Legacy audio and bulk commands are blocked even when connected to 1.0.
  static void checkControl(String command, int attPayload) {
    final m = RegExp(r'^AT\+([a-zA-Z0-9_]+)([=?].*)?$', caseSensitive: false)
        .firstMatch(command);
    if (m == null ||
        RegExp(r'[\x00\r\n]').hasMatch(command) ||
        utf8.encode(command).length > min(attPayload, 255)) {
      throw const FormatException('Invalid or oversized control command');
    }
    final name = m.group(1)!.toUpperCase();
    final arg = (m.group(2) ?? '').toUpperCase();
    if (const {
          'DOWNLOAD',
          'LIST',
          'MARKS',
          'UDP',
          'RTC',
          'STREAM',
          'VIS',
          'AUDIOVIS',
          'AP',
          'WSTA',
          'WIFICFG'
        }.contains(name) ||
        name == 'START' && arg.contains('RTC') ||
        name == 'CFG' && arg.startsWith('=B,P,') ||
        name == 'WIFI' && arg != '=OFF' ||
        name == 'PAIR' && arg != '?') {
      throw UnsupportedError('Use direct Wi-Fi DTLS upload');
    }
  }

  Future<Map<String, dynamic>> send(
    String atCommand, {
    Duration timeout = const Duration(seconds: 5),
    bool withoutResponse = false,
    Duration interChunkDelay = const Duration(milliseconds: 16),
  }) =>
      _sendQueue.run(() => _sendOne(atCommand, timeout, withoutResponse));

  /// Hold this link's queue until the entire transaction has completed.
  /// No commit is sent if any segment fails. The device discards stale staging.
  Future<Map<String, dynamic>> transaction(List<String> commands) {
    final snapshot = List<String>.unmodifiable(commands);
    if (snapshot.isEmpty) throw ArgumentError('Empty transaction');
    for (final c in snapshot) {
      checkControl(c, mtu.payloadSize);
    }
    return _sendQueue.run(() async {
      late Map<String, dynamic> reply;
      for (final c in snapshot) {
        reply = await _sendOne(c, const Duration(seconds: 8), false);
        if (reply['ok'] != true) break;
      }
      return reply;
    });
  }

  Future<Map<String, dynamic>> _sendOne(
      String atCommand, Duration timeout, bool withoutResponse) async {
    checkControl(atCommand, mtu.payloadSize);
    if (_messages.isClosed || !commandRx.device.isConnected) {
      throw StateError('Control link closed');
    }
    if (_desynchronized) {
      throw StateError('Reconnect after AT timeout');
    }
    final completer = Completer<Map<String, dynamic>>();
    // A disconnect can race the platform write before the waiter is awaited.
    completer.future.ignore();
    late final StreamSubscription<Map<String, dynamic>> sub;

    final name =
        atCommand.substring(3).split(RegExp('[=?]')).first.toUpperCase();
    sub = jsonMessages.listen((m) {
      if (_isSyntheticFramerFailure(m) ||
          _isEventMessage(m) ||
          m['ok'] is! bool) {
        return;
      }
      final tag = _responseCmdTag(m);
      if (tag != null && tag != name && tag != 'AT+$name') return;
      if (name != 'GSTAT' && looksLikeGstatOkReply(m)) return;
      if (name == 'GSTAT' && m['ok'] == true && !looksLikeGstatOkReply(m)) {
        return;
      }
      if (name == 'STOP' && !isStopAckShape(m)) return;
      if (!completer.isCompleted) completer.complete(m);
      sub.cancel();
    }, onDone: () {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Control link closed'));
      }
    }, onError: (Object e, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(e, st);
      sub.cancel();
    });

    final writeSw = Stopwatch()..start();
    try {
      await _writeCommand(atCommand, withoutResponse: withoutResponse);
      _logAtWriteTiming(atCommand, writeSw.elapsed, withoutResponse);
      final replySw = Stopwatch()..start();
      final reply = await completer.future.timeout(timeout, onTimeout: () {
        throw TimeoutException('AT+$name timed out', timeout);
      });
      _logAtReplyTiming(atCommand, replySw.elapsed);
      return reply;
    } catch (_) {
      // Legacy replies lack correlation IDs. A late reply must never
      // acknowledge another segment after an ambiguous write or timeout.
      _desynchronized = true;
      if (!_messages.isClosed && commandRx.device.isConnected) {
        unawaited(commandRx.device.disconnect().catchError((_) {}));
      }
      rethrow;
    } finally {
      await sub.cancel();
    }
  }

  static bool _shouldLogAtTiming(String atCommand, Duration elapsed) {
    if (elapsed >= const Duration(milliseconds: 200)) return true;
    final upper = atCommand.toUpperCase();
    return upper.startsWith('AT+CANCEL') ||
        upper.startsWith('AT+START') ||
        upper.startsWith('AT+STOP') ||
        upper.startsWith('AT+PAUSE') ||
        upper.startsWith('AT+RESUME') ||
        upper.startsWith('AT+WIFI') ||
        upper.startsWith('AT+GSTAT');
  }

  static String commandForLog(String atCommand) {
    final m = RegExp(r'^AT\+[a-zA-Z0-9_]+', caseSensitive: false)
        .firstMatch(atCommand);
    if (m == null) return 'AT';
    return m.group(0)! + (atCommand.contains('=') ? '=…' : '');
  }

  static void _logAtWriteTiming(
    String atCommand,
    Duration elapsed,
    bool withoutResponse,
  ) {
    if (!_shouldLogAtTiming(atCommand, elapsed)) return;
    final msg =
        'AT TX write ${commandForLog(atCommand)} took ${elapsed.inMilliseconds}ms '
        '(withoutResponse=$withoutResponse)';
    if (elapsed >= const Duration(milliseconds: 500)) {
      SdkLog.w(msg);
    } else {
      SdkLog.i(msg);
    }
  }

  static void _logAtReplyTiming(String atCommand, Duration elapsed) {
    if (!_shouldLogAtTiming(atCommand, elapsed)) return;
    final msg =
        'AT RX reply ${commandForLog(atCommand)} took ${elapsed.inMilliseconds}ms '
        'after write';
    if (elapsed >= const Duration(seconds: 2)) {
      SdkLog.w(msg);
    } else {
      SdkLog.i(msg);
    }
  }

  static bool _hasSession(Map<String, dynamic> m) {
    if ((m['session'] ?? '').toString().trim().isNotEmpty) return true;
    final data = m['data'];
    if (data is Map && (data['session'] ?? '').toString().trim().isNotEmpty) {
      return true;
    }
    return false;
  }

  /// Distinguish a real AT+STOP ack from stray AT+GSTAT notifies — both may
  /// include `data.session`. Without this, the STOP waiter completes early on
  /// GSTAT and `stopRecording` parses the wrong payload / times out.
  static bool isStopAckShape(Map<String, dynamic> m) {
    if (m['ok'] == false) return true;
    final data = m['data'];
    if (data is! Map) return false;
    final d = Map<String, dynamic>.from(data);
    if (d.containsKey('frames') ||
        d.containsKey('file_count') ||
        d.containsKey('total_size')) {
      return true;
    }
    final cmd = (m['cmd'] ?? d['cmd'] ?? '').toString().toUpperCase();
    if (cmd == 'STOP') return true;
    // GSTAT payloads almost always include `state`; a typical STOP result
    // does not.
    if (!d.containsKey('state') && _hasSession(m)) return true;
    return false;
  }

  /// True when this notify is the JSON for an AT+GSTAT response
  /// (not an AT+START ack).
  static bool _isGstatCommandReply(Map<String, dynamic> m) {
    final c = _responseCmdTag(m);
    return c == 'GSTAT';
  }

  static String? _responseCmdTag(Map<String, dynamic> m) {
    final c = (m['cmd'] ?? '').toString().trim().toUpperCase();
    if (c.isNotEmpty) return c;
    final data = m['data'];
    if (data is Map) {
      final dc = (data['cmd'] ?? '').toString().trim().toUpperCase();
      if (dc.isNotEmpty) return dc;
    }
    return null;
  }

  static bool _isEventMessage(Map<String, dynamic> m) {
    if (m['event'] != null) return true;
    final data = m['data'];
    if (data is Map && (data['event'] != null)) return true;
    return false;
  }

  /// [jsonMessages] yields these when notify bytes are not valid JSON
  /// (e.g. a file payload leaked onto the response characteristic).
  /// They are not firmware AT replies.
  static bool _isSyntheticFramerFailure(Map<String, dynamic> m) {
    if (m['ok'] != false) return false;
    final err = (m['error'] ?? '').toString();
    return err == 'JSON decode failed' || err.startsWith('Invalid JSON root');
  }

  /// True when [m] is a successful JSON blob that matches an AT+GSTAT reply
  /// (by `cmd` or common fields). Used by higher layers to sync UI state
  /// from notify traffic without issuing an explicit AT+GSTAT.
  static bool looksLikeGstatOkReply(Map<String, dynamic> m) {
    if (_isEventMessage(m)) return false;
    if (m['ok'] != true) return false;
    if (_isGstatCommandReply(m)) return true;
    final data = m['data'];
    if (data is! Map) return false;
    final d = Map<String, dynamic>.from(data);
    if ((d['state'] ?? '').toString().trim().isEmpty) return false;
    if (d.containsKey('battery') ||
        d.containsKey('free_space') ||
        d.containsKey('bitrate') ||
        d.containsKey('charging')) {
      return true;
    }
    return d.containsKey('recording') &&
        (d.containsKey('session') || d.containsKey('duration'));
  }

  Future<void> _writeCommand(
    String at, {
    required bool withoutResponse,
  }) async {
    // Prefer WRITE_WITHOUT_RESPONSE automatically when the characteristic
    // only supports that mode, to avoid "WRITE property is not supported".
    var useWithoutResponse = withoutResponse;
    final props = commandRx.properties;
    if (useWithoutResponse && !props.writeWithoutResponse && props.write) {
      useWithoutResponse = false;
    }
    if (!useWithoutResponse && !props.write && props.writeWithoutResponse) {
      useWithoutResponse = true;
    }

    final bytes = utf8.encode(at);
    checkControl(at, mtu.payloadSize);
    await commandRx.write(bytes, withoutResponse: useWithoutResponse);
  }

  Stream<Map<String, dynamic>> _buildJsonStream() async* {
    final framer = JsonObjectFramer();

    await for (final text
        in const Utf8Decoder(allowMalformed: true).bind(responseNotifyBytes)) {
      for (final frame in framer.feed(text)) {
        try {
          final obj = jsonDecode(frame);
          if (obj is Map<String, dynamic>) yield obj;
        } on FormatException {
          // A corrupt reply is never repaired into a successful ACK.
        }
      }
    }
  }
}

/// Serialise async tasks so AT commands never overlap on the wire.
class _SerialQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}
