import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/app/theme/memora.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_router_page.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_controller.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

class _Networks {
  final saved = ['Studio', 'Office'];
  final requests = <String>[];
  bool empty = false;
  bool active = false;
  bool? wifiProbe;
  bool? wifiEdit;
  int writes = 0;
  bool failJoin = false;
  late final control =
      ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
    requests.add(cmd);
    final data = <String, dynamic>{};
    switch (cmd) {
      case 'AT+UP?':
        data.addAll({
          'device': '1122334455667788',
          'count': 0,
          'active': active,
          if (wifiProbe != null) 'wifi_probe': wifiProbe,
          if (wifiEdit != null) ...{'wifi_edit': wifiEdit, 'wifi_idle': false},
          'phase': active ? 'joining' : 'idle',
          'profile': 0,
        });
      case 'AT+NET?':
        data['open_mask'] = 0;
        data['profiles'] = [
          for (final name in saved)
            utf8
                .encode(name)
                .map((c) => c.toRadixString(16).padLeft(2, '0'))
                .join()
        ];
      case 'AT+WSCAN?':
      case 'AT+WSCAN':
        final networks = [
          if (!empty) ...[
            {'ssid': 'Office', 'band': '5', 'rssi': -46, 'sec': 'wpa2'},
            {'ssid': 'Lobby', 'band': '2.4', 'rssi': -66, 'sec': 'wpa3'},
            {'ssid': 'Desk', 'band': '5', 'rssi': -50, 'sec': 'wpa2'},
            {'ssid': 'Cafe', 'band': '5', 'rssi': -69, 'sec': 'open'},
          ]
        ];
        data.addAll({'total': networks.length, 'networks': networks});
      case 'AT+NET=C,2':
        if (failJoin) throw const ClipControlException('busy');
        active = true;
      case 'AT+NET=C,0':
        active = true;
      case 'AT+NET=D,1':
        saved.removeAt(1);
      case 'AT+NET=M,1,0':
        saved.insert(0, saved.removeAt(1));
      default:
        throw StateError('Unexpected network command');
    }
    return {'ok': true, 'data': data};
  }, (frames) async {
    expect(frames.first, startsWith('AT+CFG=B,H,'));
    expect(frames.last, 'AT+CFG=C');
    writes++;
    if (!saved.contains('Desk')) saved.add('Desk');
    return {'ok': true};
  }, () => 20);
}

Future<_Networks> _screen(WidgetTester tester,
    {double width = 390,
    double scale = 1,
    bool active = false,
    bool? wifiProbe,
    bool? wifiEdit}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.reset);
  final radio = _Networks()
    ..active = active
    ..wifiEdit = wifiEdit
    ..wifiProbe = wifiProbe;
  final m = WifiTransferController('clip',
      getControl: () => radio.control, management: null, account: null);
  await m.start();
  await tester.pumpWidget(ProviderScope(
      overrides: [
        wifiTransferControllerProvider('clip').overrideWith((ref) => m),
      ],
      child: MaterialApp(
          theme: Memora.light(),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
              minScaleFactor: scale, maxScaleFactor: scale, child: child!),
          home: const WifiRouterPage(deviceId: 'clip'))));
  await tester.pumpAndSettle();
  return radio;
}

Future<void> tap(WidgetTester tester, String label) async {
  final finder = find.text(label);
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200,
        scrollable: find.byType(Scrollable).first);
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets('nearby networks are the only way to add Wi-Fi', (tester) async {
    final radio = await _screen(tester, active: true, wifiProbe: true);
    expect(find.text('Add a network'), findsNothing);
    expect(find.text('Other network'), findsNothing);
    expect(find.text('Use iPhone Wi-Fi'), findsNothing);
    expect(find.text('Nearby networks'), findsOneWidget);
    await tap(tester, 'Scan');
    await tap(tester, 'Desk');
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'password');
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 1);
    expect(radio.requests.where((s) => s.startsWith('AT+OWN')), isEmpty);
  }, variant: ios);

  testWidgets('automatic retry allows scanning and testing a saved network',
      (tester) async {
    final radio = await _screen(tester, active: true, wifiProbe: true);
    await tap(tester, 'Scan');
    expect(radio.requests, contains('AT+WSCAN'));
    await tap(tester, 'Studio');
    await tap(tester, 'Test connection');
    expect(radio.requests, contains('AT+NET=C,0'));
  }, variant: ios);

  testWidgets('save and reorder during uploads without taking over the radio',
      (tester) async {
    final radio = await _screen(tester, active: true, wifiEdit: true);
    await tap(tester, 'Office');
    expect(find.text('Test connection'), findsNothing);
    await tap(tester, 'Make preferred');
    expect(radio.saved.first, 'Office');
    await tap(tester, 'Last scan');
    expect(radio.requests, contains('AT+WSCAN?'));
    await tap(tester, 'Desk');
    await tester.enterText(find.byType(TextField), 'password');
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 1);
    expect(radio.requests, isNot(contains('AT+WSCAN')));
    expect(radio.requests.where((s) => s.startsWith('AT+NET=C')), isEmpty);
    expect(radio.requests.where((s) => s.startsWith('AT+OWN')), isEmpty);
  }, variant: ios);

  testWidgets('edit existing password during recording without a scan',
      (tester) async {
    final radio = await _screen(tester, wifiEdit: true);
    await tap(tester, 'Office');
    expect(find.text('Test connection'), findsNothing);
    await tap(tester, 'Change password');
    await tester.enterText(find.byType(TextField), 'password');
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 1);
    expect(radio.requests.where((s) => s.startsWith('AT+WSCAN')), isEmpty);
  }, variant: ios);

  testWidgets('empty previous scan never turns on the radio', (tester) async {
    final radio = await _screen(tester, wifiEdit: true);
    radio.empty = true;
    await tap(tester, 'Last scan');
    expect(find.textContaining('No saved scan results'), findsOneWidget);
    expect(radio.requests, contains('AT+WSCAN?'));
    expect(radio.requests, isNot(contains('AT+WSCAN')));
    expect(radio.writes, 0);
  }, variant: ios);

  test('a recording or transfer takes precedence over radio tests', () async {
    final radio = _Networks()
      ..active = true
      ..wifiProbe = true;
    final model = WifiTransferController('clip',
        getControl: () => radio.control, management: null, account: null);
    addTearDown(model.dispose);
    await model.start();
    expect(model.canManageWifi, isTrue);
    expect(model.canReadCatalog, isFalse);
    model.live = const {'recording': true};
    expect(model.canManageWifi, isFalse);
    model.live = const {};
    for (final phase in ['handshake', 'sending', 'committing', 'streaming']) {
      model.status = {...model.status, 'phase': phase};
      expect(model.canManageWifi, isFalse);
    }
  });

  for (final flag in [null, false]) {
    testWidgets('non-interruptible work keeps network changes locked ($flag)',
        (tester) async {
      final radio = await _screen(tester, active: true, wifiProbe: flag);
      await tap(tester, 'Office');
      await tap(tester, 'Scan');
      expect(find.byType(TextField), findsNothing);
      expect(radio.requests, isNot(contains('AT+WSCAN')));
      expect(radio.writes, 0);
    }, variant: ios);
  }

  testWidgets('opening saved network does not connect or change settings',
      (tester) async {
    final radio = await _screen(tester);
    expect(find.text('Wi-Fi settings'), findsOneWidget);
    expect(find.text('Manage uploads'), findsNothing);
    expect(find.text('Cloud uploads'), findsNothing);
    expect(find.text('管理上传'), findsNothing);
    await tap(tester, 'Office');
    expect(find.text('Test connection'), findsOneWidget);
    expect(find.text('Change password'), findsOneWidget);
    expect(radio.requests.where((c) => c.startsWith('AT+NET=')), isEmpty);
    await tap(tester, 'Make preferred');
    expect(radio.saved.first, 'Office');
    await tap(tester, 'Studio');
    await tap(tester, 'Forget network');
    expect(radio.saved, hasLength(2));
    await tap(tester, 'Cancel');
    expect(radio.saved, hasLength(2));
    await tap(tester, 'Studio');
    await tap(tester, 'Forget network');
    await tap(tester, 'Forget');
    expect(radio.saved, ['Office']);
    expect(radio.requests.any((s) => s.startsWith('AT+OWN')), isFalse);
  }, variant: ios);

  testWidgets(
      'scan excludes saved names and cannot provision unsupported Wi-Fi',
      (tester) async {
    final radio = await _screen(tester);
    await tap(tester, 'Scan');
    expect(find.text('Office'), findsOneWidget);
    await tap(tester, 'Lobby');
    expect(find.byType(TextField), findsNothing);
    await tap(tester, 'Desk');
    expect(find.byType(TextField), findsOneWidget);
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    await tester.enterText(input, '123');
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 0);
    await tester.enterText(input, 'password');
    final before = radio.requests.length;
    await tester.pump(const Duration(seconds: 17));
    expect(radio.requests, hasLength(before));
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 1);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Desk'), findsOneWidget);
    expect(find.text('Connected'), findsNothing);
    expect(radio.requests.any((s) => s.startsWith('AT+OWN')), isFalse);
  }, variant: ios);

  test('a failed connection test still shows a newly saved network for retry',
      () async {
    final radio = _Networks()..failJoin = true;
    final m = WifiTransferController('clip',
        getControl: () => radio.control, management: null, account: null);
    addTearDown(m.dispose);
    await m.start();
    expect(await m.saveNetwork('Desk', 'password', test: true), isFalse);
    expect(m.error, 'busy');
    expect(m.profiles.last, 'Desk');
    expect(m.wifiReady, isFalse);
    radio.failJoin = false;
    expect(await m.testNetwork(2), isTrue);
    expect(m.active, isTrue);
    expect(m.wifiReady, isFalse);
    expect(radio.writes, 1);
  });

  testWidgets('a nearby open network needs no password or extra toggle',
      (tester) async {
    final radio = await _screen(tester);
    await tap(tester, 'Scan');
    await tap(tester, 'Cafe');
    expect(find.textContaining('needs no password'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(Switch), findsNothing);
    await tap(tester, 'Save on Clip');
    expect(radio.writes, 1);
    expect(find.byType(TextField), findsNothing);
  }, variant: ios);

  testWidgets('empty nearby results allow rescan at large text sizes',
      (tester) async {
    final radio = await _screen(tester, width: 320, scale: 1.4);
    radio.empty = true;
    await tap(tester, 'Scan');
    expect(find.textContaining('No other networks'), findsOneWidget);
    radio.empty = false;
    await tap(tester, 'Rescan');
    expect(find.text('Desk'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(radio.writes, 0);
  }, variant: ios);
}
