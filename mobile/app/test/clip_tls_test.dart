import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_tls.dart';

void main() {
  final invalid = throwsA(isA<ManagementError>());

  test('invalid configured CA cannot enable default trust', () {
    expect(ClipTlsChannel.trustedContext(''), isNull);
    for (final ca in ['not a CA!', 'AQID', '   ']) {
      expect(() => ClipTlsChannel.trustedContext(ca), invalid);
    }
    const ca = String.fromEnvironment('CLIP_TLS_CA_DER_BASE64');
    if (ca.isNotEmpty) {
      expect(ClipTlsChannel.trustedContext(ca), isNotNull);
    }
  });

  test('TCP frames have a big endian prefix and a single command', () {
    final frame = ClipTlsChannel.encode(
        {'v': 1, 'cmd': 'list', 'auth': 'ClipControl example'});
    expect(ByteData.sublistView(frame).getUint32(0), frame.length - 4);
    expect(jsonDecode(utf8.decode(frame.sublist(4)))['cmd'], 'list');
    expect(() => ClipTlsChannel.encode({'x': 'x' * 16384}), invalid);
  });

  test('fragmented TLS records and consecutive frames keep their boundaries',
      () async {
    final a = ClipTlsChannel.encode({
      'v': 1,
      'ok': true,
      'data': {'x': '中文'}
    });
    final b =
        ClipTlsChannel.encode({'v': 1, 'ok': false, 'error': 'scope_changed'});
    final frames = ClipTlsChannel.decode(Stream.fromIterable([
      a.sublist(0, 1),
      a.sublist(1, 3),
      a.sublist(3, a.length - 1),
      Uint8List.fromList([a.last, ...b])
    ]));
    final results = await frames.toList();
    expect(results.first['data'], {'x': '中文'});
    expect(results.last['error'], 'scope_changed');
  });

  test('truncated, huge, empty or HTTP replies fail closed', () async {
    for (final sample in [
      [0, 0],
      [0, 0, 0, 0],
      [0, 4, 0, 1],
      [0, 0, 0, 7, 1],
      utf8.encode('HTTP/1.1 200 OK')
    ]) {
      await expectLater(
          ClipTlsChannel.decode(Stream.value(Uint8List.fromList(sample)))
              .toList(),
          invalid);
    }
  });
}
