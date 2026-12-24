import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcumgr_flutter/proto/flutter_mcu.pb.dart';
import 'package:respeaker_app/src/core/l10n/app_localizations.dart';
import 'package:respeaker_app/src/core/server/sensecraft_paas/firmware_api.dart';
import 'package:respeaker_app/src/core/server/sensecraft_paas/sensecraft_paas_providers.dart';
import 'package:respeaker_app/src/core/widgets/app_pill_button.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_firmware.dart';
import 'package:respeaker_app/src/features/device/data/clip_service.dart';
import 'package:respeaker_app/src/features/device/data/device_repository.dart';
import 'package:respeaker_app/src/features/device/presentation/device_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/firmware_update_page.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import 'support/native_upgrade.dart';

const _id = 'AA:BB:CC:DD:EE:01';

class _Link implements SenseCraftVoiceConnection {
  @override
  final device = BluetoothDevice.fromId(_id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Devices implements DeviceRepository {
  @override
  Future<Device?> getById(String id) async => Device(
      id: id,
      name: 'Test Clip',
      model: 'Clip',
      batteryPercent: 80,
      isOnline: true,
      firmwareVersion: '1.1.0');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Dedicated implements ClipFirmwareCatalog {
  _Dedicated({this.image, this.version = '1.4.1'});
  final Uint8List? image;
  final String version;
  int calls = 0;
  int downloads = 0;
  @override
  Future<Uint8List> fetch(ClipFirmware release,
      {required bool Function() cancelled,
      required void Function(int, int) progress}) async {
    downloads++;
    if (image == null) throw const ManagementError('firmware_changed');
    expect(cancelled(), isFalse);
    progress(image!.length, image!.length);
    return image!;
  }

  @override
  Future<ClipFirmware?> check(String current) async {
    calls++;
    expect(current, '1.1.0');
    return ClipFirmware.fromJson({
      'version': version,
      'board': 'clip/nrf5340/cpuapp',
      'sha256': image == null ? 'b' * 64 : sha256.convert(image!).toString(),
      'bytes': image?.length ?? 826828,
      'channel': 'test',
      'hardware_verified': false
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Catalog implements FirmwareApi {
  int calls = 0;
  @override
  Future<FirmwareUpdateInfo?> checkUpdate({
    required String currentVersion,
    String sku = '',
    bool isPrepub = false,
  }) async {
    calls++;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends DeviceController {
  int attempts = 0;
  bool allow = false;
  bool released = false;
  int checks = 0;
  String selected = '';
  final verification = Completer<String>();

  String recState = 'idle';
  int statusReads = 0;
  bool statusUnavailable = false;
  bool charging = false;
  int? battery;

  @override
  DeviceUiState build() =>
      DeviceUiState.initial().copyWith(connection: _Link());

  void dropLink() => state = DeviceUiState.initial();
  void restoreLink() => state = build();

  @override
  Future<RecStatus?> getRecordingStatus(
      {Duration timeout = const Duration(seconds: 3)}) async {
    statusReads++;
    if (statusUnavailable) return null;
    return RecStatus(
        state: recState,
        durationSeconds: 0,
        file: null,
        isCharging: charging,
        batteryPercent: battery);
  }

  @override
  Future<String> beginFirmwareUpgrade(String deviceId, String target,
      {required Future<String?> Function() prompt}) async {
    attempts++;
    if (!allow) throw const ClipControlException('control_denied');
    expect(deviceId, _id);
    selected = target;
    return '1.1.0';
  }

  @override
  Future<String> confirmFirmwareUpgrade(String deviceId, String target) {
    expect(deviceId, _id);
    expect(target, selected);
    checks++;
    return verification.future;
  }

  @override
  Future<void> endFirmwareUpgrade(String deviceId) async {
    expect(deviceId, _id);
    released = true;
  }
}

class _File extends FilePicker {
  String path;
  _File(this.path);

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      FilePickerResult([
        PlatformFile(name: 'test.zip', size: 0, path: path),
      ]);
}

Future<_Controller> _open(WidgetTester tester,
    {bool ios = false,
    bool hasService = true,
    _Dedicated? service,
    _Controller? initial}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(340, 650);
  addTearDown(tester.view.reset);
  final controller = initial ?? _Controller();
  final catalog = _Catalog();
  final dedicated = service ?? _Dedicated();
  await tester.pumpWidget(ProviderScope(
    overrides: [
      if (ios)
        initialClipServiceProvider.overrideWithValue(
            hasService ? Uri.parse('tls://clip.test:443') : null),
      firmwareApiProvider.overrideWithValue(catalog),
      clipFirmwareProvider.overrideWithValue(dedicated),
      deviceRepositoryProvider.overrideWith((ref) async => _Devices()),
      deviceControllerProvider.overrideWith(() => controller),
    ],
    child: const MaterialApp(
      locale: Locale('en'),
      localizationsDelegates: [AppLocalizations.delegate],
      home: FirmwareUpdatePage(deviceId: _id),
    ),
  ));
  await tester.pumpAndSettle();
  expect(catalog.calls, ios || ClipManagement.available ? 0 : 1);
  expect(
      dedicated.calls, (ios ? hasService : ClipManagement.available) ? 1 : 0);
  return controller;
}

// FilePicker and the real signed image parser use the host file system.
Future<void> _until(WidgetTester tester, Finder result) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (result.evaluate().isNotEmpty) break;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  expect(result, findsOneWidget);
  await tester.pumpAndSettle();
}

void main() {
  final en = AppLocalizations(const Locale('en'));
  final button = find.byType(AppBlackPillButton);
  bool canStart(WidgetTester tester) =>
      tester.widget<AppBlackPillButton>(button).onPressed != null;

  testWidgets('iOS offers only the TLS firmware download', (tester) async {
    await _open(tester, ios: true);
    expect(find.text(en.cloudFirmwareTitle), findsOneWidget);
    expect(find.text(en.downloadFirmwareButton), findsOneWidget);
    expect(find.text(en.localFirmwareTitle), findsNothing);
    expect(find.text(en.selectFirmwareFile), findsNothing);
    expect(find.text(en.selectFirmwareFileAgain), findsNothing);
    expect(find.byIcon(Icons.folder_open), findsNothing);
    expect(canStart(tester), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
      'iOS without a TLS service cannot fall back to a file or another service',
      (tester) async {
    await _open(tester, ios: true, hasService: false);
    expect(find.textContaining('Service properties'), findsOneWidget);
    expect(find.text(en.localFirmwareTitle), findsNothing);
    expect(find.text(en.selectFirmwareFile), findsNothing);
    expect(find.text(en.downloadFirmwareButton), findsNothing);
    expect(canStart(tester), isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  final binary = Platform.environment['CLIP_TEST_BIN'];
  final version = Platform.environment['CLIP_TEST_VERSION'];
  if (binary != null && version != null) {
    Future<_Controller> download(WidgetTester tester,
        {_Controller? initial}) async {
      final service =
          _Dedicated(image: File(binary).readAsBytesSync(), version: version);
      final dir = Directory.systemTemp.createTempSync('clip-ota-test-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bus.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getTemporaryDirectory');
        return dir.path;
      });
      addTearDown(() {
        bus.setMockMethodCallHandler(channel, null);
        dir.deleteSync(recursive: true);
      });
      final controller =
          await _open(tester, ios: true, service: service, initial: initial);
      expect(canStart(tester), isFalse);
      await tester.tap(find.text(en.downloadFirmwareButton));
      await _until(tester, find.textContaining('Firmware downloaded'));
      expect(service.downloads, 1);
      expect(find.text(en.selectFirmwareFileAgain), findsNothing);
      return controller;
    }

    testWidgets('iOS enables the signed update when Wi-Fi becomes idle',
        (tester) async {
      final controller = await download(tester,
          initial: _Controller()..recState = 'transmitting');
      expect(canStart(tester), isFalse);
      expect(find.textContaining('Wi-Fi'), findsOneWidget);
      expect(find.text(en.firmwareDownloadedReady), findsNothing);
      controller.recState = 'idle';
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(canStart(tester), isTrue);
      final reads = controller.statusReads;
      await tester.pump(const Duration(minutes: 1));
      expect(controller.statusReads, reads);
      expect(controller.attempts, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('iOS retries unavailable status but never grants a paused Clip',
        (tester) async {
      final controller = await download(tester,
          initial: _Controller()..statusUnavailable = true);
      expect(canStart(tester), isFalse);
      controller
        ..statusUnavailable = false
        ..recState = 'paused';
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(canStart(tester), isFalse);
      controller.recState = 'idle';
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(canStart(tester), isTrue);
      expect(controller.attempts, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('iOS checks fresh power and suspends retries in the background',
        (tester) async {
      // The saved battery is 80%, but the current device is below 50%.
      final controller =
          await download(tester, initial: _Controller()..battery = 42);
      expect(canStart(tester), isFalse);
      expect(find.textContaining('Charge your Clip'), findsOneWidget);
      final reads = controller.statusReads;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 12));
      expect(controller.statusReads, reads);
      controller.charging = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(canStart(tester), isTrue);
      expect(controller.attempts, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a disconnected Clip cannot release a pending firmware check',
        (tester) async {
      final controller = await download(tester,
          initial: _Controller()..recState = 'transmitting');
      controller.dropLink();
      await tester.pumpAndSettle();
      final reads = controller.statusReads;
      controller.recState = 'idle';
      await tester.pump(const Duration(seconds: 12));
      expect(controller.statusReads, reads);
      expect(canStart(tester), isFalse);
      controller.restoreLink();
      await tester.pumpAndSettle();
      expect(canStart(tester), isTrue);
      expect(controller.attempts, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('iOS verifies a single signed cloud image and asks before OTA',
        (tester) async {
      final controller = await download(tester);
      expect(find.text(en.firmwareDownloadedReady), findsOneWidget);
      expect(canStart(tester), isTrue);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Install signed firmware $version'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(controller.attempts, 0);
      await tester.tap(find.text('Install'));
      await _until(
          tester, find.textContaining('Invalid or expired update code'));
      expect(controller.attempts, 1);
      expect(canStart(tester), isTrue);
      expect(find.text(en.localFirmwareTitle), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  test('device help describes control-only BLE in both locales', () {
    for (final lang in ['en', 'zh']) {
      final text = AppLocalizations(Locale(lang)).deviceProtocolSummary;
      expect(text, contains('Wi-Fi DTLS'));
      expect(text, isNot(contains('6E400004')));
    }
  });

  testWidgets('connection changes refresh the page and require a package',
      (tester) async {
    final controller = await _open(tester);
    expect(canStart(tester), isFalse);
    expect(find.text(en.cloudFirmwareTitle), findsOneWidget);
    if (ClipManagement.available) {
      expect(find.textContaining('1.4.1'), findsWidgets);
      expect(find.textContaining('hardware verification'), findsOneWidget);
    }
    controller.dropLink();
    await tester.pumpAndSettle();
    expect(find.text(en.otaDeviceNotConnected), findsOneWidget);
    controller.restoreLink();
    await tester.pumpAndSettle();
    expect(find.text(en.otaDeviceNotConnected), findsNothing);
    expect(canStart(tester), isFalse);
  });

  final path = Platform.environment['CLIP_TEST_OTA'];
  if (path == null) return;
  testWidgets('confirmed package cannot cross links and denial allows retry',
      (tester) async {
    final controller = await _open(tester);
    final picker = _File(path);
    FilePicker.platform = picker;
    await tester.tap(find.text(en.selectFirmwareFile));
    await _until(tester, find.text(en.selectFirmwareFileAgain));
    expect(canStart(tester), isTrue);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsNWidgets(2));
    // Replace the physical link with a new one bearing the same remote ID.
    controller.dropLink();
    controller.restoreLink();
    await tester.tap(find.text('Install'));
    await _until(tester, find.textContaining('Bluetooth connection changed'));
    expect(controller.attempts, 0);
    expect(canStart(tester), isTrue);

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Install'));
    await _until(tester, find.textContaining('Invalid or expired update code'));
    expect(controller.attempts, 1);
    expect(canStart(tester), isTrue);

    controller.dropLink();
    controller.recState = 'paused';
    controller.restoreLink();
    await tester.pumpAndSettle();
    expect(canStart(tester), isFalse);
    picker.path = '/nonexistent/private-test-name.zip';
    await tester.ensureVisible(find.text(en.selectFirmwareFileAgain));
    await tester.tap(find.text(en.selectFirmwareFileAgain));
    await _until(tester, find.text(en.selectFirmwareFile));
    expect(find.textContaining('private-test-name'), findsNothing);
    controller.dropLink();
    controller.recState = 'idle';
    controller.restoreLink();
    await tester.pumpAndSettle();
    expect(canStart(tester), isFalse);
    expect(controller.attempts, 1);
  });

  for (final ending in [
    'verified',
    'version mismatch',
    'closed early',
    'native error',
    'native timeout',
  ]) {
    testWidgets('mcumgr signed transfer with $ending', (tester) async {
      final native = NativeUpgrade(_id);
      if (ending == 'native timeout') native.delayedUpdate = Completer<void>();
      final controller = await _open(tester);
      controller.allow = true;
      // Widget tests have no registered picker until the test installs one.
      FilePicker.platform = _File(path);
      await tester.tap(find.text(en.selectFirmwareFile));
      await _until(tester, find.text(en.selectFirmwareFileAgain));
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install'));
      // The initial progress view also appears during the signed file reread.
      // Wait for the native update call, not just this view's default label.
      for (var i = 0; i < 100 && native.update == null; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
      }
      expect(native.calls, ['initializeUpdateManager', 'update']);
      await tester.pumpAndSettle();
      final call = native.update!;
      expect(call.deviceUuid, _id);
      expect(call.configuration.eraseAppSettings, isFalse);
      expect(call.configuration.firmwareUpgradeMode,
          ProtoFirmwareUpgradeConfiguration_FirmwareUpgradeMode.CONFIRM_ONLY);
      expect(call.images.map((i) => i.image), [0, 1]);
      final appSize = call.images.first.data.length;
      final netSize = call.images.last.data.length;
      final total = appSize + netSize;
      expect(controller.attempts, 1);
      expect(controller.checks, 0);
      expect(controller.released, isFalse);
      native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.SUCCESS,
          id: 'other-device');
      await tester.pump();
      expect(controller.checks, 0);
      // On iOS mcumgr queries the bootloader and slots before data transfer.
      for (final phase in [
        ProtoUpdateStateChanges_FirmwareUpgradeState.REQUEST_MCU_MGR_PARAMETERS,
        ProtoUpdateStateChanges_FirmwareUpgradeState.BOOTLOADER_INFO,
        ProtoUpdateStateChanges_FirmwareUpgradeState.VALIDATE,
      ]) {
        native.state(phase);
        await tester.pumpAndSettle();
        expect(find.text('0%'), findsOneWidget);
      }
      native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.UPLOAD);
      native.sent(appSize, total ~/ 2);
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
      // Stale or malformed progress cannot stand for a whole new image.
      native.sent(appSize, 0);
      native.sent(appSize, appSize + 1);
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);

      if (ending == 'closed early' ||
          ending == 'native error' ||
          ending == 'native timeout') {
        if (ending == 'closed early') {
          native.done();
        } else if (ending == 'native error') {
          native.states.success(ProtoUpdateStateChangesStreamArg(
                  uuid: _id,
                  error: ProtoError(localizedDescription: 'native-test-only'))
              .writeToBuffer());
        } else {
          // A success event alone cannot complete a hung platform call.
          native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.SUCCESS);
          await tester.pump();
          await tester.pump(const Duration(minutes: 21));
        }
        await _until(tester, find.byKey(const ValueKey('failure')));
        expect(controller.checks, 0);
        if (ending == 'native timeout') {
          expect(find.textContaining('Update timed out'), findsOneWidget);
          native.delayedUpdate!.complete();
          await tester.pumpAndSettle();
          expect(controller.checks, 0);
        }
        expect(find.textContaining('native-test-only'), findsNothing);
        expect(find.byKey(const ValueKey('success')), findsNothing);
      } else {
        native.sent(appSize, appSize);
        native.sent(netSize, netSize ~/ 2);
        await tester.pumpAndSettle();
        expect(
            find.text('${((appSize + netSize ~/ 2) * 100 / total).round()}%'),
            findsOneWidget);
        native.sent(netSize, netSize);
        native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.RESET);
        await tester.pumpAndSettle();
        expect(find.text('Resetting device...'), findsOneWidget);
        expect(controller.checks, 0);
        native.state(ProtoUpdateStateChanges_FirmwareUpgradeState.SUCCESS);
        await _until(tester, find.text('Reconnecting to verify firmware…'));
        expect(controller.checks, 1);
        expect(find.byKey(const ValueKey('success')), findsNothing);
        expect(find.text('Reconnecting to verify firmware…'), findsOneWidget);
        if (ending == 'version mismatch') {
          controller.verification
              .completeError(const ClipControlException('version_unverified'));
        } else {
          controller.verification.complete(controller.selected);
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        if (ending == 'version mismatch') {
          expect(find.textContaining('Version unverified'), findsOneWidget);
          expect(find.byKey(const ValueKey('success')), findsNothing);
        } else {
          expect(
              find.textContaining('Verified firmware ${controller.selected}'),
              findsOneWidget);
        }
      }
      expect(controller.released, isTrue);
      expect(native.calls, ['initializeUpdateManager', 'update', 'kill']);
    });
  }
}
