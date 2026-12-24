import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_audio.dart';
import 'package:respeaker_app/src/features/device/data/clip_firmware.dart';
import 'package:respeaker_app/src/features/device/data/clip_tls.dart';

class _Channel implements ClipTlsChannel {
  final Uint8List source;
  final offsets = <int>[];
  bool closed = false;
  _Channel(this.source);
  @override
  Future<dynamic> call(String cmd, [ManagementJson args = const {}]) async {
    expect(closed, isFalse);
    final offset = args['offset'] as int;
    offsets.add(offset);
    final length = args['length'] as int? ?? 49152;
    final end = (offset + length).clamp(0, source.length);
    return {
      'state': 'ready',
      'offset': offset,
      'base64': base64Encode(source.sublist(offset, end))
    };
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  final data = Uint8List.fromList(List.generate(235564, (i) => i % 256));
  final manifest = <String, dynamic>{
    'version': '1.4.1',
    'board': 'clip/nrf5340/cpuapp',
    'bytes': data.length,
    'sha256': sha256.convert(data).toString(),
    'channel': 'test',
    'hardware_verified': false
  };
  final invalid = throwsA(isA<ManagementError>());
  test(
      'firmware checks exact board and monotonically increasing semantic versions',
      () {
    final item = ClipFirmware.fromJson(manifest);
    expect(item.newerThan('v1.4.0'), isTrue);
    expect(item.newerThan('1.4.1'), isFalse);
    expect(item.newerThan('1.12.0'), isFalse);
    expect(item.newerThan('2.0.0'), isFalse);
    for (final override in [
      {'board': 'other'},
      {'bytes': 950273},
      {'version': 'latest'},
      {'sha256': '..'}
    ]) {
      expect(() => ClipFirmware.fromJson({...manifest, ...override}), invalid);
    }
  });
  test(
      'firmware download fixes digest, length, offsets, cancellation and rejects substitution',
      () async {
    final item = ClipFirmware.fromJson(manifest);
    final channel = _Channel(data);
    final image = await item.download(channel);
    expect(image, data);
    expect(channel.offsets, [0, 49152, 98304, 147456, 196608]);
    final corrupt = Uint8List.fromList(data)..[0] = 7;
    await expectLater(item.download(_Channel(corrupt)), invalid);
    final cancelled = _Channel(data);
    await expectLater(item.download(cancelled, cancelled: () => true), invalid);
    expect(cancelled.offsets, isEmpty);
  });

  test('one session seeks across server chunks without reading the whole file',
      () async {
    final channel = _Channel(data);
    var valid = true;
    final source = ClipAudioSource(
        open: () async => channel,
        valid: () => valid,
        args: const {
          'device': 'feed0123456789ab',
          'scope_id': 'a',
          'session': '20261222123456'
        },
        bytes: data.length);
    final range = await source.request(440, 204800);
    expect(range.sourceLength, data.length);
    expect(range.offset, 440);
    expect(range.contentLength, 204360);
    expect(range.contentType, 'audio/wav');
    expect(channel.offsets, isEmpty);
    final bytes = await range.stream.expand((chunk) => chunk).toList();
    expect(bytes, data.sublist(440, 204800));
    expect(channel.offsets, [440, 98744, 197048]);
    expect(channel.closed, isTrue);
    await expectLater(source.request(-1), invalid);
    await expectLater(source.request(56, 20), invalid);
    valid = false;
    await expectLater(source.request(0, 10), invalid);
  });
}
