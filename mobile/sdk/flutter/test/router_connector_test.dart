import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

/// Answers each command from a table, and remembers what was sent.
class _FakeDevice {
  final Map<String, Map<String, dynamic>> replies;
  final List<(String, Duration)> sent = [];

  _FakeDevice(this.replies);

  RouterConnector get connector => RouterConnector.withSender(send);

  Future<Map<String, dynamic>> send(
    String command, {
    Duration timeout = Duration.zero,
  }) async {
    sent.add((command, timeout));
    final reply = replies[command];
    if (reply == null) throw StateError('unexpected command $command');
    return (jsonDecode(jsonEncode(reply)) as Map).cast<String, dynamic>();
  }
}

Map<String, dynamic> network(
  String ssid, {
  String band = '2.4',
  int ch = 6,
  int rssi = -50,
  String sec = 'wpa2',
}) =>
    {'ssid': ssid, 'band': band, 'ch': ch, 'rssi': rssi, 'sec': sec};

Map<String, dynamic> scanPage(
        int page, int total, List<Map<String, dynamic>> networks) =>
    {
      'ok': true,
      'data': {
        'total': total,
        'page': page,
        'per_page': 7,
        'age_s': 0,
        'networks': networks
      },
    };

List<Map<String, dynamic>> _seven(String prefix) =>
    List.generate(7, (i) => network('$prefix$i'));

void main() {
  group('RouterConnector.scanNetworks', () {
    test('reads every page until the list is complete', () async {
      final device = _FakeDevice({
        'AT+WSCAN': scanPage(1, 12, _seven('net')),
        'AT+WSCAN?2':
            scanPage(2, 12, [for (var i = 7; i < 12; i++) network('net$i')]),
      });
      final networks = await device.connector.scanNetworks();
      expect(
          networks.map((n) => n.ssid), [for (var i = 0; i < 12; i++) 'net$i']);
      expect(device.sent.map((s) => s.$1), ['AT+WSCAN', 'AT+WSCAN?2']);
      // A scan powers the radio for seconds: the first command waits it out.
      expect(device.sent.first.$2, RouterConnector.scanTimeout);
      expect(RouterConnector.scanTimeout.inSeconds >= 20, isTrue);
    });

    test('the list of the last scan is read again without a scan', () async {
      final device = _FakeDevice({
        'AT+WSCAN?':
            scanPage(1, 1, [network('ASUS_5G', band: '5', ch: 149, rssi: -37)]),
      });
      final networks = await device.connector.scanNetworks(rescan: false);
      expect(device.sent.map((s) => s.$1), ['AT+WSCAN?']);
      expect(networks.single.band, '5');
      expect(networks.single.channel, 149);
      expect(networks.single.rssiDbm, -37);
    });

    test('a page that comes back empty ends the list', () async {
      final device = _FakeDevice({
        'AT+WSCAN': scanPage(1, 9, _seven('net')),
        'AT+WSCAN?2': scanPage(2, 9, []),
      });
      final networks = await device.connector.scanNetworks();
      expect(networks, hasLength(7));
      expect(device.sent, hasLength(2));
    });

    test('a refusal carries the device reason', () async {
      final device = _FakeDevice({
        'AT+WSCAN': {'ok': false, 'msg': 'WiFi is running, turn it off first'},
      });
      await expectLater(
        device.connector.scanNetworks(),
        throwsA(isA<StateError>()
            .having((e) => e.message, 'message', contains('WiFi is running'))),
      );
    });

    test('a reply without the networks list is a format error', () async {
      final device = _FakeDevice({
        'AT+WSCAN': {
          'ok': true,
          'data': {'total': 0, 'page': 1, 'per_page': 7, 'networks': 'none'},
        },
      });
      await expectLater(
        device.connector.scanNetworks(),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('WifiNetwork', () {
    test('says whether the device can join and whether it needs a password',
        () {
      WifiNetwork at(String sec) =>
          WifiNetwork.fromJson(network('x', sec: sec));
      expect(at('open').joinable, isTrue);
      expect(at('open').needsPassword, isFalse);
      expect(at('wpa2').joinable, isTrue);
      expect(at('wpa2').needsPassword, isTrue);
      for (final notJoinable in ['wpa3', 'wpa', 'wep', 'enterprise', 'other']) {
        expect(at(notJoinable).joinable, isFalse, reason: notJoinable);
      }
    });
  });

  group('Disabled legacy station mode', () {
    test('never serializes or sends a legacy profile', () async {
      final device = _FakeDevice({});
      final api = device.connector;
      await expectLater(api.join('Office', password: 'not-a-real-key'),
          throwsUnsupportedError);
      await expectLater(api.status(), throwsUnsupportedError);
      await expectLater(api.rejoin(), throwsUnsupportedError);
      await expectLater(api.leave(), throwsUnsupportedError);
      expect(device.sent, isEmpty);
    });
    test('unexpected echoes are not included in scan errors', () {
      expect(RouterConnector.failureDetail({'msg': 'unexpected echo'}),
          'scan_failed');
    });
    test('a session that runs reports the leased address', () {
      final running = RouterConnection.fromJson({
        'ok': true,
        'data': {
          'running': true,
          'mode': 'sta',
          'ssid': 'Office',
          'ip': '10.0.0.9',
          'port': 8089
        },
      });
      expect(running.running, isTrue);
      expect(running.ip, '10.0.0.9');
      expect(running.port, 8089);
    });
  });

  group('AtTransport.commandForLog', () {
    test('never shows a network password', () {
      expect(
          AtTransport.commandForLog('AT+WSTA=Office,secret123'), 'AT+WSTA=…');
      expect(
          AtTransport.commandForLog('at+wsta=Office,secret123'), 'at+wsta=…');
      expect(AtTransport.commandForLog('AT+WSTA=on'), 'AT+WSTA=…');
      expect(AtTransport.commandForLog('AT+WSTA=off'), 'AT+WSTA=…');
      expect(AtTransport.commandForLog('AT+NAME="Clip 828B"'), 'AT+NAME=…');
    });
  });
}
