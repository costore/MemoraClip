// Run from mobile/app with: flutter test test/manual/verify_domain.dart
// This contacts the public service without registering a recorder. Omit the
// _test.dart suffix so the default test suite stays offline.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_mcp.dart';

void main() {
  test('public service uses the iOS domain, system trust and one MCP origin',
      () async {
    // On the host, credentials for this test account stay in process memory.
    expect(Platform.isIOS, isFalse);
    // Exercise the iOS default without supplying a server override.
    final previous = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const domain = 'clip.costore.cc';
    final api = ClipManagement.configured('isolated-domain-check');
    expect(api.api.host, domain);
    expect(api.bindingOrigin, 'tls://$domain:443');
    final target = await api.target();
    expect(target.accountId == await api.fingerprint(), isTrue);
    expect(target.serviceName, domain);
    expect(target.displayAddress, domain);
    expect(ClipTarget.publicRoute(await target.resolvePeer()), isTrue);
    final mcp = await ClipMcp(api).status();
    expect(mcp.url, Uri.parse('https://$domain/mcp'));
    expect(mcp.deviceCount, 0);
    expect(mcp.connected, isFalse);
  }, timeout: const Timeout(Duration(seconds: 40)));
}
