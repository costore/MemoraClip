import 'dart:convert';

import 'package:sensecraft_voice/sensecraft_voice.dart';

/// The Clip scans the air and joins the selected network. The phone never
/// joins the network or persists its password.
class WifiRouterOnboarding {
  static const capacity = 5;

  static bool supported(WifiNetwork network, {bool allowOpen = false}) =>
      network.joinable && (network.needsPassword || allowOpen);

  static String? validate(List<String> profiles, String name, String password,
      {bool allowOpen = false}) {
    if (!profiles.contains(name) && profiles.length >= capacity) {
      return 'profiles_full';
    }
    final n = utf8.encode(name).length;
    final p = utf8.encode(password).length;
    if (n < 1 ||
        n > 32 ||
        (p < 8 && !(allowOpen && p == 0)) ||
        p > 63 ||
        name.contains('\x00') ||
        password.contains('\x00')) {
      return 'invalid_parameter';
    }
    return null;
  }

  static int moveDestination(int source, int insertion, int count) {
    RangeError.checkValueInInterval(source, 0, count - 1);
    return RangeError.checkValueInInterval(insertion, 0, count - 1);
  }
}
