import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/auth/presentation/clip_account_page.dart';
import 'package:respeaker_app/src/features/device/data/clip_firmware.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_registration.dart';
import 'package:respeaker_app/src/features/device/data/clip_service.dart';
import 'package:respeaker_app/src/features/device/presentation/device_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final first = Uri.parse('tls://192.0.2.17:443');
  final changed = Uri.parse('tls://clip.test:7443');

  testWidgets('iOS defaults to one verified hostname on port 443',
      (tester) async {
    if (const bool.hasEnvironment('CLIP_API_ORIGIN')) return;
    final value = ClipServiceSettings.defaults!;
    expect(value, Uri.parse('tls://clip.costore.cc:443'));
    expect(value.clipAddress, 'clip.costore.cc');
    final service = ClipManagement.controller();
    expect(service.api.host, value.host);
    expect(service.bindingOrigin, 'tls://clip.costore.cc:443');
    for (final origin in ['tls://other.test', 'tls://clip.costore.cc:7443']) {
      expect(ClipManagement('phone', Uri.parse(origin)).bindingOrigin,
          isNot(service.bindingOrigin));
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('one address field accepts an optional custom port', () {
    for (final text in ['clip.test', ' Clip.TEST:443 ', 'https://CLIP.test/']) {
      final api = ClipServiceSettings.parseAddress(text);
      expect(api, Uri.parse('tls://clip.test:443'));
      expect(api.clipAddress, 'clip.test');
    }
    expect(ClipServiceSettings.parseAddress('clip.test:7443'), changed);
    expect(
        ClipServiceSettings.parseAddress('https://clip.test:7443/'), changed);
    expect(ClipServiceSettings.parseAddress('192.0.2.17'), first);
    for (final value in [
      'http://clip.test',
      'clip.test:',
      'clip.test:0',
      'clip.test:65536',
      'clip.test:333:44',
      'clip.test/mcp',
      'user@clip.test',
      'clip.test?token=z',
      'clip.test#fragment',
      'https://clip.test//',
      'clip.test\nabc'
    ]) {
      expect(
          () => ClipServiceSettings.parseAddress(value), throwsFormatException);
    }
  });

  test('one canonical TLS host and port for all devices', () {
    expect(ClipServiceSettings.parse(' Clip.TEST ', '7443'), changed);
    expect(ClipServiceSettings.parse('192.0.2.17', '443'), first);
    for (final invalid in [
      '',
      'https://example.test',
      'host:443',
      'tls://host',
      'host/path',
      'example.com?q=1',
      'alice@example.com',
      'bad host',
      'a..b',
      '10.1.1',
      '0.0.0.0',
      '333.0.0.1',
      'ftp://host',
      '-host.test',
      'bad!.test',
      'host#x',
      'host%20',
      'host\n.test',
      'host.',
    ]) {
      expect(() => ClipServiceSettings.parse(invalid, '443'),
          throwsFormatException);
    }
    for (final invalid in ['', '0', '65536', '44a', '+443', '-1', '22.5']) {
      expect(() => ClipServiceSettings.parse('clip.test', invalid),
          throwsFormatException);
    }
  });

  test(
      'change persists once, refreshes all consumers without changing phone identity',
      () async {
    final container = ProviderContainer(overrides: [
      initialClipServiceProvider.overrideWithValue(first),
    ]);
    addTearDown(container.dispose);
    final previous = container.read(clipServiceClientProvider('phone'));
    final oldFw = container.read(clipFirmwareProvider);
    expect(oldFw.service.api, first);
    final settings = container.read(clipServiceProvider.notifier);
    await settings.save('clip.test', '7443');
    expect(container.read(clipServiceProvider), changed);
    final updated = container.read(clipServiceClientProvider('phone'));
    expect(updated!.api, changed);
    expect(previous!.api, first);
    expect(await updated.fingerprint(), await previous.fingerprint());
    expect(container.read(clipServiceClientProvider('another'))!.api, changed);
    expect(container.read(clipFirmwareProvider).service.api, changed);
    expect(await ClipServiceSettings.restore(), changed);
    await expectLater(
        settings.save('not.valid/host', '8443'), throwsFormatException);
    expect(await ClipServiceSettings.restore(), changed);
    expect(container.read(clipServiceProvider), changed);
    await settings.save('192.0.2.17', '443');
    expect(
        await container.read(clipServiceClientProvider('phone'))!.fingerprint(),
        await previous.fingerprint());
    await settings.reset();
    expect(await ClipServiceSettings.restore(), ClipServiceSettings.defaults);
    expect(container.read(clipServiceProvider), ClipServiceSettings.defaults);
  });

  testWidgets(
      'service properties also offer first-time setup without a recorder',
      (tester) async {
    final scope = ProviderContainer(overrides: [
      initialClipServiceProvider.overrideWithValue(first),
      devicesListProvider.overrideWith((ref) async => []),
      clipRegistrationProvider.overrideWith((ref) => null),
    ]);
    addTearDown(scope.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: scope, child: const MaterialApp(home: ClipAccountPage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Service properties'));
    await tester.pumpAndSettle();
    expect(find.text('Save server address'), findsOneWidget);
    expect(find.text('Save for all devices'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('clip-service-host')),
        'https://first.example.test:7443/');
    await tester.tap(find.text('Save server address'));
    await tester.pumpAndSettle();
    expect(await ClipServiceSettings.restore(),
        Uri.parse('tls://first.example.test:7443'));
    expect(scope.read(clipFirmwareProvider).service.api,
        await ClipServiceSettings.restore());
    expect(find.text('first.example.test:7443'), findsOneWidget);
    expect(find.textContaining('Syncing'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('one save applies the domain and rechecks all known Clips',
      (tester) async {
    final origins = <Uri?>[];
    final container = ProviderContainer(overrides: [
      initialClipServiceProvider.overrideWithValue(first),
      clipRegistrationProvider.overrideWith((ref) {
        origins.add(ref.watch(clipServiceProvider));
        return null;
      }),
    ]);
    addTearDown(container.dispose);
    final client = clipServiceClientProvider(ClipManagement.controllerAccount);
    final phone = await container.read(client)!.fingerprint();
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ClipAccountPage())));
    await tester.pumpAndSettle();
    final domain = Uri.parse('tls://clip.costore.cc:443');
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Service properties'));
      await tester.pumpAndSettle();
      final address = find.byKey(const ValueKey('clip-service-host'));
      if (i == 0) {
        await tester.enterText(address, domain.host);
      } else {
        expect(tester.widget<TextFormField>(address).controller!.text,
            domain.host);
      }
      final save = find.byKey(const ValueKey('clip-service-save'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(container.read(client)!.api, domain);
      expect(container.read(clipFirmwareProvider).service.api, domain);
      expect(await container.read(client)!.fingerprint(), phone);
      expect(await ClipServiceSettings.restore(), domain);
    }
    expect(origins, [first, domain, domain]);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('shared properties validate before saving and survive reopening',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
        overrides: [initialClipServiceProvider.overrideWithValue(first)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ClipAccountPage())));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Service properties'));
    await tester.tap(find.text('Service properties'));
    await tester.pumpAndSettle();
    final address = find.byKey(const ValueKey('clip-service-host'));
    final port = find.byKey(const ValueKey('clip-service-port'));
    final save = find.byKey(const ValueKey('clip-service-save'));
    expect(find.text('192.0.2.17'), findsOneWidget);
    expect(find.text('443'), findsNothing);
    expect(port, findsNothing);
    await tester.enterText(address, 'clip.test:65536');
    await tester.scrollUntilVisible(save, 160,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(container.read(clipServiceProvider), first);
    expect(find.textContaining('port'), findsWidgets);
    await tester.enterText(address, 'clip.test:7443');
    await tester.scrollUntilVisible(save, 160,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(container.read(clipServiceProvider), changed);
    expect(find.text('clip.test:7443'), findsOneWidget);
    await tester.tap(find.text('Service properties'));
    await tester.pumpAndSettle();
    expect(find.text('clip.test:7443'), findsOneWidget);
    expect(port, findsNothing);
    await tester.enterText(address, 'discard-me.test');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(container.read(clipServiceProvider), changed);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
