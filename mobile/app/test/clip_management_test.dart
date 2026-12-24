import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/core/platform/credential_store.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';

void main() {
  test('rejects local DNS results for cloud relay and accepts public NAT64',
      () {
    for (final address in [
      '127.0.0.1',
      '0.0.0.0',
      '10.2.3.4',
      '100.72.4.9',
      '172.31.1.2',
      '192.168.1.1',
      '169.254.0.3',
      '224.0.0.1',
      '255.255.255.255',
      '::',
      '::1',
      '::ffff:127.0.0.1',
      '::ffff:192.168.0.10',
      '64:ff9b::a00:1',
      'fc00::23',
      'fe80::8',
      'ff02::1'
    ]) {
      expect(ClipTarget.publicRoute(InternetAddress(address)), isFalse,
          reason: address);
    }
    expect(ClipTarget.publicRoute(InternetAddress('64:ff9b::808:808')), isTrue);
    expect(ClipTarget.publicRoute(InternetAddress('8.8.8.8')), isTrue);
  });
  test('the cloud grant keeps its identity while the route follows DNS', () {
    final info = {
      'server': '192.0.2.10',
      'port': 443,
      'permission': 'clip.upload',
      'trust': ClipTarget.trust
    };
    final target =
        ClipTarget.fromApi(info, origin: Uri.parse('tls://clip.costore.cc'));
    final custom =
        ClipTarget.fromApi(info, origin: Uri.parse('tls://other.test'));
    expect(custom.serviceName, 'other.test');
    expect(custom.displayAddress, 'other.test');
    expect(
        ClipTarget.fromApi(info,
                origin: Uri.parse('tls://clip.costore.cc:7443'))
            .serviceName,
        'clip.costore.cc');
    expect(
        ClipTarget.fromApi({...info, 'port': 8443},
                origin: Uri.parse('tls://other.test:7443'))
            .displayAddress,
        'other.test:8443');
    expect(
        ClipTarget.fromApi(info, origin: Uri.parse('tls://192.0.2.10'))
            .serviceName,
        isNull);
    expect(target.serviceName, 'clip.costore.cc');
    expect(target.displayAddress, 'clip.costore.cc');
    expect(target.matches('192.0.2.10', 443), isTrue);
    expect(target.matches('192.0.2.2', 443), isFalse);
    expect(const ClipTarget('192.0.2.10', 7443).serviceName, isNull);
    expect(const ClipTarget('192.0.2.6', 443).serviceName, isNull);
    expect(
        const ClipTarget('192.0.2.6', 7443).displayAddress, '192.0.2.6:7443');
  });
  test(
      'a new service name resolves on each relay open, never to the grant ID on failure',
      () async {
    final info = {
      'server': '192.0.2.10',
      'port': 7443,
      'permission': 'clip.upload',
      'trust': ClipTarget.trust,
    };
    final hosts = <String>[];
    Future<List<InternetAddress>> dns(String host) async {
      hosts.add(host);
      return [
        InternetAddress('127.0.0.1'),
        if (hosts.length < 4) InternetAddress('192.0.2.${20 + hosts.length}')
      ];
    }

    final old =
        ClipTarget.fromApi(info, origin: Uri.parse('tls://first.example.test'));
    final next =
        ClipTarget.fromApi(info, origin: Uri.parse('tls://new.example.test'));
    expect((await old.resolvePeer(lookup: dns)).address, '192.0.2.21');
    expect((await next.resolvePeer(lookup: dns)).address, '192.0.2.22');
    expect((await next.resolvePeer(lookup: dns)).address, '192.0.2.23');
    await expectLater(
        next.resolvePeer(lookup: dns), throwsA(isA<SocketException>()));
    expect(
        hosts, ['first.example.test', ...List.filled(3, 'new.example.test')]);
  });
  final denied = throwsA(isA<ManagementError>());
  test('a domain-only server has no IP address to use as a fallback', () async {
    final info = {
      'server': 'id:fe02a145',
      'port': 443,
      'permission': 'clip.upload',
      'trust': ClipTarget.trust
    };
    final origin = Uri.parse('tls://private.example.test');
    final target = ClipTarget.fromApi(info, origin: origin);
    expect(target.serviceName, origin.host);
    expect(target.displayAddress, origin.host);
    expect(target.matches('id:fe02a145', 443), isTrue);
    expect(target.serviceId, [0xfe, 2, 0xa1, 0x45]);
    expect(target.matches('254.2.161.69', 443), isFalse);
    expect(target.installedOn({...info, 'host': origin.host}), isTrue);
    expect(
        ClipTarget.fromApi({...info, 'server': '192.0.2.10'}, origin: origin)
            .installedOn(
                {...info, 'server': 'id:c000020a', 'host': origin.host}),
        isTrue);
    await expectLater(target.resolvePeer(lookup: (_) async => []),
        throwsA(isA<SocketException>()));
    expect(() => ClipTarget.fromApi(info), denied);
    expect(() => ClipTarget.fromApi(info, origin: Uri.parse('tls://192.0.2.5')),
        denied);
    for (final id in [
      'id:00000000',
      'id:abcd',
      'id:!1234567',
      'id:abcdefff00'
    ]) {
      expect(() => ClipTarget.fromApi({...info, 'server': id}, origin: origin),
          denied);
    }
  });
  test(
      'only explicit TLS origins, no HTTP paths, credentials, query or fragments',
      () {
    if (!ClipManagement.available) {
      expect(() => ClipManagement.controller(), denied);
    }
    for (final value in [
      'https://example.test',
      'http://example.test',
      'tls://user@example.test',
      'tls://example.test:0',
      'tls://example.test:65536',
      'tls://example.test?token=1',
      'tls://example.test#fragment',
      'tls://example.test/v1',
      'tls:/relative'
    ]) {
      expect(
          () => ClipManagement('a', ClipManagement.parseOrigin(value)), denied);
    }
    final origin = Uri.parse('tls://example.test:8443');
    expect(ClipManagement('a', origin).api, origin);
  });

  test('fresh TLS installation ignores unrelated web credentials', () async {
    const oldOrigin = 'https://192.0.2.5';
    final key = 'clip.controller.${sha256.convert(utf8.encode(oldOrigin))}';
    final token = 'a' * 64;
    await CredentialStore.write(key, token);
    final service = ClipManagement(
        ClipManagement.controllerAccount, Uri.parse('tls://192.0.2.5:443'));
    final same = ClipManagement(
        ClipManagement.controllerAccount, Uri.parse('tls://192.0.2.5'));
    expect(service.bindingOrigin, 'tls://192.0.2.5:443');
    expect(await service.fingerprint(),
        isNot(sha256.convert(ascii.encode(token)).toString()));
    expect(await same.fingerprint(), await service.fingerprint());
    expect(await CredentialStore.read(key), token);
    await CredentialStore.write(key, null);
  });

  test('TLS target binds address, port, grant permission and DTLS trust', () {
    const valid = {
      'server': '192.0.2.8',
      'port': 443,
      'trust': ClipTarget.trust,
      'permission': 'clip.upload'
    };
    final t = ClipTarget.fromApi(valid);
    expect(t.matches('192.0.2.8', 443), isTrue);
    expect(t.matches('192.0.2.8', 444), isFalse);
    for (final field in [
      {'trust': 'udp'},
      {'permission': 'admin'},
      {'port': 0},
      {'port': 65536},
      {'port': '443'},
      for (final ip in [
        'claude_host',
        '127.0.0.1',
        '0.0.0.0',
        '::1',
        '224.0.0.1',
        '255.255.255.255'
      ])
        {'server': ip},
    ]) {
      expect(() => ClipTarget.fromApi({...valid, ...field}), denied);
    }
  });
}
