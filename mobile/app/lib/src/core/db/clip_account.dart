import 'package:flutter/foundation.dart';

/// The iOS installation preserves the existing device and recording databases.
/// The TLS service identity is separate from the local database.
abstract final class ClipAccount {
  static bool get enabled =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  // Reuse the offline shard from earlier Memora simulator builds.
  static const offline =
      'sim_0000000000000000000000000000000000000000000000000000000000000000';

  static bool isIsolated(String? value) =>
      value != null && RegExp(r'^(sim|clip)_[0-9a-f]{64}$').hasMatch(value);

  /// Only the metadata library, the device controls and Memora settings
  /// are available in this installation. This covers incoming links too.
  static String? redirect(String path) {
    if (path == '/devices' ||
        path == '/recordings' ||
        path == '/settings' ||
        path == '/settings/permissions' ||
        path == '/settings/language' ||
        RegExp(r'^/device/[^/]+(?:/firmware|/wifi-transfer|/wifi-router|/linked-phones)?$')
            .hasMatch(path)) {
      return null;
    }
    return '/devices';
  }
}
