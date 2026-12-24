import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// iOS stores tokens and binding references in the device-only Keychain.
/// Other platforms retain the existing account store. Separate upload tokens
/// are kept in memory on platforms without a secure backend.
class CredentialStore {
  static final _ephemeral = <String, String>{};

  static Future<String?> read(String key, {bool legacy = false}) async {
    if (Platform.isIOS) return KeychainCredentials.read(key, legacy: legacy);
    if (!legacy) return _ephemeral[key];
    return (await SharedPreferences.getInstance()).getString(key);
  }

  static Future<void> write(String key, String? value,
      {bool legacy = false}) async {
    if (Platform.isIOS) {
      await KeychainCredentials.write(key, value, legacy: legacy);
    } else if (!legacy) {
      if (value == null) {
        _ephemeral.remove(key);
      } else {
        _ephemeral[key] = value;
      }
    } else {
      final prefs = await SharedPreferences.getInstance();
      if (value != null) {
        await prefs.setString(key, value);
      } else {
        await prefs.remove(key);
      }
    }
  }
}

/// No secrets are copied back to preferences. The installation marker prevents
/// a surviving Keychain item from restoring a login after uninstall.
class KeychainCredentials {
  static const _vault = MethodChannel('cc.seeed.voice/tokens');

  static Future<String?> read(String key, {bool legacy = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = legacy ? prefs.getString(key) : null;
    if (prefs.getBool('vault.$key') != true) {
      if (previous == null || previous.isEmpty) return null;
      await write(key, previous, legacy: true);
      return previous;
    }
    final value = await _vault.invokeMethod<String>('read', {'key': key});
    if (previous != null && value != null) await prefs.remove(key);
    return value;
  }

  static Future<void> write(String key, String? value,
      {bool legacy = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (value != null) {
      // Keep the previous credential until both writes have succeeded.
      await _vault.invokeMethod<void>('write', {'key': key, 'value': value});
      if (!await prefs.setBool('vault.$key', true)) {
        throw StateError('Keychain marker unavailable');
      }
      if (legacy) await prefs.remove(key);
    } else {
      // A device lock can defer Keychain access. Invalidate the local login
      // first, and propagate any deletion error so the caller can retry.
      if (legacy) await prefs.remove(key);
      await prefs.remove('vault.$key');
      await _vault.invokeMethod<void>('delete', {'key': key});
    }
  }
}
