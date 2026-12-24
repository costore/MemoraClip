import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import 'clip_management.dart';

extension ClipServiceAddress on Uri {
  String get clipAddress => hasPort && port != 443 ? authority : host;
}

/// Bootstrap reads the shared address before any device can start polling.
final initialClipServiceProvider =
    Provider<Uri?>((ref) => ClipServiceSettings.defaults);

final clipServiceProvider =
    NotifierProvider<ClipServiceSettings, Uri?>(ClipServiceSettings.new);

/// Each account has one client for the current origin, independent of BLE ID.
final clipServiceClientProvider =
    Provider.family<ClipManagement?, String>((ref, account) {
  final origin = ref.watch(clipServiceProvider);
  if (origin == null || account == ClipManagement.offlineTest) return null;
  return ClipManagement(account, origin);
});

class ClipServiceSettings extends Notifier<Uri?> {
  static const _key = 'clip.service.origin';

  @override
  Uri? build() => ref.watch(initialClipServiceProvider);

  static Uri? get defaults {
    if (!ClipManagement.available) return null;
    final api = ClipManagement.controller().api;
    return parse(api.host, api.hasPort ? api.port.toString() : '443');
  }

  static bool validHost(String raw) {
    final host = raw.trim();
    if (host.isEmpty || host.length > 253) return false;
    if (RegExp(r'^[0-9.]+$').hasMatch(host)) {
      final address = InternetAddress.tryParse(host);
      return address != null &&
          address.type == InternetAddressType.IPv4 &&
          address.address == host &&
          address.rawAddress.first > 0 &&
          address.rawAddress.first < 224;
    }
    return ClipGrant.validServiceName(host.toLowerCase());
  }

  static bool validPort(String raw) {
    final port = raw.trim();
    return RegExp(r'^[0-9]{1,5}$').hasMatch(port) &&
        int.parse(port) >= 1 &&
        int.parse(port) <= 65535;
  }

  static Uri parse(String host, String port) {
    if (!validHost(host) || !validPort(port)) {
      throw const FormatException('Invalid TLS endpoint');
    }
    return Uri(
        scheme: 'tls',
        host: host.trim().toLowerCase(),
        port: int.parse(port.trim()));
  }

  /// The field accepts a pasted HTTPS origin as an address. Clip commands
  /// still use the authenticated control protocol on the TLS listener.
  static Uri parseAddress(String raw) {
    final match = RegExp(r'^(?:https://)?([^/:?#@\s]+)(?::([0-9]{1,5}))?/?$',
            caseSensitive: false)
        .firstMatch(raw.trim());
    if (match == null) throw const FormatException('Invalid service address');
    return parse(match[1]!, match[2] ?? '443');
  }

  static Future<Uri?> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.get(_key);
    if (raw == null) return defaults;
    if (raw is! String) return null;
    try {
      final saved = ClipManagement.parseOrigin(raw);
      return parse(saved.host, saved.hasPort ? saved.port.toString() : '443');
    } on ManagementError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> save(String host, String port) async {
    final origin = parse(host, port);
    if (origin == state) return;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_key, origin.toString())) {
      throw StateError('Service settings unavailable');
    }
    state = origin;
  }

  Future<void> reset() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_key)) {
      throw StateError('Service settings unavailable');
    }
    state = defaults;
  }
}
