import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

void main() {
  test(
      'empty Wi-Fi password sends only the SSID; open mode is explicit in profiles',
      () async {
    var mask = 1;
    final api =
        ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
      expect(cmd, 'AT+NET?');
      return {
        'ok': true,
        'data': {
          'profiles': ['41', '42'],
          'open_mask': mask
        }
      };
    }, (frames) async {
      expect(frames, ['AT+CFG=B,H,2', 'AT+CFG=D,0,0141', 'AT+CFG=C']);
      return {'ok': true};
    }, () => 20);
    await api.putProfile('A', '');
    final info = await api.networkProfiles();
    expect(info.names, ['A', 'B']);
    expect(info.openMask, 1);
    expect(() => api.putProfile('A', '1234567'), throwsFormatException);
    mask = 4;
    await expectLater(api.networkProfiles(), throwsFormatException);
  });
  test('one explicit authenticated summary page, bounded cursor and content',
      () async {
    final sent = <String>[];
    Map<String, dynamic> row(int n) =>
        {'session': '2026122212040$n', 'duration': 30, 'files': 1};
    final info = <String, dynamic>{
      'sessions': [row(4), row(3), row(2), row(1)],
      'more': true,
    };
    final api =
        ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
      AtTransport.checkControl(cmd, 20);
      sent.add(cmd);
      return {'ok': true, 'data': info};
    }, (_) async => throw StateError('unexpected batch'), () => 20);
    final first = await api.recordingPage();
    expect(first['more'], isTrue);
    expect(sent, ['AT+LS?']);
    info['sessions'] = [row(0)];
    info['more'] = false;
    final last = await api.recordingPage(before: '20261222120401');
    expect(last['more'], isFalse);
    expect(sent.last, 'AT+LS=20261222120401');
    for (final invalid in ['', '0', '20261222120401\n', '20261222120401,1']) {
      await expectLater(
          api.recordingPage(before: invalid), throwsFormatException);
    }
    expect(sent.length, 2);
    await expectLater(api.recordingPage(before: '20261222120400'),
        throwsA(isA<ClipControlException>()));
    for (final bad in [
      [row(0), row(0)],
      [row(1), row(2)],
      [row(0), row(1), row(2), row(3), row(4)],
      [
        {...row(1), 'bookmark': 'blocked'}
      ],
      [
        {...row(0), 'duration': -1}
      ],
      [
        {...row(0), 'files': 1.5}
      ],
      [
        {...row(0), 'session': 'no'}
      ],
      [null],
      'oops'
    ]) {
      info['sessions'] = bad;
      await expectLater(
          api.recordingPage(), throwsA(isA<ClipControlException>()));
    }
    info['sessions'] = [];
    expect((await api.recordingPage())['sessions'], isEmpty);
    info['more'] = true;
    await expectLater(
        api.recordingPage(), throwsA(isA<ClipControlException>()));
  });

  test('Wi-Fi live controls are bounded metadata, never audio', () async {
    final sent = <String>[];
    final info = <String, dynamic>{
      'v': 1,
      'enabled': true,
      'recording': true,
      'streaming': true,
      'captured_frames': 104,
      'confirmed_frames': 100,
      'packets': 8,
      'repairs': 0,
      'first_ms': 1680,
      'ack_ms': 41,
      'session': '20261222120001',
      'reason': '',
    };
    final api =
        ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
      sent.add(cmd);
      return {'ok': true, 'data': info};
    }, (_) async => throw StateError('unexpected batch'), () => 20);
    await api.setLive(true);
    expect((await api.liveStatus())['confirmed_frames'], 100);
    await api.setLive(false);
    expect(sent, ['AT+UP=L,1', 'AT+UP=V', 'AT+UP=L,0']);
    info['confirmed_frames'] = 105;
    await expectLater(api.liveStatus(), throwsA(isA<ClipControlException>()));
    info['confirmed_frames'] = 100;
    info['audio'] = [1, 2, 3];
    await expectLater(api.liveStatus(), throwsA(isA<ClipControlException>()));
    expect(sent.every((line) => line.length <= 20), isTrue);
  });

  test('timings use unique audio bytes and redact unrecognized fields',
      () async {
    final values = {
      'join_ms': 1800,
      'handshake_ms': 107,
      'first_ms': 2000,
      'last_ms': 120,
      'stable_ms': 2500,
      'elapsed_ms': 5000,
      'read_ms': 22,
      'hash_ms': 41,
      'send_ms': 88,
      'new_bytes': 1000000,
      'rtt_us': 32001,
      'sent': 1010,
      'retransmits': 10,
      'crypto_peak': 4000,
      'stack_free': 3000,
      'payload': 1120,
      'window': 16,
    };
    final control =
        ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
      expect(cmd, 'AT+UP=M');
      return {
        'ok': true,
        'data': {...values, 'private': 'unexpected'}
      };
    }, (_) => throw StateError('no batch expected'), () => 20);
    final result = await control.metrics();
    expect(result.values, equals(values));
    expect(result.stableMbps, closeTo(3.2, 1e-9));
    expect(result.totalMbps, closeTo(1.6, 1e-9));
    expect(result.values.containsKey('rssi_dbm'), isFalse);
    values.addAll({
      'band_mhz': 5000,
      'channel': 36,
      'rssi_dbm': -69,
      'wait_ms': 561,
      'sd_kib_s': 2200,
      'resumed': 238400,
      'backpressure': 1,
      'timeouts': 0,
    });
    expect((await control.metrics()).values, equals(values));
    for (final entry in {
      'band_mhz': 2412,
      'rssi_dbm': 1,
      'channel': 255,
      'resumed': -1
    }.entries) {
      final before = values[entry.key]!;
      values[entry.key] = entry.value;
      await expectLater(control.metrics(), throwsFormatException);
      values[entry.key] = before;
    }
    values['new_bytes'] = 0;
    expect((await control.metrics()).stableMbps, isNull);
    values['retransmits'] = 2000;
    await expectLater(control.metrics(), throwsFormatException);
    values.remove('stack_free');
    await expectLater(control.metrics(), throwsFormatException);
  });

  test('a reused connection has no new end-to-end measurement', () {
    final counters = ClipUploadMetrics.fromReply({
      'join_ms': 58757,
      'handshake_ms': 48,
      'first_ms': 156,
      'last_ms': 85,
      'stable_ms': 98,
      'elapsed_ms': 317,
      'new_bytes': 8942,
      'read_ms': 46,
      'hash_ms': 6,
      'send_ms': 54,
      'rtt_us': 8942,
      'sent': 8,
      'retransmits': 0,
      'crypto_peak': 4344,
      'stack_free': 3508,
      'payload': 1120,
      'window': 16,
    });
    expect(counters.stableMbps, closeTo(.729959, 1e-6));
    expect(counters.recordingMbps, closeTo(.225666, 1e-6));
    expect(counters.totalMbps, isNull);
  });

  test('legacy pull and real-time requests never reach a BLE write', () async {
    for (final cmd in [
      'AT+LIST?',
      'at+marks=1',
      'AT+DOWNLOAD=20260201120000',
      'AT+Start=rtc',
      'AT+UDP=on',
      'AT+WIFI=on',
      'AT+WSTA=lab,secret',
      'AT+DOWNLOAD =1',
      'AT+BATT?\nAT+LIST?',
      'AT+NAME=a\x00b',
      'AT+CFG=D,0,${'f' * 245}',
    ]) {
      expect(() => AtTransport.checkControl(cmd, 512), throwsA(anything));
    }
    for (final cmd in [
      'AT+VERSION',
      'AT+GSTAT',
      'AT+START=enhanced',
      'AT+UP?'
    ]) {
      AtTransport.checkControl(cmd, 20);
    }
    final legacy = ClipUdpSyncClient();
    await expectLater(
        legacy.connect('127.0.0.1', 8089), throwsUnsupportedError);
    expect(legacy.isConnected, isFalse);
  });
  test('redacts ownership, payload, name and legacy keys', () {
    for (final cmd in [
      'AT+CFG=D,8,secret',
      'AT+OWN=secret',
      'AT+FWUP=secret',
      'AT+WSTA=,secret',
      'AT+NAME=secret',
      'at+cfg=D,0,secret'
    ]) {
      expect(AtTransport.commandForLog(cmd), isNot(contains('secret')));
    }
  });
  test('factory upgrade requires exact unsupported replies on the same link',
      () async {
    const missing = {'ok': false, 'msg': 'Unknown command'};
    var reply = <String, dynamic>{...missing};
    var connected = true;
    final api =
        ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
      expect(cmd, 'AT+FWUP');
      return reply;
    }, (_) => throw StateError('unexpected transaction'), () => 20);
    Future<bool> request({bool missingUpload = true}) => api.approveUpgrade(
        prompt: () => fail('Unexpected code challenge'),
        stillConnected: () => connected,
        uploadCommandMissing: missingUpload);
    await expectLater(
        request(missingUpload: false), throwsA(isA<ClipControlException>()));
    expect(await request(), isFalse);
    for (final bad in <Map<String, dynamic>>[
      {...missing, 'data': {}},
      {'msg': 'Unknown command'},
      {'ok': false, 'msg': 'control_denied'},
      {'ok': false, 'msg': 'Unknown command '},
    ]) {
      reply = bad;
      await expectLater(request(), throwsA(isA<ClipControlException>()));
    }
    reply = {...missing};
    connected = false;
    await expectLater(request(), throwsA(isA<ClipControlException>()));
  });

  test('upgrade code only travels on the same connection and cancels safely',
      () async {
    final sent = <String>[];
    final api = ClipUploadControl.withSender((command,
        {timeout = Duration.zero}) async {
      AtTransport.checkControl(command, 20);
      sent.add(command);
      return {'ok': true};
    }, (_) => throw StateError('unexpected transaction'), () => 20);
    await api.approveUpgrade(
        prompt: () async => '000123', stillConnected: () => true);
    expect(sent, ['AT+FWUP', 'AT+FWUP=000123']);
    expect(AtTransport.commandForLog(sent.last), 'AT+FWUP=…');
    sent.clear();
    var n = 0;
    await api.approveUpgrade(
        prompt: () async => n++ == 0 ? ClipUploadControl.renewCode : '000123',
        stillConnected: () => true);
    expect(sent, ['AT+FWUP', 'AT+FWUP', 'AT+FWUP=000123']);
    sent.clear();
    var connected = true;
    await expectLater(
        api.approveUpgrade(
            prompt: () async {
              connected = false;
              return '000123';
            },
            stillConnected: () => connected),
        throwsA(isA<ClipControlException>()));
    expect(sent, ['AT+FWUP']);
    for (final response in [null, '123', '123456\nAT+REBOOT']) {
      sent.clear();
      await expectLater(
          api.approveUpgrade(
              prompt: () async => response, stillConnected: () => true),
          throwsA(isA<ClipControlException>()));
      expect(sent, ['AT+FWUP', 'AT+FWUP=X']);
    }
  });

  for (final mtu in [23, 185, 247, 517]) {
    test('MTU $mtu transports a max-size WPA2 record atomically', () async {
      final profile = '卧室,"\\😀${'a' * 19}';
      final password = '秘密${'b' * 57}';
      final seen = <int>[];
      var transactions = 0;
      final api = ClipUploadControl.withSender(
          (command, {timeout = Duration.zero}) =>
              throw StateError('no separate writes'), (frames) async {
        transactions++;
        expect(frames.first, 'AT+CFG=B,H,96');
        expect(frames.last, 'AT+CFG=C');
        for (final line in frames) {
          AtTransport.checkControl(line, mtu - 3);
        }
        for (final line in frames.skip(1).take(frames.length - 2)) {
          final parts = line.split(',');
          expect(int.parse(parts[1]), seen.length);
          for (var i = 0; i < parts[2].length; i += 2) {
            seen.add(int.parse(parts[2].substring(i, i + 2), radix: 16));
          }
        }
        return {'ok': true};
      }, () => mtu - 3);
      await api.putProfile(profile, password);
      expect(transactions, 1);
      expect(seen, [32, ...utf8.encode(profile), ...utf8.encode(password)]);
    });
  }
  test(
      'grant is single-use, device and endpoint bound, no OAuth token in frames',
      () async {
    final json = {
      'device': 'abcdabcdabcdabcd',
      'server': '192.0.2.3',
      'port': 4443,
      'handle': 'a' * 32,
      'key': 'd' * 64,
      'scope_id': 'c' * 32,
      'issued': 1700000000,
      'expires': 1700009999,
      'permission': 'clip.upload',
      'extra': 'ignored-account-token'
    };
    ClipGrant load() => ClipGrant.fromApi(json,
        device: 'abcdabcdabcdabcd', server: '192.0.2.3', port: 4443);
    final api = ClipUploadControl.withSender(
        (c, {timeout = Duration.zero}) => throw StateError('unexpected'),
        (frames) async {
      expect(frames.first, 'AT+CFG=B,T,88');
      expect(frames[1], startsWith('AT+CFG=D,0,0100c0000203115b'));
      expect(frames.join(), isNot(contains('ignored-account-token')));
      return {'ok': false, 'msg': 'control_denied'};
    }, () => 244);
    final grant = load();
    await expectLater(
        api.provision(grant), throwsA(isA<ClipControlException>()));
    await expectLater(api.provision(grant), throwsStateError);
    final custom = ClipUploadControl.withSender(
        (c, {timeout = Duration.zero}) => throw StateError('unexpected'),
        (frames) async {
      expect(frames[1], startsWith('AT+CFG=D,0,0101c0000203115b'));
      return {'ok': true};
    }, () => 244);
    await custom.provision(load(), customService: true);
    ClipGrant opaque() => ClipGrant.fromApi({...json, 'server': 'id:fe02a145'},
        device: json['device'] as String, server: 'id:fe02a145', port: 4443);
    final dnsOnly = ClipUploadControl.withSender(
        (c, {timeout = Duration.zero}) => throw StateError('unexpected'),
        (frames) async {
      expect(frames[1], startsWith('AT+CFG=D,0,0102fe02a145115b'));
      return {'ok': true};
    }, () => 244);
    await dnsOnly.provision(opaque(), serviceName: 'voice.example.test');
    await expectLater(dnsOnly.provision(opaque()), throwsFormatException);
    await expectLater(dnsOnly.provision(opaque(), customService: true),
        throwsFormatException);
    final named = ClipUploadControl.withSender(
        (c, {timeout = Duration.zero}) => throw StateError('unexpected'),
        (frames) async {
      expect(frames.first, 'AT+CFG=B,T,341');
      expect(frames.every((c) => c.length <= 20), isTrue);
      final data = frames
          .skip(1)
          .take(frames.length - 2)
          .map((c) => c.split(',').last)
          .join();
      expect(data, startsWith('0102c0000203115b'));
      expect(data.substring(176),
          List.filled(3, '61' * 63 + '2e').join() + '62' * 61);
      expect(frames.last, 'AT+CFG=C');
      return {'ok': true};
    }, () => 20);
    final maxName = '${'a' * 63}.' * 3 + 'b' * 61;
    await named.provision(load(), serviceName: maxName);
    for (final host in [
      '${maxName}b',
      '',
      '127.0.0.1',
      'a..b',
      '-abc',
      'abc-',
      'a:90',
      'host.local\x00example',
      'https://app',
      'a' * 64
    ]) {
      final invalid = load();
      await expectLater(
          named.provision(invalid, serviceName: host), throwsFormatException);
      await expectLater(named.provision(invalid), throwsStateError);
    }
    json['renewal'] = '77' * 31;
    expect(load, throwsFormatException);
    json['renewal'] = '77' * 32;
    final renewed = load();
    expect(renewed.isRenewal, isTrue);
    final renewalControl = ClipUploadControl.withSender(
        (c, {timeout = Duration.zero}) => throw StateError('unexpected'),
        (frames) async {
      expect(frames.first, 'AT+CFG=B,R,120');
      expect(frames.every((c) => c.length <= 20), isTrue);
      final bytes = frames
          .skip(1)
          .take(frames.length - 2)
          .map((c) => c.split(',').last)
          .join();
      expect(bytes, hasLength(240));
      expect(bytes, startsWith('0100'));
      expect(bytes, endsWith('77' * 32));
      return {'ok': true};
    }, () => 20);
    await renewalControl.provision(renewed, serviceName: 'new.example.test');
    await expectLater(renewalControl.provision(renewed), throwsStateError);
    json.remove('renewal');
    json['expires'] = 1700000000 + 365 * 86400;
    expect(load(), isA<ClipGrant>());
    json['expires'] = 1700000000 + 365 * 86400 + 1;
    expect(load, throwsFormatException);
    json['expires'] = 1700009999;
    json['port'] = 4444;
    expect(load, throwsFormatException);
    json['port'] = 4443;
    json['device'] = '0' * 16;
    expect(load, throwsFormatException);
  });
}
