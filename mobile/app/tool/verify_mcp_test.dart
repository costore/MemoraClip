// Driven by server/tests/sdk_interop.py. All data is synthetic and loopback only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/core/platform/credential_store.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_mcp.dart';
import 'package:respeaker_app/src/features/device/data/clip_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _firstRecorder(Directory root, int port, String device) async {
  // This Flutter test is launched from tool/ by the server fixture. It must
  // use isolated preferences even when run on a developer's Mac.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  final settings = ProviderContainer(overrides: [
    initialClipServiceProvider.overrideWithValue(null),
  ]);
  addTearDown(settings.dispose);
  final uri = ClipServiceSettings.parseAddress('localhost:$port');
  await settings.read(clipServiceProvider.notifier).save(uri.host, '$port');
  final saved = await ClipServiceSettings.restore();
  expect(saved, Uri(scheme: 'tls', host: 'localhost', port: port));
  final api = ClipManagement(ClipManagement.controllerAccount, saved!,
      context: SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates('${root.path}/cert.pem'));
  final target = await api.target();
  expect(target.serviceName, 'localhost');
  expect(target.server, matches(r'^id:[0-9a-f]{8}$'));
  final mcp = ClipMcp(api);
  final before = await mcp.status();
  expect(before.url.toString(), 'https://localhost:$port/mcp');
  expect(before.deviceCount, 0);
  await api.register(device);
  expect((await mcp.status()).deviceCount, 1);
  final grant = await api.issue(device, target);
  grant.secret.clear();
  expect((await api.status(device))['pending_scope_id'], grant.scope);
}

void main() {
  test('Clip phone and ChatGPT SDK share only the authorized recording scope',
      () async {
    final root = Directory(Platform.environment['CLIP_MCP_TEST_DIR']!);
    final fixture = jsonDecode(
      await File('${root.path}/phone.json').readAsString(),
    ) as Map<String, dynamic>;
    final port = fixture['port'] as int;
    const key = ClipManagement.phoneKey;
    await CredentialStore.write(key, fixture['seed'] as String);
    addTearDown(() => CredentialStore.write(key, null));

    final device = fixture['device'] as String;
    if (fixture['first'] == true) {
      await _firstRecorder(root, port, device);
      return;
    }
    final origin = Uri(scheme: 'tls', host: '127.0.0.1', port: port);
    final api = ClipManagement(ClipManagement.controllerAccount, origin,
        context: SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates('${root.path}/keys/api/test-ca.pem'));
    final mcp = ClipMcp(api);
    final qr = fixture['qr'] as String?;
    if (qr != null) await api.register(device);
    final phones =
        ClipLinkedPhones.fromStatus(await api.status(device), device);
    expect(phones?.entries.single.current, isTrue);
    final status = await mcp.status();
    expect(status.url.toString(), 'https://127.0.0.1:$port/mcp');
    expect(status.deviceCount, 1);
    if (qr != null) {
      expect(status.connected, isFalse);
      final pending = await mcp.preview(qr, status);
      expect(pending.code, fixture['code']);
      expect(pending.deviceCount, 1);
      await mcp.decide(pending, allow: true);
      // A request only becomes a grant once the client exchanges its code.
      expect((await mcp.status()).connected, isFalse);
    } else {
      expect(status.connected, isTrue);
      expect(status.expires!.isAfter(DateTime.now()), isTrue);
      await mcp.disconnect();
      expect((await mcp.status()).connected, isFalse);
      expect((await api.status(device))['phone_count'], 1);
    }
  });
}
