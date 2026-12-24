import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/core/db/app_database.dart';
import 'package:respeaker_app/src/core/platform/credential_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cc.seeed.voice/tokens');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final vault = <String, String>{};
  bool unavailable = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    unavailable = false;
    vault.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (unavailable) throw PlatformException(code: 'keychain');
      final key = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return vault[key];
        case 'write':
          vault[key] = call.arguments['value'] as String;
          return null;
        case 'delete':
          vault.remove(key);
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('legacy account and device migration skip simulator data', () {
    for (final name in [
      'respeaker_app.db',
      'respeaker_app_28.db',
      'respeaker_app_user_43.db'
    ]) {
      expect(AppDatabase.isLegacyShard('/fixture/$name'), isTrue);
    }
    for (final name in [
      'respeaker_global.db',
      'respeaker_app_28.db-wal',
      'respeaker_app_sim_${'0' * 64}.db',
      'respeaker_app_sim_${'a' * 64}.db',
      'clip_devices_sim_${'b' * 64}.db',
    ]) {
      expect(AppDatabase.isLegacyShard('/fixture/$name'), isFalse);
    }
  });

  test('existing access and refresh credentials survive migration separately',
      () async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in [
      'auth_api_token',
      'auth_refresh_token',
      'sensecraft_auth_token',
      'sensecraft_auth_refresh_token',
    ]) {
      final fixture = 'fixture-$key';
      await prefs.setString(key, fixture);
      expect(await KeychainCredentials.read(key, legacy: true), fixture);
      expect(prefs.getString(key), isNull);
      expect(prefs.getBool('vault.$key'), isTrue);
      expect(await KeychainCredentials.read(key, legacy: true), fixture);
      expect(vault[key], fixture);
    }
    await KeychainCredentials.write('clip.upload.test', 'temporary');
    expect(prefs.containsKey('clip.upload.test'), isFalse);
    await KeychainCredentials.write('clip.upload.test', null);
    expect(vault.length, 4);
    expect(await KeychainCredentials.read('clip.upload.test'), isNull);
  });

  test('a failed Keychain write leaves the old preference for retry', () async {
    const key = 'auth_api_token';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, 'fixture');
    unavailable = true;
    await expectLater(KeychainCredentials.read(key, legacy: true),
        throwsA(isA<PlatformException>()));
    expect(prefs.getString(key), 'fixture');
    expect(prefs.containsKey('vault.$key'), isFalse);
    unavailable = false;
    expect(await KeychainCredentials.read(key, legacy: true), 'fixture');
    expect(prefs.containsKey(key), isFalse);
  });

  test('unmarked Keychain entries never restore a login after reinstall',
      () async {
    vault['auth_api_token'] = 'old';
    vault['clip.upload.test'] = 'old';
    expect(
        await KeychainCredentials.read('auth_api_token', legacy: true), isNull);
    expect(await KeychainCredentials.read('clip.upload.test'), isNull);
  });

  test('sign-out still prevents relogin when Keychain deletion is delayed',
      () async {
    const key = 'clip.upload.test';
    await KeychainCredentials.write(key, 'temporary');
    unavailable = true;
    await expectLater(KeychainCredentials.write(key, null),
        throwsA(isA<PlatformException>()));
    unavailable = false;
    expect(await KeychainCredentials.read(key), isNull);
    await KeychainCredentials.write(key, null);
    expect(vault.containsKey(key), isFalse);
  });
}
