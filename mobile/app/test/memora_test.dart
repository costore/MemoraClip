import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:respeaker_app/src/core/l10n/app_localizations.dart';
import 'package:respeaker_app/src/features/device/data/device_repository.dart';
import 'package:respeaker_app/src/features/device/presentation/device_details_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/app/router/app_router.dart';
import 'package:respeaker_app/src/app/theme/memora.dart';
import 'package:respeaker_app/src/core/db/account_db_key.dart';
import 'package:respeaker_app/src/core/db/app_database.dart';
import 'package:respeaker_app/src/core/db/clip_account.dart';
import 'package:respeaker_app/src/features/auth/presentation/clip_account_page.dart';
import 'package:respeaker_app/src/features/auth/presentation/login_landing_page.dart';
import 'package:respeaker_app/src/features/auth/presentation/third_party_login_provider.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_owner_photos.dart';
import 'package:respeaker_app/src/features/device/data/clip_registration.dart';
import 'package:respeaker_app/src/features/device/data/clip_service.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_linked_phones_page.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_relay_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/device_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/device_page.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_page.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _remote = 'AA:BB:CC:DD:EE:02';

class _Repository implements DeviceRepository {
  String? removed;

  @override
  Future<void> delete(String id) async => removed = id;

  @override
  Future<Device?> getById(String id) async => Device(
      id: id,
      name: 'Clip 01',
      model: 'Clip',
      batteryPercent: 74,
      isOnline: false,
      firmwareVersion: '1.4.5');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NewDeviceRepository extends _Repository {
  bool pending = true;
  int saves = 0;
  @override
  Future<List<Device>> listAll() async => [
        (await super.getById(_remote))!
            .copyWith(setupPending: pending, isOnline: true)
      ];
  @override
  Future<bool> finishSetup(String id, String hardwareId) async {
    expect((id, hardwareId), (_remote, '1122334455667788'));
    saves++;
    pending = false;
    return true;
  }
}

class _SetupRelay extends ClipRelayController {
  _SetupRelay()
      : super(ClipManagement('setup', Uri.parse('tls://example.test')));
  bool available = true;
  void change(bool value) {
    available = value;
    notifyListeners();
  }

  @override
  bool ready(String id) => available && id == _remote;
}

class _Setup extends WifiTransferController {
  _Setup()
      : super(_remote,
            getControl: () => null,
            management: null,
            account: ClipAccount.offline) {
    connected = true;
    profiles = ['Studio'];
    status = {'device': '1122334455667788', 'profile': 0};
  }
  void update({bool wifi = false, bool cloud = false}) {
    status = {...status, 'joined': wifi};
    ready = cloud;
    notifyListeners();
  }

  bool ready = false;
  @override
  bool get setupReady =>
      (wifiReady || status['relay_verified'] == true) && ready;
  @override
  Future<bool> verifySetup() async => setupReady;
  @override
  bool get loggedIn => true;
}

class _FinishingUpload extends _Setup {
  @override
  bool get matchesAccount => true;
  @override
  bool get serverActive => true;

  void report(int done, {String phase = 'sending'}) {
    const session = '20261222120001';
    live = {
      'session': session,
      'recording': false,
      'captured_frames': 100,
      'confirmed_frames': 92,
    };
    status = {
      ...status,
      'active': true,
      'phase': phase,
      'persisted': phase == 'cleaning',
      'session': session,
      'done': done,
      'total': 8200,
    };
    notifyListeners();
  }
}

class _Link implements SenseCraftVoiceConnection {
  @override
  final device = BluetoothDevice.fromId(_remote);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Hardware extends DeviceController {
  _Hardware(this.active);
  final bool active;
  String? disconnected;
  bool resetRequested = false;
  bool unbindRequested = false;
  void dropLink() => state = DeviceUiState.initial();

  @override
  Future<void> maybeSyncDeviceTimeWhenIdle() async {}
  @override
  Future<bool?> pollGstatAndPersist() async => null;

  @override
  Future<void> disconnectDevice(String deviceId) async {
    disconnected = deviceId;
    dropLink();
  }

  @override
  Future<bool> confirmMaintenance(
      String deviceId, Future<String?> Function() prompt) async {
    resetRequested = true;
    return false;
  }

  @override
  Future<void> beginUnbind(String deviceId) async => unbindRequested = true;
  @override
  Future<void> teardownForUnbind(String deviceId) async => dropLink();
  @override
  DeviceUiState build() => !active
      ? DeviceUiState.initial()
      : DeviceUiState.initial().copyWith(connection: _Link());
}

Widget _screen(Widget child,
    {bool paired = false,
    bool live = false,
    _Hardware? hardware,
    WifiTransferController? transfer}) {
  WifiTransferController model() => WifiTransferController(_remote,
      getControl: () => null, management: null, account: ClipAccount.offline)
    ..connected = paired
    ..status = {'live': live, 'wifi': false}
    ..profiles = ['first', 'second'];
  return ProviderScope(overrides: [
    deviceControllerProvider.overrideWith(() => hardware ?? _Hardware(paired)),
    devicesListProvider.overrideWith((ref) async => [
          if (paired)
            Device(
                id: _remote,
                name: 'Clip 01',
                model: 'Clip',
                batteryPercent: 74,
                isOnline: true,
                firmwareVersion: '1.3.0'),
        ]),
    wifiTransferControllerProvider(_remote)
        .overrideWith((ref) => transfer ?? model()),
  ], child: MaterialApp(theme: Memora.light(), home: child));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = Uri.parse('tls://clip.example.test');
  test('installation identity stays local and separate from legacy accounts',
      () {
    expect(ClipAccount.isIsolated(ClipAccount.offline), isTrue);
    expect(AppDatabase.isLegacyShard('respeaker_app_${ClipAccount.offline}.db'),
        isFalse);
    expect(ClipAccount.isIsolated('clip_../'), isFalse);
  });
  test('one signing key across rebuilds, hosts and ports', () async {
    final m = ClipManagement(ClipManagement.controllerAccount, api);
    final ids = await Future.wait(List.generate(24, (_) => m.fingerprint()));
    expect(ids.toSet().length, 1);
    expect(RegExp(r'^[a-f0-9]{64}$').hasMatch(ids.first), isTrue);
    final same = ClipManagement(ClipManagement.controllerAccount, api);
    final other = ClipManagement(ClipManagement.controllerAccount,
        Uri.parse('tls://clip.example.test:8443'));
    expect(await same.fingerprint() == ids.first, isTrue);
    expect(await other.fingerprint(), ids.first);
    final changed = ClipManagement(ClipManagement.controllerAccount,
        Uri.parse('tls://new.example.test:443'));
    expect(await changed.fingerprint(), ids.first);
  });
  test('no identity through external links or legacy auth', () {
    for (final path in [
      '/recordings/10/trim',
      '/recordings/10',
      '/recordings/search',
      '/login/authorize',
      '/login/email',
      '/register',
      '/settings/delete-account',
      '/device/x/linked-phones/remove',
      '/device//linked-phones',
      '/ai-config',
      '/login',
      '/set-password'
    ]) {
      expect(ClipAccount.redirect(path), '/devices');
    }
    for (final path in [
      '/devices',
      '/recordings',
      '/device/x/firmware',
      '/device/x/wifi-transfer',
      '/device/x/linked-phones',
      '/settings'
    ]) {
      expect(ClipAccount.redirect(path), isNull);
    }
  });
  test('offline identity cannot request authorization, Android keeps its flow',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(ClipAccount.enabled, isFalse);
    debugDefaultTargetPlatformOverride = null;
    await expectLater(ClipManagement(ClipAccount.offline, api).target(),
        throwsA(isA<ManagementError>()));
  });
  group('iOS device first', () {
    final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
    testWidgets('an empty home can save the first Clip server without pairing',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_screen(const DevicePage()));
      await tester.pumpAndSettle();
      final edit = find.byKey(const ValueKey('clip-initial-server'));
      expect(edit.hitTestable(), findsOneWidget);
      await tester.tap(edit);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('clip-service-host')),
          'voice.example.test');
      final save = find.byKey(const ValueKey('clip-service-save'));
      await tester.dragUntilVisible(
          save, find.byType(ListView), const Offset(0, -160));
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('voice.example.test'), findsOneWidget);
      expect(find.text('Connect Clip'), findsOneWidget);
      expect(find.textContaining('Syncing all Clips'), findsNothing);
      expect(await ClipServiceSettings.restore(),
          Uri.parse('tls://voice.example.test:443'));
      final scope =
          ProviderScope.containerOf(tester.element(edit), listen: false);
      expect(
          scope
              .read(
                  clipServiceClientProvider(ClipManagement.controllerAccount))!
              .api
              .host,
          'voice.example.test');
      expect(tester.takeException(), isNull);
    }, variant: ios);

    testWidgets('only a saved Clip offers an owner photo, even when offline',
        (tester) async {
      await tester.pumpWidget(_screen(const DevicePage()));
      await tester.pumpAndSettle();
      expect(find.byType(ClipPortrait), findsOneWidget);
      expect(find.bySemanticsLabel('Change owner photo'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      final hardware = _Hardware(true);
      await tester.pumpWidget(
          _screen(const DevicePage(), paired: true, hardware: hardware));
      await tester.pumpAndSettle();
      for (final online in [true, false]) {
        if (!online) {
          hardware.dropLink();
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byType(ClipPortrait));
        await tester.pumpAndSettle();
        expect(find.text('Choose from Photos'), findsOneWidget);
        expect(find.textContaining('this iPhone'), findsOneWidget);
        expect(find.text('Restore default icon'), findsNothing);
        expect(find.text('Unbind Device'), findsNothing);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Change owner photo'), findsOneWidget);
        expect(find.byType(ClipPortrait), findsOneWidget);
      }
    }, variant: ios);

    testWidgets('home shows gap filling before the final receipt',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      final upload = _FinishingUpload()..report(0);
      final page = Builder(
        builder: (context) => Localizations.override(
          context: context,
          locale: const Locale('zh'),
          delegates: GlobalMaterialLocalizations.delegates,
          child: const DevicePage(),
        ),
      );
      await tester.pumpWidget(_screen(page, paired: true, transfer: upload));
      await tester.pumpAndSettle();
      expect(find.text('准备补齐'), findsOneWidget);
      expect(find.textContaining('0%'), findsNothing);
      upload.report(2050);
      await tester.pumpAndSettle();
      expect(find.text('补齐中 25%'), findsOneWidget);
      expect(find.text('正在校验'), findsNothing);
      expect(
          tester
              .widget<LinearProgressIndicator>(
                  find.byType(LinearProgressIndicator))
              .value,
          .25);
      upload.report(8199);
      await tester.pumpAndSettle();
      expect(find.text('补齐中 99%'), findsOneWidget);
      upload.report(8200, phase: 'committing');
      await tester.pumpAndSettle();
      expect(find.text('等待云端确认'), findsOneWidget);
      expect(find.text('已存至云端'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      upload.report(8200, phase: 'cleaning');
      await tester.pumpAndSettle();
      expect(find.text('已存至云端'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: ios);
    final menu = find.byKey(const ValueKey('clip-device-actions'));

    testWidgets(
        'unbinding removes only that Clip’s local photo after confirmation',
        (tester) async {
      final temp = Directory.systemTemp.createTempSync('clip-unbind-');
      addTearDown(() => temp.deleteSync(recursive: true));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('cc.seeed.voice/settings'),
          (call) async => temp.path);
      final repo = _Repository();
      final first = (await repo.getById(_remote))!;
      final other = first.copyWith(id: 'second');
      await tester.runAsync(() async {
        final bytes = await File('assets/product/clip.webp').readAsBytes();
        await ClipOwnerPhotos.save(first.ownerPhotoId, bytes);
        await ClipOwnerPhotos.save(other.ownerPhotoId, bytes);
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          deviceControllerProvider.overrideWith(() => _Hardware(false)),
          deviceRepositoryProvider.overrideWith((ref) async => repo),
          devicesListProvider.overrideWith((ref) async => [first, other]),
          clipRegistrationProvider.overrideWith((ref) => null),
          wifiTransferControllerProvider(_remote)
              .overrideWith((ref) => _Setup()),
        ],
        child: MaterialApp(theme: Memora.light(), home: const DevicePage()),
      ));
      await tester.pumpAndSettle();
      for (final action in ['Cancel', 'Unbind']) {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Unbind Device'));
        await tester.pumpAndSettle();
        expect(temp.listSync(), hasLength(2));
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }
      for (var i = 0; i < 50 && temp.listSync().length == 2; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(repo.removed, _remote);
      await tester.runAsync(() async {
        expect(await ClipOwnerPhotos.read(first.ownerPhotoId), isNull);
        expect(await ClipOwnerPhotos.read(other.ownerPhotoId), isNotEmpty);
      });
    }, variant: ios);

    for (final (connected, viaUploads) in [
      (true, false),
      (false, false),
      (true, true),
    ]) {
      testWidgets(
          'linked phones opens (connected=$connected, via uploads=$viaUploads)',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        final model = _Setup()
          ..connected = connected
          ..serverGrant = {
            'device': '1122334455667788',
            'phone_count': 2,
            'phone_limit': 5,
            'linked_phones': [
              {'linked_at': 1768083600, 'current': false},
              {'linked_at': 1768083700, 'current': true},
            ],
          };
        await tester.pumpWidget(ProviderScope(
          overrides: [
            deviceControllerProvider.overrideWith(() => _Hardware(connected)),
            devicesListProvider.overrideWith(
                (ref) async => [(await _Repository().getById(_remote))!]),
            wifiTransferControllerProvider(_remote)
                .overrideWith((ref) => model),
            clipRegistrationProvider.overrideWith((ref) => null),
            clipRelayProvider.overrideWith((ref) => null),
          ],
          child: Consumer(
              builder: (context, ref, _) => MaterialApp.router(
                    theme: Memora.light(),
                    localizationsDelegates: const [AppLocalizations.delegate],
                    routerConfig: ref.watch(appRouterProvider),
                  )),
        ));
        await tester.pumpAndSettle();
        if (viaUploads) {
          await tester.ensureVisible(find.text('Cloud uploads'));
          await tester.tap(find.text('Cloud uploads'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Server and security'));
          await tester.tap(find.text('Server and security'));
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(find.text('Linked phones'));
        await tester.tap(find.text('Linked phones'));
        await tester.pumpAndSettle();
        expect(
            tester
                .widget<ClipLinkedPhonesPage>(find.byType(ClipLinkedPhonesPage))
                .deviceId,
            _remote);
        expect(find.text('2 / 5'), findsOneWidget);
        expect(find.text('Phone 1'), findsOneWidget);
        expect(find.text('Phone 2'), findsOneWidget);
        expect(find.text('This phone'), findsOneWidget);
        expect(find.textContaining('Unlink'), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ClipLinkedPhonesPage), findsNothing);
        expect(find.text('Linked phones'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }, variant: ios);
    }

    testWidgets(
        'adding a Clip blocks home until network and server are verified',
        (tester) async {
      final hardware = _Hardware(true);
      final repository = _NewDeviceRepository();
      final model = _Setup();
      await tester.pumpWidget(ProviderScope(overrides: [
        deviceControllerProvider.overrideWith(() => hardware),
        deviceRepositoryProvider.overrideWith((ref) async => repository),
        wifiTransferControllerProvider(_remote).overrideWith((ref) => model),
      ], child: MaterialApp(theme: Memora.light(), home: const DevicePage())));
      await tester.pumpAndSettle();
      expect(find.text('Set up Wi-Fi'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Recordings'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Recordings'), findsNothing);
      await tester.tap(find.text('Studio'));
      await tester.pumpAndSettle();
      expect(find.text('Change password'), findsOneWidget);
      await tester.tap(find.text('Change password'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('clip-wifi-password')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      model.update(wifi: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setup-next')));
      await tester.pumpAndSettle();
      expect(find.text('Set up cloud uploads'), findsWidgets);
      expect(repository.saves, 0);
      expect(find.text('Recordings'), findsNothing);
      model.update(wifi: true, cloud: true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setup-finish')));
      await tester.pumpAndSettle();
      expect(repository.saves, 1);
      expect(find.text('Recordings'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-next')), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: ios);

    testWidgets('Bluetooth-only setup skips Wi-Fi but still verifies uploads',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);
      final hardware = _Hardware(true);
      final relay = _SetupRelay();
      final repository = _NewDeviceRepository();
      final model = _Setup()
        ..profiles = []
        ..status = {
          'device': '1122334455667788',
          'profile': -1,
          'relaying': false,
          'relay_ready': false,
          'relay_verified': false,
        };
      await tester.pumpWidget(ProviderScope(overrides: [
        deviceControllerProvider.overrideWith(() => hardware),
        deviceRepositoryProvider.overrideWith((ref) async => repository),
        clipRelayProvider.overrideWith((ref) => relay),
        wifiTransferControllerProvider(_remote).overrideWith((ref) => model),
      ], child: MaterialApp(theme: Memora.light(), home: const DevicePage())));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setup-phone')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.text('Set up Clip'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-finish')), findsNothing);
      expect(repository.saves, 0);
      model.status = {
        ...model.status,
        'relay_verified': true,
        'relay_ready': true
      };
      model.update(cloud: true);
      relay.change(false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('setup-finish')), findsNothing);
      expect(repository.saves, 0);
      relay.change(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('setup-finish')));
      await tester.pumpAndSettle();
      expect(repository.saves, 1);
      expect(find.text('Recordings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: ios);

    testWidgets('Bluetooth-only setup points older firmware to cloud update',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      final model = _Setup()
        ..profiles = []
        ..status = {'device': '1122334455667788', 'relaying': false};
      await tester.pumpWidget(ProviderScope(overrides: [
        deviceControllerProvider.overrideWith(() => _Hardware(true)),
        deviceRepositoryProvider
            .overrideWith((ref) async => _NewDeviceRepository()),
        clipRelayProvider.overrideWith((ref) => _SetupRelay()),
        wifiTransferControllerProvider(_remote).overrideWith((ref) => model),
      ], child: MaterialApp(theme: Memora.light(), home: const DevicePage())));
      await tester.pumpAndSettle();
      expect(find.textContaining('1.4.10'), findsOneWidget);
      expect(find.byKey(const ValueKey('setup-phone')), findsNothing);
      expect(find.byKey(const ValueKey('setup-update')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: ios);

    testWidgets('device settings has one title, refresh and no Done action',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
          overrides: [
            deviceControllerProvider.overrideWith(() => _Hardware(false)),
            deviceRepositoryProvider.overrideWith((ref) async => _Repository()),
          ],
          child: MaterialApp(
            theme: Memora.light(),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: const DeviceDetailsPage(deviceId: _remote),
          )));
      await tester.pumpAndSettle();
      expect(find.text('Device settings'), findsOneWidget);
      expect(find.text('Done'), findsNothing);
      expect(find.text('1.4.5'), findsOneWidget);
      expect(find.text('Clip 01'), findsOneWidget);
      expect(find.textContaining('(AT)'), findsNothing);
      expect(AppLocalizations(const Locale('zh')).deviceDetailsInfo, '设备设置');
      expect(tester.takeException(), isNull);
    }, variant: ios);
    testWidgets(
        'disconnect affects only the displayed Clip and keeps its shortcut',
        (tester) async {
      final hardware = _Hardware(true);
      await tester.pumpWidget(
          _screen(const DevicePage(), paired: true, hardware: hardware));
      await tester.pumpAndSettle();
      expect(find.text('Reset Device'), findsNothing);
      expect(find.byIcon(CupertinoIcons.ellipsis_circle), findsNothing);
      expect(find.descendant(of: menu, matching: find.text('Clip 01')),
          findsOneWidget);
      expect(tester.getSize(menu).height, greaterThanOrEqualTo(44));
      expect(tester.getCenter(find.text('Clip 01')).dx,
          closeTo(tester.getSize(find.byType(Scaffold).first).width / 2, 1));
      await tester.tap(find.text('Clip 01'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsOneWidget);
      expect(find.text('Unbind Device'), findsOneWidget);
      expect(find.text('Reset Device'), findsOneWidget);
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(hardware.disconnected, _remote);
      expect(hardware.resetRequested || hardware.unbindRequested, isFalse);
      expect(find.text('Reconnect'), findsOneWidget);
      await tester.tap(find.text('Clip 01'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsNothing);
      expect(find.text('Unbind Device'), findsOneWidget);
    }, variant: ios);

    testWidgets(
        'reset and unbind have separate confirmations, link loss disables reset',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      final hardware = _Hardware(true);
      await tester.pumpWidget(
          _screen(const DevicePage(), paired: true, hardware: hardware));
      await tester.pumpAndSettle();
      for (final label in ['Unbind Device', 'Reset Device']) {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(
            find.textContaining(
                label == 'Reset Device' ? 'all recordings' : 'this iPhone'),
            findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
      await tester.tap(menu);
      await tester.pumpAndSettle();
      hardware.dropLink();
      await tester.pumpAndSettle();
      expect(find.text('Disconnect'), findsNothing);
      await tester.tap(find.text('Reset Device'));
      await tester.pumpAndSettle();
      expect(find.text('Erase and Reset'), findsNothing);
      expect(hardware.resetRequested || hardware.unbindRequested, isFalse);
      expect(hardware.disconnected, isNull);
    }, variant: ios);
    testWidgets('no social providers or password fields in the app',
        (tester) async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(showThirdPartyLoginProvider), isFalse);
      await tester.pumpWidget(_screen(const LoginLandingPage()));
      await tester.pumpAndSettle();
      expect(c.read(accountDbKeyProvider), ClipAccount.offline);
      expect(find.byType(DevicePage), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      for (final provider in [
        'Google',
        'Apple',
        'GitHub',
        'SenseCraft',
        'Test upload'
      ]) {
        expect(find.textContaining(provider), findsNothing);
      }
      expect(find.textContaining('Sign in'), findsNothing);
      expect(find.textContaining('register'), findsNothing);
      await tester.pumpWidget(_screen(const ClipAccountPage()));
      await tester.pumpAndSettle();
      expect(find.text('Server & security'), findsOneWidget);
      expect(find.text('ChatGPT'), findsOneWidget);
      expect(find.textContaining('Sign in'), findsNothing);
      expect(tester.takeException(), isNull);
    }, variant: ios);
    for (final width in [320, 390, 430]) {
      testWidgets('device-first at $width pt', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize =
            Size(width.toDouble(), width == 320 ? 568 : 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(_screen(const DevicePage()));
        await tester.pumpAndSettle();
        expect(find.text('Memora Clip'), findsOneWidget);
        expect(find.byType(ClipPortrait), findsOneWidget);
        expect(find.byKey(const ValueKey('clip-connect')).hitTestable(),
            findsOneWidget);
        expect(find.textContaining('AT+'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester
            .pumpWidget(_screen(const DevicePage(), paired: true, live: true));
        await tester.pumpAndSettle();
        expect(find.text('Clip 01'), findsOneWidget);
        expect(find.text('74%'), findsOneWidget);
        expect(find.text('2 saved'), findsOneWidget);
        expect(find.text('Device settings'), findsOneWidget);
        expect(find.text('Cloud uploads'), findsOneWidget);
        expect(find.text('Linked phones'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, variant: ios);
    }
    testWidgets(
        'upload access has no login, registration or simulator diagnostics',
        (tester) async {
      await tester.pumpWidget(_screen(const WifiTransferPage(deviceId: _remote),
          paired: true, live: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('Test upload'), findsNothing);
      expect(find.textContaining('OAuth'), findsNothing);
      expect(find.text('Server settings'), findsOneWidget);
      expect(find.textContaining('Sign in'), findsNothing);
      expect(find.textContaining('register'), findsNothing);
      if (ClipManagement.available) {
        expect(find.text('Try again'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }, variant: ios);
  });
}
