import 'dart:async';
import 'dart:convert';

import 'package:just_audio/just_audio.dart';

import 'clip_management.dart';
import 'clip_tls.dart' show ClipTlsChannel;

/// Duration comes from decoded frames for the entire session, independent of
/// the number, size or bitrate of the original Opus files.
({int bytes, Duration duration})? _audioInfo(Object? reply) {
  if (reply is! ManagementJson) {
    throw const ManagementError('invalid_response');
  }
  if (reply['state'] == 'preparing') return null;
  final size = reply['bytes'];
  final channels = reply['channels'];
  final ms = reply['duration_ms'];
  if (reply['state'] != 'ready' ||
      reply['content_type'] != 'audio/wav' ||
      reply['sample_rate'] != 16000 ||
      channels is! int ||
      (channels != 1 && channels != 2) ||
      size is! int ||
      size <= 44 ||
      size > 0x100000000 ||
      (size - 44) % (2 * channels) != 0 ||
      ms is! int ||
      ms != (size - 44) * 1000 ~/ (2 * channels * 16000)) {
    throw const ManagementError('audio_unavailable');
  }
  return (bytes: size, duration: Duration(milliseconds: ms));
}

String clipTime(Duration duration) {
  String two(int n) => n.toString().padLeft(2, '0');
  return [
    if (duration.inHours != 0) duration.inHours,
    two(duration.inMinutes % 60),
    two(duration.inSeconds % 60),
  ].join(':');
}

/// A library view requests metadata only as rows are built. Serialize pending
/// requests over one authenticated connection, releasing it between batches.
/// This cache belongs to a single device, server and authorization scope.
class ClipAudioDurations {
  ClipAudioDurations(this.api, this.device, this.scope, this.valid);

  final ClipManagement api;
  final String device;
  final String scope;
  final bool Function() valid;
  final _results = <String, Completer<Duration?>>{};
  final _queue = <String>{};
  final _retry = <String, int>{};
  Timer? _timer;
  ClipTlsChannel? _channel;
  bool _reading = false;
  bool _closed = false;

  Future<Duration?> lookup(String session) {
    if (_closed || !valid()) return Future.value();
    final cached = _results[session];
    if (cached != null) return cached.future;
    final result = _results[session] = Completer<Duration?>();
    _queue.add(session);
    if (!_reading) unawaited(_drain());
    return result.future;
  }

  Future<void> _drain() async {
    _reading = true;
    try {
      while (_queue.isNotEmpty && !_closed && valid()) {
        final session = _queue.first;
        _queue.remove(session);
        final result = _results[session]!;
        _channel ??= await api.connect();
        if (_closed || !valid()) break;
        try {
          final info = _audioInfo(await _channel!.call('audio_info', {
            'device': device,
            'scope_id': scope,
            'session': session,
          }));
          if (_closed || !valid()) break;
          if (info == null) {
            // Let other rows finish before checking an ongoing transcode.
            final attempt = (_retry[session] ?? 0) + 1;
            if (attempt <= 60) {
              _retry[session] = attempt;
              continue;
            }
          }
          _retry.remove(session);
          result.complete(info?.duration);
        } on ManagementError catch (error) {
          if (error.code != 'audio_unavailable') rethrow;
          _retry.remove(session);
          if (!result.isCompleted) result.complete(null);
        }
      }
    } catch (_) {
      // A broken connection should not start a new TLS handshake for every
      // row. Leave the list usable and let an explicit refresh retry.
      close();
    } finally {
      _reading = false;
      _channel?.close();
      _channel = null;
      if (!valid()) close();
      if (!_closed && _retry.isNotEmpty) {
        _timer ??= Timer(const Duration(seconds: 2), _retryPreparing);
      }
    }
  }

  void _retryPreparing() {
    _timer = null;
    _queue.addAll(_retry.keys);
    if (!_reading) unawaited(_drain());
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _channel?.close();
    _channel = null;
    for (final result in _results.values) {
      if (!result.isCompleted) result.complete(null);
    }
    _queue.clear();
    _retry.clear();
    _results.clear();
  }
}

/// One seekable source per recorded session, independent of its Opus part count.
/// Only player-requested byte ranges cross the authenticated TLS connection.
// just_audio labels its byte-range interface experimental. Keep the adapter
// here, with range, cancellation and seek coverage in clip_media_test.dart.
// ignore: experimental_member_use
class ClipAudioSource extends StreamAudioSource {
  final Future<ClipTlsChannel> Function() open;
  final bool Function() valid;
  final ManagementJson args;
  final int bytes;
  final Duration snapshotDuration;
  final int missingFrames;
  final bool receiving;
  bool get preview => args.containsKey('snapshot_id');
  final _active = <ClipTlsChannel>{};
  bool _closed = false;
  static const _chunk = 96 * 1024;
  ClipAudioSource(
      {required this.open,
      required this.valid,
      required this.args,
      required this.bytes,
      this.snapshotDuration = Duration.zero,
      this.receiving = false,
      this.missingFrames = 0});

  static Future<ClipAudioSource> prepare(ClipManagement api, String id,
      String scope, String session, bool Function() valid,
      {Duration timeout = const Duration(minutes: 2)}) async {
    final args = <String, dynamic>{
      'device': id,
      'scope_id': scope,
      'session': session
    };
    final deadline = DateTime.now().add(timeout);
    while (valid()) {
      final reply = await api.command('audio_info', args);
      if (!valid()) break;
      final info = _audioInfo(reply);
      if (info == null) {
        if (DateTime.now().isAfter(deadline)) {
          throw const ManagementError('busy');
        }
        await Future<void>.delayed(const Duration(milliseconds: 650));
        continue;
      }
      // The cloud WAV can grow or be finalized while just_audio seeks.
      // Pin its header and every range to the same representation.
      if (reply['live'] == true) {
        final token = reply['snapshot_id'];
        final missing = reply['missing_frames'] ?? 0;
        if (token is! String ||
            missing is! int ||
            missing < 0 ||
            !RegExp(r'^[0-9a-f]{24}$').hasMatch(token) ||
            reply['snapshot_bytes'] != info.bytes ||
            reply['uploading'] != true &&
                (reply['channels'] != 1 || (info.bytes - 44) % 640 != 0)) {
          throw const ManagementError('audio_unavailable');
        }
        args['snapshot_id'] = token;
        args['snapshot_bytes'] = info.bytes;
      }
      return ClipAudioSource(
          open: api.connect,
          valid: valid,
          args: args,
          bytes: info.bytes,
          snapshotDuration: info.duration,
          receiving: reply['streaming'] == true ||
              reply['uploading'] == true && reply['waiting'] != true,
          missingFrames:
              reply['live'] == true ? reply['missing_frames'] ?? 0 : 0);
    }
    throw const ManagementError('scope_changed');
  }

  void close() {
    _closed = true;
    for (final channel in _active) {
      channel.close();
    }
    _active.clear();
  }

  void _check() {
    if (_closed || !valid()) throw const ManagementError('scope_changed');
  }

  @override
  // ignore: experimental_member_use
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    _check();
    final first = start ?? 0;
    final last = (end ?? bytes).clamp(0, bytes);
    if (first < 0 || first >= last) {
      throw const ManagementError('invalid_request');
    }
    // ignore: experimental_member_use
    return StreamAudioResponse(
        sourceLength: bytes,
        offset: first,
        contentLength: last - first,
        stream: _read(first, last),
        contentType: 'audio/wav');
  }

  Stream<List<int>> _read(int offset, int end) async* {
    _check();
    final channel = await open();
    _active.add(channel);
    try {
      while (offset < end) {
        _check();
        final length = (end - offset).clamp(1, _chunk);
        final reply = await channel
            .call('audio_read', {...args, 'offset': offset, 'length': length});
        _check();
        if (reply is! ManagementJson ||
            reply['state'] != 'ready' ||
            reply['offset'] != offset ||
            reply['base64'] is! String) {
          throw const ManagementError('audio_unavailable');
        }
        final block = base64Decode(reply['base64']);
        if (block.length != length) {
          throw const ManagementError('invalid_response');
        }
        offset += block.length;
        yield block;
      }
    } finally {
      _active.remove(channel);
      channel.close();
    }
  }
}
