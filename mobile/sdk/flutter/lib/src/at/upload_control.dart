import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../models/wifi_network.dart';
import '../wifi/router_connector.dart';
import 'at_transport.dart';

typedef ControlReply = Map<String, dynamic>;

/// Device timings. Clip 1.1.0 can retain counters across connection tests.
/// Only show rates with a matching durable file receipt.
class ClipUploadMetrics {
  ClipUploadMetrics._(this.values);

  final Map<String, int> values;
  int operator [](String key) => values[key] ?? 0;

  double? _goodput(String timing) => this['new_bytes'] > 0 && this[timing] > 0
      ? this['new_bytes'] * 8 / this[timing] / 1000
      : null;

  double? get stableMbps => _goodput('stable_ms');

  /// Elapsed time covers one recording. On a reused DTLS connection the
  /// firmware starts the next timer after committing the preceding item.
  double? get recordingMbps => _goodput('elapsed_ms');

  /// A first packet timed before network setup finished proves this was
  /// a later recording. Never report that interval as trigger-to-confirm.
  double? get totalMbps =>
      this['first_ms'] < this['join_ms'] + this['handshake_ms']
          ? null
          : recordingMbps;

  static const _keys = {
    'join_ms',
    'handshake_ms',
    'first_ms',
    'last_ms',
    'stable_ms',
    'elapsed_ms',
    'read_ms',
    'hash_ms',
    'send_ms',
    'new_bytes',
    'rtt_us',
    'sent',
    'retransmits',
    'crypto_peak',
    'stack_free',
    'payload',
    'window',
  };

  // Firmware 1.1.2 adds the actual STA association and SD/DTLS counters.
  // Keep old devices usable without inventing a frequency or signal level.
  static const _optional = {
    'band_mhz',
    'channel',
    'rssi_dbm',
    'wait_ms',
    'resumed',
    'backpressure',
    'timeouts',
    'sd_kib_s',
  };

  factory ClipUploadMetrics.fromReply(ControlReply response) {
    final values = <String, int>{};
    for (final key in _keys) {
      final value = response[key];
      if (value is! int || value < 0 || value > 0xffffffff) {
        throw const FormatException('Invalid Clip timing counters');
      }
      values[key] = value;
    }
    for (final key in _optional) {
      if (!response.containsKey(key)) continue;
      final n = response[key];
      if (n is! int ||
          (key == 'rssi_dbm' ? n < -127 || n > 0 : n < 0 || n > 0xffffffff) ||
          (key == 'band_mhz' && !const {0, 2400, 5000, 6000}.contains(n)) ||
          (key == 'channel' && n > 254)) {
        throw const FormatException('Invalid network diagnostics');
      }
      values[key] = n;
    }
    if (values['retransmits']! > values['sent']!) {
      throw const FormatException('Invalid retransmission count');
    }
    return ClipUploadMetrics._(Map.unmodifiable(values));
  }
}

/// Do not retain the bytes after provisioning. This object is deliberately
/// not serializable to JSON and is never stored in app preferences.
class ClipGrant {
  ClipGrant._(this._data, this._requiresName);
  final Uint8List _data;
  final bool _requiresName;
  bool get isRenewal => _data.length == 120;
  bool _used = false;

  /// Canonical ASCII DNS names only. A literal address must never be
  /// interpreted as a name, or a name silently shortened to fit a grant.
  static bool validServiceName(String host) {
    if (host.isEmpty || host.length > 253 || !RegExp('[a-z-]').hasMatch(host)) {
      return false;
    }
    final label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
    return host.split('.').every(label.hasMatch);
  }

  /// Four bytes shared by the grant, renewal and BLE relay offer. An
  /// opaque ID can only be used together with a DNS destination.
  static Uint8List? serviceBytes(String server) {
    if (server.startsWith('id:')) {
      if (server == 'id:00000000' ||
          !RegExp(r'^id:[0-9a-f]{8}$').hasMatch(server)) {
        return null;
      }
      return _unhex(server.substring(3), 4);
    }
    final address = InternetAddress.tryParse(server);
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        address.address != server ||
        address.isLoopback ||
        address.rawAddress.first == 0 ||
        address.rawAddress.first >= 224) {
      return null;
    }
    return address.rawAddress;
  }

  factory ClipGrant.fromApi(ControlReply reply,
      {required String device, required String server, required int port}) {
    final service = serviceBytes(server);
    final issued = reply['issued'];
    final expires = reply['expires'];
    if (service == null ||
        port < 1 ||
        port > 65535 ||
        reply['server'] != server ||
        reply['port'] != port ||
        reply['device'] != device ||
        reply['permission'] != 'clip.upload' ||
        issued is! int ||
        expires is! int ||
        issued < 1 ||
        expires > 0xffffffff ||
        expires <= issued ||
        expires - issued > 365 * 86400) {
      throw const FormatException('Upload grant does not match target');
    }
    final renewal =
        reply.containsKey('renewal') ? _unhex(reply['renewal'], 32) : null;
    final data = ByteData(renewal == null ? 88 : 120)
      ..setUint8(0, 1)
      ..setUint8(1, 0)
      ..setUint16(6, port)
      ..setUint32(8, issued)
      ..setUint32(12, expires);
    final bytes = data.buffer.asUint8List()
      ..setRange(2, 6, service)
      ..setRange(16, 24, _unhex(device, 8))
      ..setRange(24, 40, _unhex(reply['scope_id'], 16))
      ..setRange(40, 56, _unhex(reply['handle'], 16))
      ..setRange(56, 88, _unhex(reply['key'], 32));
    if (renewal != null) bytes.setRange(88, 120, renewal);
    return ClipGrant._(bytes, server.startsWith('id:'));
  }

  void clear() {
    _data.fillRange(0, _data.length, 0);
    _used = true;
  }
}

String _hex(List<int> data) =>
    data.map((v) => v.toRadixString(16).padLeft(2, '0')).join();

Uint8List _unhex(Object? encoded, int length) {
  if (encoded is! String ||
      encoded.length != length * 2 ||
      !RegExp(r'^[0-9a-f]+$').hasMatch(encoded)) {
    throw const FormatException('Invalid control data');
  }
  return Uint8List.fromList([
    for (var i = 0; i < encoded.length; i += 2)
      int.parse(encoded.substring(i, i + 2), radix: 16)
  ]);
}

/// Each AT write is one complete request, even on a 23-byte ATT link.
/// Staging is private to one owner-verified connection and one command queue.
class ClipUploadControl {
  /// Optional result from a local prompt. Never put this value on the wire.
  static const renewCode = 'refresh_ownership_challenge';

  ClipUploadControl(AtTransport at)
      : _send = at.send,
        _batch = at.transaction,
        _payload = (() => at.mtu.payloadSize);

  ClipUploadControl.withSender(this._send, this._batch, this._payload);
  final AtCommandSender _send;
  final Future<ControlReply> Function(List<String>) _batch;
  final int Function() _payload;

  static ControlReply _check(ControlReply result) {
    if (result['ok'] != true) {
      // Restrict diagnostic strings to protocol error codes. Never surface
      // unexpected firmware echoes (including a legacy error response).
      final code = result['msg'];
      throw ClipControlException(
          code is String && RegExp(r'^[a-z_]{2,40}$').hasMatch(code)
              ? code
              : 'control_failed');
    }
    final data = result['data'];
    return data is Map ? Map<String, dynamic>.from(data) : {};
  }

  Future<ControlReply> _request(String command) async =>
      _check(await _send(command, timeout: const Duration(seconds: 10)));

  Future<ControlReply> status() => _request('AT+UP?');

  Future<String> routeNonce() async {
    final reply = await _request('AT+UP=N');
    final nonce = reply['nonce'];
    if (nonce is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(nonce)) {
      throw const ClipControlException('invalid_device');
    }
    return nonce;
  }

  /// Change only the saved DNS name. Firmware verifies the current server's
  /// proof against the one-time challenge for this encrypted BLE connection.
  Future<ControlReply> applyRoute(String host, String proof) async {
    if (!ClipGrant.validServiceName(host)) {
      throw const FormatException('Invalid upload hostname');
    }
    final bytes = Uint8List(host.length + 32)
      ..setAll(0, host.codeUnits)
      ..setAll(host.length, _unhex(proof, 32));
    try {
      return await _commit('N', bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  /// Only call after UP? advertises live=true. No audio-bearing command
  /// or continuous BLE notifications exist for this Wi-Fi stream.
  Future<ControlReply> liveStatus() async {
    final value = await _request('AT+UP=V');
    const counters = {
      'captured_frames',
      'confirmed_frames',
      'packets',
      'repairs',
      'first_ms',
      'ack_ms',
    };
    const flags = {'enabled', 'recording', 'streaming'};
    const fields = {'v', ...counters, ...flags, 'session', 'reason'};
    if (value['v'] != 1 ||
        value.keys.any((k) => !fields.contains(k)) ||
        flags.any((k) => value[k] is! bool) ||
        counters.any((k) {
          final n = value[k];
          return n is! int || n < 0 || n > 0xffffffff;
        }) ||
        (value['confirmed_frames'] as int) >
            (value['captured_frames'] as int) ||
        (value['repairs'] as int) > (value['packets'] as int) ||
        value['session'] is! String ||
        !RegExp(r'^(?:[0-9]{14})?$').hasMatch(value['session'] as String) ||
        value['reason'] is! String ||
        !RegExp(r'^[a-z_]{0,40}$').hasMatch(value['reason'] as String)) {
      throw const ClipControlException('invalid_device');
    }
    return Map.unmodifiable(value);
  }

  Future<ControlReply> setLive(bool enabled) =>
      _request('AT+UP=L,${enabled ? 1 : 0}');

  Future<ClipUploadMetrics> metrics() async =>
      ClipUploadMetrics.fromReply(await _request('AT+UP=M'));

  /// The original Clip AT server returns this exact response for an
  /// unavailable command. Never infer it from a timeout or a denial.
  static bool unknownCommand(ControlReply reply) =>
      reply.length == 2 &&
      reply['ok'] == false &&
      reply['msg'] == 'Unknown command';

  /// A single firmware update on an existing encrypted connection.
  /// This is independent of OWN and OAuth. Never resume after reconnect.
  /// Only a factory device explicitly missing both UP and FWUP can return
  /// false. Callers without an UP probe always require approval.
  Future<bool> approveUpgrade({
    required Future<String?> Function() prompt,
    required bool Function() stillConnected,
    bool uploadCommandMissing = false,
  }) async {
    if (!stillConnected()) throw const ClipControlException('disconnected');
    final response =
        await _send('AT+FWUP', timeout: const Duration(seconds: 10));
    if (!stillConnected()) throw const ClipControlException('disconnected');
    if (uploadCommandMissing && unknownCommand(response)) return false;
    _check(response);
    try {
      String? code;
      while (true) {
        if (!stillConnected()) throw const ClipControlException('disconnected');
        code = await prompt();
        if (!stillConnected()) throw const ClipControlException('disconnected');
        if (code != renewCode) break;
        await _request('AT+FWUP');
      }
      if (code == null) throw const ClipControlException('upgrade_cancelled');
      if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) {
        throw const ClipControlException('control_denied');
      }
      await _request('AT+FWUP=$code');
      if (!stillConnected()) throw const ClipControlException('disconnected');
      return true;
    } catch (_) {
      if (stillConnected()) {
        try {
          await cancelUpgrade();
        } catch (_) {
          // Disconnect or expiry also relocks the on-device permission.
        }
      }
      rethrow;
    }
  }

  Future<ControlReply> cancelUpgrade() => _request('AT+FWUP=X');

  Future<ControlReply> beginOwnership() => _request('AT+OWN');
  Future<ControlReply> confirmOwnership(String code) {
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const FormatException('Enter the six digits shown on the Clip');
    }
    return _request('AT+OWN=$code');
  }

  Future<List<WifiNetwork>> scan({bool rescan = true}) =>
      RouterConnector.withSender(_send).scanNetworks(rescan: rescan);

  Future<List<String>> profiles() async => (await networkProfiles()).names;

  /// Firmware 1.4.6 and later report which saved profiles are open networks.
  /// An absent mask means the device only supports WPA2 Personal.
  Future<({List<String> names, int? openMask})> networkProfiles() async {
    final data = await _request('AT+NET?');
    final networks = data['profiles'];
    final mask = data['open_mask'];
    if (networks is! List ||
        networks.length > 5 ||
        mask != null &&
            (mask is! int || mask < 0 || mask >= (1 << networks.length))) {
      throw const FormatException('Invalid profile response');
    }
    return (
      names: <String>[
        for (final encoded in networks.cast<String>())
          utf8.decode(_unhex(encoded, encoded.length ~/ 2),
              allowMalformed: true)
      ],
      openMask: mask as int?,
    );
  }

  Future<ControlReply> putProfile(String ssid, String password) {
    final id = utf8.encode(ssid);
    final key = utf8.encode(password);
    if (id.isEmpty ||
        id.length > 32 ||
        id.contains(0) ||
        (key.isNotEmpty && key.length < 8) ||
        key.length > 63 ||
        key.contains(0)) {
      throw const FormatException(
          'SSID 1–32 bytes. Leave the key empty for open Wi-Fi or use 8–63 bytes for WPA2.');
    }
    return _commit('H', [id.length, ...id, ...key]);
  }

  Future<ControlReply> provision(ClipGrant grant,
      {bool customService = false, String? serviceName}) async {
    if (grant._used) throw StateError('Grant already consumed');
    grant._used = true;
    try {
      // A renewal always transmits the exact bytes signed by the server.
      if (grant.isRenewal) return await _commit('R', grant._data);
      if (serviceName == null) {
        if (grant._requiresName) {
          throw const FormatException('Missing upload hostname');
        }
        if (customService) grant._data[1] = 1;
        return await _commit('T', grant._data);
      }
      if (!ClipGrant.validServiceName(serviceName)) {
        throw const FormatException('Invalid upload hostname');
      }
      final named = Uint8List(grant._data.length + serviceName.length)
        ..setAll(0, grant._data)
        ..[1] = 2
        ..setAll(grant._data.length, serviceName.codeUnits);
      try {
        return await _commit('T', named);
      } finally {
        named.fillRange(0, named.length, 0);
      }
    } finally {
      grant.clear();
    }
  }

  Future<ControlReply> _commit(String type, List<int> bytes) async {
    final size = min(255, _payload());
    if (size < 20) throw StateError('ATT payload too small');
    final frames = ['AT+CFG=B,$type,${bytes.length}'];
    var i = 0;
    while (i < bytes.length) {
      final prefix = 'AT+CFG=D,$i,';
      final end = min(bytes.length, i + (size - prefix.length) ~/ 2);
      frames.add(prefix + _hex(bytes.sublist(i, end)));
      i = end;
    }
    frames.add('AT+CFG=C');
    return _check(await _batch(frames));
  }

  static int _index(int i, [int max = 4]) =>
      RangeError.checkValueInInterval(i, 0, max);
  Future<ControlReply> remove(int i) => _request('AT+NET=D,${_index(i)}');
  Future<ControlReply> move(int i, int j) =>
      _request('AT+NET=M,${_index(i)},${_index(j)}');
  Future<ControlReply> connect(int i) => _request('AT+NET=C,${_index(i)}');
  Future<ControlReply> test() => _request('AT+UP=T');

  /// One explicit, read-only page of device status. No bulk enumeration,
  /// audio, file paths or bookmarks. The longest request fits ATT MTU 23.
  Future<ControlReply> recordingPage({String? before}) async {
    final id = RegExp(r'^[0-9]{14}$');
    if (before != null && !id.hasMatch(before)) {
      throw const FormatException('Invalid recording cursor');
    }
    final result = await _request(before == null ? 'AT+LS?' : 'AT+LS=$before');
    final list = result['sessions'];
    final more = result['more'];
    if (result.length != 2 ||
        list is! List ||
        list.length > 4 ||
        more is! bool ||
        (more && list.length != 4)) {
      throw const ClipControlException('invalid_device');
    }
    final rows = <ControlReply>[];
    var previous = before;
    for (final item in list) {
      if (item is! Map || item.length != 3) {
        throw const ClipControlException('invalid_device');
      }
      final sid = item['session'];
      final seconds = item['duration'];
      final files = item['files'];
      if (sid is! String ||
          !id.hasMatch(sid) ||
          (previous != null && sid.compareTo(previous) >= 0) ||
          seconds is! int ||
          seconds < 0 ||
          seconds > 0xffffffff ||
          files is! int ||
          files < 0 ||
          files > 9999) {
        throw const ClipControlException('invalid_device');
      }
      rows.add(Map<String, dynamic>.unmodifiable(item));
      previous = sid;
    }
    return {'sessions': List<ControlReply>.unmodifiable(rows), 'more': more};
  }

  Future<ControlReply> queueEntry(int i) =>
      _request('AT+UP=Q,${_index(i, 65535)}');
  Future<ControlReply> retry(int i) => _request('AT+UP=R,${_index(i, 65535)}');
  Future<ControlReply> retryPending() => _request('AT+UP=S');
  Future<ControlReply> forgetGrant() => _request('AT+UP=X');
}

class ClipControlException implements Exception {
  const ClipControlException(this.code);
  final String code;
  @override
  String toString() => 'Clip: $code';
}
