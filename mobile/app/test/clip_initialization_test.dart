import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart'
    show AdvertisementData, DeviceIdentifier;
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart'
    as ble;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcumgr_flutter/proto/flutter_mcu.pb.dart';
import 'package:respeaker_app/src/app/theme/memora.dart';
import 'package:respeaker_app/src/core/l10n/app_localizations.dart';
import 'package:respeaker_app/src/features/device/data/clip_firmware.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/device_repository.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_setup.dart';
import 'package:respeaker_app/src/features/device/presentation/device_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/device_page.dart';
import 'package:respeaker_app/src/features/device/presentation/firmware_update_page.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import 'support/native_upgrade.dart';

const _id = 'AA:BB:CC:DD:EE:12';
const _saved = 'AA:BB:CC:DD:EE:13';

class _RadioDevice implements BluetoothDevice {
  _RadioDevice(String id) : remoteId = DeviceIdentifier(id);
  @override
  final DeviceIdentifier remoteId;
  @override
  String get platformName => '';
  final states = StreamController<BluetoothConnectionState>.broadcast();
  @override
  Stream<BluetoothConnectionState> get connectionState => states.stream;
  @override
  bool get isConnected => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ScanResult _scan(String id, String name) => ScanResult(
    device: _RadioDevice(id),
    rssi: -45,
    timeStamp: DateTime.now(),
    advertisementData: AdvertisementData(
        advName: name,
        txPowerLevel: null,
        appearance: null,
        connectable: true,
        manufacturerData: const {},
        serviceData: const {},
        serviceUuids: const []));

class _Commands implements AtTransport {
  _Commands(this.version);
  final String version;
  final sent = <String>[];
  int battery = 85;
  bool recording = false;
  Map<String, dynamic> capability = {'ok': false, 'msg': 'Unknown command'};
  Map<String, dynamic> approval = {'ok': false, 'msg': 'Unknown command'};
  static const modern = {
    'ok': true,
    'data': {
      'device': '1122334455667788',
      'active': false,
      'wifi': false,
    }
  };
  @override
  Future<Map<String, dynamic>> send(String command,
      {Duration timeout = const Duration(seconds: 5),
      bool withoutResponse = false,
      Duration interChunkDelay = const Duration(milliseconds: 16)}) async {
    sent.add(command);
    return switch (command) {
      'AT+VERSION' => {'ok': true, 'firmware': version},
      'AT+GSTAT' => {
          'ok': true,
          'data': {
            'recording': recording,
            'state': recording ? 'recording' : 'idle',
            'battery': battery
          }
        },
      'AT+UP?' => capability,
      'AT+FWUP' => approval,
      'AT+FWUP=123456' || 'AT+FWUP=X' => {'ok': true},
      _ => throw StateError('Unexpected command $command')
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Link implements SenseCraftVoiceConnection {
  _Link(this.device, this.commands);
  @override
  final BluetoothDevice device;
  final _Commands commands;
  @override
  AtTransport createAtTransport() => commands;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Radio extends SenseCraftVoiceClient {
  _Radio(this.commands);
  final _Commands commands;
  int connections = 0;
  int releases = 0;
  final rebooted = <_Link>[];
  int reconnections = 0;
  @override
  Future<SenseCraftVoiceConnection?> connectByDeviceId(String deviceId) async {
    expect(deviceId, _id);
    reconnections++;
    return rebooted.isEmpty ? null : rebooted.removeAt(0);
  }

  @override
  Future<SenseCraftVoiceConnection> connect(ScanResult result) async {
    connections++;
    expect(result.device.remoteId.toString(), _id);
    return _Link(result.device, commands);
  }

  @override
  Future<void> stopScan() async {}
  @override
  Future<void> disconnect(SenseCraftVoiceConnection conn) async {
    releases++;
    unawaited((conn.device as _RadioDevice).states.close());
  }
}

class _Home extends DeviceController {
  final added = <Device>[];

  @override
  DeviceUiState build() => DeviceUiState.initial();

  @override
  Future<bool> connectById(String deviceId, {String? displayName}) async {
    added.add(Device(
        id: deviceId,
        name: displayName!,
        model: 'Clip',
        batteryPercent: null,
        isOnline: false,
        setupPending: true));
    ref.invalidate(devicesListProvider);
    return true;
  }

  @override
  Future<void> rescan() async {
    state = state.copyWith(results: [
      _scan(_id, 'Clip Mini'),
      _scan(_saved, 'Clip Home'),
      _scan('other', 'Speaker')
    ], adapterState: BluetoothAdapterState.on);
  }
}

final class _Adapter extends ble.FlutterBluePlusPlatform {
  final changes = StreamController<ble.BmBluetoothAdapterState>.broadcast();
  @override
  Stream<ble.BmBluetoothAdapterState> get onAdapterStateChanged =>
      changes.stream;

  @override
  Future<ble.BmBluetoothAdapterState> getAdapterState(
          ble.BmBluetoothAdapterStateRequest request) async =>
      ble.BmBluetoothAdapterState(adapterState: ble.BmAdapterStateEnum.on);
}

class _ReleaseServer extends ClipManagement {
  _ReleaseServer() : super('test', Uri.parse('tls://example.test'));
  final calls = <String>[];
  bool denied = false;
  String version = '1.4.12';
  Uint8List? image;
  @override
  Future<dynamic> command(String name, [ManagementJson args = const {}]) async {
    calls.add(name);
    if (denied) throw const ManagementError('controller_denied');
    if (name != 'firmware_info') throw const ManagementError('denied');
    return {
      'board': 'clip/nrf5340/cpuapp',
      'version': version,
      'sha256': image == null ? 'f' * 64 : sha256.convert(image!).toString(),
      'bytes': image?.length ?? 844220,
      'channel': 'test',
      'hardware_verified': false,
    };
  }
}

class _Catalog extends ClipFirmwareCatalog {
  _Catalog(this.release) : super(release);
  final _ReleaseServer release;
  @override
  Future<Uint8List> fetch(ClipFirmware release,
      {required bool Function() cancelled,
      required void Function(int, int) progress}) async {
    expect(cancelled(), isFalse);
    final image = this.release.image!;
    progress(image.length, image.length);
    return image;
  }
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  for (final version in ['1.0.0', '1.2.3']) {
    testWidgets('factory Clip opens separately from Add for $version',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.reset);
      final radio = _Radio(_Commands(version));
      final release = _ReleaseServer();
      final home = _Home();
      final saved = version != '1.0.0';
      final scope = ProviderContainer(overrides: [
        deviceControllerProvider.overrideWith(() => home),
        bleClientProvider.overrideWith((ref) => radio),
        deviceRepositoryProvider.overrideWith(
            (ref) async => throw StateError('Must not touch device storage')),
        devicesListProvider.overrideWith((ref) async => [
              if (saved)
                Device(
                    id: _saved,
                    name: 'Old Clip',
                    model: 'Clip',
                    batteryPercent: 90,
                    isOnline: false)
            ]),
        clipFirmwareProvider
            .overrideWith((ref) => ClipFirmwareCatalog(release)),
      ]);
      addTearDown(scope.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
              theme: Memora.light(),
              localizationsDelegates: const [AppLocalizations.delegate],
              home: const DevicePage())));
      await tester.pumpAndSettle();
      final start = find.byKey(const ValueKey('clip-initialize'));
      final plus = find.byKey(const ValueKey('clip-add'));
      expect(start.hitTestable(), findsOneWidget);
      expect(plus.hitTestable(), findsOneWidget);
      expect(tester.getCenter(start).dx, lessThan(tester.getCenter(plus).dx));
      await tester.tap(start);
      await tester.pumpAndSettle();
      expect(find.text('Initialize Clip'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Clip Mini'), 140,
          maxScrolls: 6, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(find.text('Clip Mini'), findsOneWidget);
      expect(find.text('Speaker'), findsNothing);
      if (saved) expect(find.text('Clip Home'), findsNothing);
      expect(radio.connections, 0);
      await tester.ensureVisible(find.text('Clip Mini'));
      await tester.tap(find.text('Clip Mini'));
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<FirmwareUpdatePage>(find.byType(FirmwareUpdatePage))
              .deviceId,
          _id);
      expect(find.textContaining(version), findsWidgets);
      expect(find.textContaining('1.4.12'), findsWidgets);
      expect(find.text('Set up Wi-Fi'), findsNothing);
      expect(scope.read(deviceControllerProvider).connection, isNull);
      expect(
          scope.read(deviceControllerProvider).lastConnectedDeviceId, isNull);
      expect(release.calls, ['firmware_info']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(radio.releases, 1);
      expect(
          find.byKey(const ValueKey('clip-add')).hitTestable(), findsOneWidget);
      expect(radio.commands.sent, isNot(contains('AT+FWUP')));
      expect(tester.takeException(), isNull);
    }, variant: ios);
  }

  testWidgets('only explicit Add opens normal setup for the selected Clip',
      (tester) async {
    final adapter = _Adapter();
    ble.FlutterBluePlusPlatform.instance = adapter;
    addTearDown(adapter.changes.close);
    final home = _Home();
    final radio = _Radio(_Commands('1.4.12')..capability = _Commands.modern);
    final server = _ReleaseServer();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          deviceControllerProvider.overrideWith(() => home),
          bleClientProvider.overrideWithValue(radio),
          devicesListProvider.overrideWith((ref) async => [...home.added]),
          deviceRepositoryProvider.overrideWith((ref) async =>
              throw StateError('No storage during initialization')),
          clipFirmwareProvider.overrideWithValue(ClipFirmwareCatalog(server)),
        ],
        child: MaterialApp(
            theme: Memora.light(),
            localizationsDelegates: const [AppLocalizations.delegate],
            home: const DevicePage())));
    await tester.pumpAndSettle();
    for (final add in [false, true]) {
      await tester.tap(find.byKey(const ValueKey('clip-initialize')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clip Mini'));
      await tester.pumpAndSettle();
      expect(find.text('Add Clip'), findsOneWidget);
      expect(find.byType(ClipSetup), findsNothing);
      expect(home.added, isEmpty);
      expect(radio.releases, radio.connections);
      if (add) {
        await tester.tap(find.text('Add Clip'));
        // FlutterBluePlus completes its adapter stream subscription on the
        // real event loop, outside the widget tester's simulated clock.
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      if (!add) expect(home.added, isEmpty);
    }
    expect(home.added.single.id, _id);
    expect(home.added.single.name, 'Clip Mini');
    expect(tester.widget<ClipSetup>(find.byType(ClipSetup)).device.id, _id);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(server.calls, ['firmware_info', 'firmware_info']);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  test('approval depends on capabilities even if reported firmware is 1.0.0',
      () async {
    final at = _Commands('1.0.0')
      ..capability = _Commands.modern
      ..approval = {'ok': true};
    final radio = _Radio(at);
    final session =
        await ClipInitialization.open(radio, _scan(_id, 'Clip'), 'Clip');
    addTearDown(session.dispose);
    int prompts = 0;
    Future<String?> prompt() async {
      prompts++;
      return '123456';
    }

    expect(await session.beginFirmwareUpgrade(_id, '1.4.12', prompt: prompt),
        '1.0.0');
    expect(prompts, 1);
    expect(
        at.sent,
        containsAllInOrder(
            ['AT+VERSION', 'AT+UP?', 'AT+GSTAT', 'AT+FWUP', 'AT+FWUP=123456']));
    await session.endFirmwareUpgrade(_id);
    expect(at.sent.last, 'AT+FWUP=X');
    expect(session.upgrading, isFalse);
  });

  test('an explicit refusal of the update command stops factory initialization',
      () async {
    final at = _Commands('1.0.0')
      ..approval = {'ok': false, 'msg': 'control_denied'};
    final session =
        await ClipInitialization.open(_Radio(at), _scan(_id, 'Clip'), 'Clip');
    addTearDown(session.dispose);
    await expectLater(
        session.beginFirmwareUpgrade(_id, '1.4.12',
            prompt: () => fail('No prompt after a refusal')),
        throwsA(isA<ClipControlException>()
            .having((e) => e.code, 'code', 'control_denied')));
    expect(session.upgrading, isFalse);
    at.approval = {'ok': true};
    var prompts = 0;
    await session.beginFirmwareUpgrade(_id, '1.4.12', prompt: () async {
      prompts++;
      return '123456';
    });
    expect(prompts, 1);
    await session.endFirmwareUpgrade(_id);
    expect(at.sent.last, 'AT+FWUP=X');
  });

  test(
      'new Clip preflight refuses unsafe state, ambiguous replies and old images',
      () async {
    final at = _Commands('1.2.3');
    final radio = _Radio(at);
    final session =
        await ClipInitialization.open(radio, _scan(_id, 'Clip'), 'Clip');
    addTearDown(session.dispose);
    Future<void> blocked(String reason, {String target = '1.4.12'}) async {
      await expectLater(
          session.beginFirmwareUpgrade(_id, target,
              prompt: () => fail('unexpected code prompt')),
          throwsA(isA<ClipControlException>()
              .having((e) => e.code, 'code', reason)));
      expect(session.upgrading, isFalse);
    }

    await blocked('already_installed', target: '1.2.3');
    await blocked('downgrade', target: '1.0.0');
    at.battery = 49;
    await blocked('low_battery');
    at.battery = 85;
    at.recording = true;
    await blocked('not_idle');
    at.recording = false;
    at.capability = {'ok': false, 'msg': 'control_denied'};
    await blocked('control_failed');
    at.capability = {'ok': true, 'data': {}};
    await blocked('control_failed');
    at.capability = {
      'ok': true,
      'data': {'active': true, 'wifi': false}
    };
    await blocked('wifi_busy');
    expect(at.sent, isNot(contains('AT+FWUP')));
  });

  testWidgets('a dropped temporary connection cannot begin an installation',
      (tester) async {
    final at = _Commands('1.0.0');
    final radio = _Radio(at);
    final result = _scan(_id, 'Clip');
    final session = await ClipInitialization.open(radio, result, 'Clip');
    addTearDown(session.dispose);
    (result.device as _RadioDevice)
        .states
        .add(BluetoothConnectionState.disconnected);
    await tester.pump();
    await expectLater(
        session.beginFirmwareUpgrade(_id, '1.4.12',
            prompt: () => fail('No code expected')),
        throwsA(isA<ClipControlException>()
            .having((e) => e.code, 'code', 'disconnected')));
    expect(session.value, isNull);
    expect(at.sent, isNot(contains('AT+FWUP')));
  });

  testWidgets('an older firmware server cannot send the user into upload setup',
      (tester) async {
    final radio = _Radio(_Commands('1.0.0'));
    final session =
        await ClipInitialization.open(radio, _scan(_id, 'Clip'), 'Clip');
    addTearDown(session.dispose);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          clipFirmwareProvider.overrideWithValue(
              ClipFirmwareCatalog(_ReleaseServer()..denied = true))
        ],
        child: MaterialApp(
            localizationsDelegates: const [AppLocalizations.delegate],
            home: FirmwareUpdatePage.initialize(session))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Check the server address'), findsOneWidget);
    expect(find.textContaining('Cloud uploads first'), findsNothing);
    expect(find.text('Add Clip'), findsNothing);
  }, variant: ios);

  for (final capable in [true, false]) {
    testWidgets(
        'an up-to-date Clip needs a usable identity before Add ($capable)',
        (tester) async {
      final at = _Commands('1.4.12');
      if (capable) at.capability = _Commands.modern;
      final radio = _Radio(at);
      final session =
          await ClipInitialization.open(radio, _scan(_id, 'Clip'), 'Clip');
      addTearDown(session.dispose);
      final server = _ReleaseServer();
      await tester.pumpWidget(ProviderScope(
          overrides: [
            clipFirmwareProvider.overrideWithValue(ClipFirmwareCatalog(server)),
            deviceRepositoryProvider
                .overrideWith((ref) async => throw StateError('No storage')),
          ],
          child: MaterialApp(
              localizationsDelegates: const [AppLocalizations.delegate],
              home: FirmwareUpdatePage.initialize(session))));
      await tester.pumpAndSettle();
      expect(find.text('Add Clip'), capable ? findsOneWidget : findsNothing);
      expect(find.textContaining(capable ? 'ready to add' : 'newer firmware'),
          findsOneWidget);
      expect(server.calls, ['firmware_info']);
      expect(at.sent, contains('AT+UP?'));
      expect(at.sent, isNot(contains('AT+FWUP')));
      expect(radio.releases, capable ? 1 : 0);
    }, variant: ios);
  }

  final binary = Platform.environment['CLIP_TEST_BIN'];
  final version = Platform.environment['CLIP_TEST_VERSION'];
  if (binary != null && version != null) {
    testWidgets(
        'factory Clip verifies a signed cloud image before offering Add',
        (tester) async {
      final image = File(binary).readAsBytesSync();
      final server = _ReleaseServer()
        ..image = image
        ..version = version;
      final at = _Commands('1.0.0');
      final radio = _Radio(at);
      final modern = _Commands(version)..capability = _Commands.modern;
      radio.rebooted.addAll([
        _Link(_RadioDevice(_id), _Commands('1.0.0')),
        _Link(_RadioDevice(_saved), modern),
        _Link(_RadioDevice(_id), _Commands(version)),
        _Link(_RadioDevice(_id), modern),
      ]);
      final tmp = Directory.systemTemp.createTempSync('clip-first-ota-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bus.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getTemporaryDirectory');
        return tmp.path;
      });
      addTearDown(() {
        bus.setMockMethodCallHandler(channel, null);
        tmp.deleteSync(recursive: true);
      });
      final native = NativeUpgrade(_id);
      final en = AppLocalizations(const Locale('en'));
      final session = await ClipInitialization.open(
          radio, _scan(_id, 'New Clip'), 'New Clip');
      addTearDown(session.dispose);
      Device? added;
      await tester.pumpWidget(ProviderScope(
          overrides: [
            deviceRepositoryProvider.overrideWith(
                (ref) async => throw StateError('No device storage')),
            clipFirmwareProvider.overrideWithValue(_Catalog(server)),
          ],
          child: MaterialApp(
              localizationsDelegates: const [AppLocalizations.delegate],
              home: Builder(
                  builder: (context) => Scaffold(
                      body: TextButton(
                          onPressed: () async {
                            added = await Navigator.of(context).push<Device>(
                                MaterialPageRoute(
                                    builder: (_) =>
                                        FirmwareUpdatePage.initialize(
                                            session)));
                          },
                          child: const Text('Open')))))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      Future<void> waitUntil(bool Function() ready) async {
        for (var i = 0; i < 150 && !ready(); i++) {
          await tester.pump(const Duration(milliseconds: 25));
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)));
        }
        expect(ready(), isTrue);
      }

      expect(find.text(en.localFirmwareTitle), findsNothing);
      await tester.tap(find.text(en.downloadFirmwareButton));
      await waitUntil(
          () => find.text(en.firmwareDownloadedReady).evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.startFirmwareUpdate));
      await tester.pumpAndSettle();
      expect(find.text('Install signed firmware $version'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(native.calls, isEmpty);
      expect(session.upgrading, isFalse);
      expect(added, isNull);
      await tester.tap(find.text(en.startFirmwareUpdate));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install'));
      await waitUntil(() => native.update != null);
      expect(at.sent, containsAllInOrder(['AT+VERSION', 'AT+UP?', 'AT+GSTAT']));
      expect(at.sent.last, 'AT+FWUP');
      expect(at.sent.any((s) => s.startsWith('AT+FWUP=')), isFalse);
      expect(native.update!.deviceUuid, _id);
      expect(native.update!.configuration.eraseAppSettings, isFalse);
      expect(native.update!.images.single.image, 0);
      expect(sha256.convert(native.update!.images.single.data),
          sha256.convert(image));
      native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.SUCCESS);
      await waitUntil(() => find
          .textContaining('Reconnecting to verify firmware')
          .evaluate()
          .isNotEmpty);
      // Neither an old image, another device nor a missing device identity can finish setup.
      for (var i = 0; i < 4; i++) {
        expect(find.text('Add Clip'), findsNothing);
        expect(added, isNull);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
      }
      // The update screen keeps progress visible for at least 2.5 seconds.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(radio.reconnections, 4);
      expect(radio.releases, 5);
      expect(find.text('Clip initialized'), findsOneWidget);
      expect(added, isNull);
      await tester.tap(find.text('Add Clip'));
      await tester.pumpAndSettle();
      expect(added?.id, _id);
      expect(server.calls, ['firmware_info']);
      expect(tester.takeException(), isNull);
    }, variant: ios);
  }
}
