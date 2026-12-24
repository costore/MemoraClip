import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_router_onboarding.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

void main() {
  const key = 'X' 'Y' 'Z' '!' ' ' ' ' ',' '=';
  test('empty list, same-name update, fifth network and rejected sixth', () {
    final saved = <String>[];
    for (var n = 0; n < 5; n++) {
      expect(WifiRouterOnboarding.validate(saved, 'AP$n', key), isNull);
      saved.add('AP$n');
    }
    expect(WifiRouterOnboarding.validate(saved, 'AP0', key), isNull);
    expect(WifiRouterOnboarding.validate(saved, 'AP5', key), 'profiles_full');
    saved.clear();
    expect(WifiRouterOnboarding.validate(saved, 'AP5', key), isNull);
  });

  test('limits are UTF-8 bytes and special characters are preserved', () {
    expect(WifiRouterOnboarding.validate([], '热点#= ,"\n', key), isNull);
    expect(
        WifiRouterOnboarding.validate([], '语' * 10 + 'ab', 'a' * 63), isNull);
    for (final bad in ['', '语' * 11, 'a\x00b']) {
      expect(WifiRouterOnboarding.validate([], bad, key), 'invalid_parameter');
    }
    for (final bad in ['', 'a' * 7, 'a' * 64, 'a' * 8 + '\x00']) {
      expect(
          WifiRouterOnboarding.validate([], 'name', bad), 'invalid_parameter');
    }
  });

  test('reorder to the front, end and same index', () {
    expect(WifiRouterOnboarding.moveDestination(0, 4, 5), 4);
    expect(WifiRouterOnboarding.moveDestination(4, 0, 5), 0);
    expect(WifiRouterOnboarding.moveDestination(3, 3, 5), 3);
    expect(
        () => WifiRouterOnboarding.moveDestination(1, 3, 1), throwsRangeError);
  });

  test('empty password is only allowed on a compatible, non-WPA2 network', () {
    expect(
        WifiRouterOnboarding.validate([], 'Open', '', allowOpen: true), isNull);
    expect(WifiRouterOnboarding.validate([], 'Open', ' ', allowOpen: true),
        'invalid_parameter');
    expect(WifiRouterOnboarding.validate([], 'Open', ''), 'invalid_parameter');
    for (final security in ['wpa2', 'wpa3', 'open', 'wep', 'enterprise', '']) {
      final network =
          WifiNetwork.fromJson({'ssid': 'AP', 'band': '5', 'sec': security});
      expect(WifiRouterOnboarding.supported(network), security == 'wpa2');
      expect(WifiRouterOnboarding.supported(network, allowOpen: true),
          security == 'wpa2' || security == 'open');
    }
  });
}
