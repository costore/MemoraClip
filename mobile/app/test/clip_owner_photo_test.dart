import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:respeaker_app/src/app/theme/memora.dart';
import 'package:respeaker_app/src/core/l10n/app_localizations.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_device_settings.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_owner_portrait.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

final _a = Device(
    id: 'ble-a',
    name: 'Desk Clip',
    model: 'Clip',
    isOnline: false,
    sn: '1122334455667788');
final _b = Device(
    id: 'ble-b',
    name: 'Desk Clip',
    model: 'Clip',
    isOnline: false,
    sn: '9988776655443322');

Widget _app(Widget child, {String language = 'en'}) => ProviderScope(
      child: MaterialApp(
        theme: Memora.light(),
        locale: Locale(language),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: child,
      ),
    );

Widget _portrait(Device device) => _app(Scaffold(
    body: Center(child: ClipOwnerPortrait(device: device, size: 216))));

final _custom =
    find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage);

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  // File reads and Flutter's image codec finish outside the test clock.
  for (var i = 0; i < 100 && target.evaluate().isEmpty; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpAndSettle();
  expect(target, findsOneWidget);
}

Future<void> _pick(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Change owner photo'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Choose from Photos'));
  await tester.pumpAndSettle();
}

Future<void> _writeSplitImage(File file) async {
  final recording = ui.PictureRecorder();
  final canvas = Canvas(recording);
  canvas.drawColor(const Color(0xffff0000), BlendMode.src);
  canvas.drawRect(const Rect.fromLTWH(160, 0, 160, 160),
      Paint()..color = const Color(0xff0000ff));
  final picture = recording.endRecording();
  final image = await picture.toImage(320, 160);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  await file.writeAsBytes(data!.buffer.asUint8List());
}

Future<List<int>> _centerPixel(Uint8List encoded) async {
  final codec = await ui.instantiateImageCodec(encoded);
  final image = (await codec.getNextFrame()).image;
  final offset = (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
  final raw = await image.toByteData();
  final pixel = raw!.buffer.asUint8List(offset, 4).toList();
  image.dispose();
  codec.dispose();
  return pixel;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  const picker = MethodChannel('plugins.flutter.io/image_picker');
  const settings = MethodChannel('cc.seeed.voice/settings');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  String? selection;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('clip-owner-test-');
    selection = null;
    messenger.setMockMethodCallHandler(settings, (call) async {
      if (call.method != 'clipOwnerPhotoDirectory') {
        throw MissingPluginException();
      }
      return directory.path;
    });
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'pickImage');
      expect(call.arguments['source'], ImageSource.gallery.index);
      expect(call.arguments['requestFullMetadata'], isFalse);
      return selection;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(settings, null);
    messenger.setMockMethodCallHandler(picker, null);
    directory.deleteSync(recursive: true);
  });

  testWidgets('settings portrait opens photos separately from renaming',
      (tester) async {
    var renamed = false;
    await tester.pumpWidget(_app(
        ClipDeviceSettings(
          device: _a,
          connected: false,
          loading: false,
          runtime: null,
          networkCount: null,
          onRefresh: () {},
          onName: () => renamed = true,
          onFirmware: () {},
          onNetworks: () {},
          onUploads: () {},
          onMode: (_) {},
        ),
        language: 'zh'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ClipPortrait));
    await tester.pumpAndSettle();
    expect(renamed, isFalse);
    expect(find.text('从相册选择'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Desk Clip'));
    expect(renamed, isTrue);
  }, variant: ios);

  testWidgets('cancelling the picker or the crop does not save a photo',
      (tester) async {
    await tester.pumpWidget(_portrait(_a));
    await tester.pumpAndSettle();
    await _pick(tester);
    expect(find.byType(ClipPortrait), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    selection = File('assets/product/clip.webp').absolute.path;
    await _pick(tester);
    await _waitFor(tester, find.text('Use Photo'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(directory.listSync(), isEmpty);
    expect(find.byType(ClipPortrait), findsOneWidget);
  }, variant: ios);

  testWidgets(
      'dragging selects the visible crop and a failed change preserves it',
      (tester) async {
    final inputs = Directory.systemTemp.createTempSync('owner-photo-picker-');
    addTearDown(() => inputs.deleteSync(recursive: true));
    final sample = File('${inputs.path}/split.png');
    await tester.runAsync(() => _writeSplitImage(sample));
    selection = sample.path;
    await tester.pumpWidget(_portrait(_a));
    await tester.pumpAndSettle();
    MemoryImage? previous;
    for (final direction in [1, -1]) {
      await _pick(tester);
      await _waitFor(tester, find.text('Use Photo'));
      await tester.drag(
          find.byType(InteractiveViewer), Offset(124.0 * direction, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Photo'));
      final expected = direction == 1 ? [255, 0, 0, 255] : [0, 0, 255, 255];
      await _waitFor(
          tester,
          find.byWidgetPredicate(
            (w) => w is Image && w.image is MemoryImage && w.image != previous,
          ));
      final saved = (directory.listSync().single as File).readAsBytesSync();
      expect(await tester.runAsync(() => _centerPixel(saved)), expected);
      previous = tester.widget<Image>(_custom).image as MemoryImage;
      expect(previous.bytes, saved);
    }
    selection = '${inputs.path}/unavailable.png';
    await _pick(tester);
    await _waitFor(tester, find.byType(SnackBar));
    expect(_custom, findsOneWidget);
    final remaining = (directory.listSync().single as File).readAsBytesSync();
    expect(
        await tester.runAsync(() => _centerPixel(remaining)), [0, 0, 255, 255]);
    expect(sample.existsSync(), isTrue);
    expect(tester.takeException(), isNull);
  }, variant: ios);

  testWidgets(
      'a crop survives restart and renaming, stays local to one Clip and can be reset',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_portrait(_a));
    await tester.pumpAndSettle();
    selection = File('assets/product/clip.webp').absolute.path;
    await _pick(tester);
    await _waitFor(tester, find.text('Use Photo'));
    await tester.tap(find.text('Use Photo'));
    await _waitFor(tester, _custom);
    expect(directory.listSync(), hasLength(1));
    final saved = (directory.listSync().single as File).readAsBytesSync();
    final image = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(saved);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    });
    expect(image!.width, image.height);
    expect(image.width, inInclusiveRange(512, 1024));
    image.dispose();
    await tester.pumpWidget(_portrait(_b));
    await tester.pumpAndSettle();
    expect(_custom, findsNothing);
    expect(find.byType(ClipPortrait), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester
        .pumpWidget(_portrait(_a.copyWith(id: 'new-ble-a', name: 'Studio')));
    await _waitFor(tester, _custom);
    expect((tester.widget<Image>(_custom).image as MemoryImage).bytes, saved);
    selection = null;
    await _pick(tester);
    expect(_custom, findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Change owner photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore default icon'));
    await _waitFor(tester, find.byType(ClipPortrait));
    expect(directory.listSync(), isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: ios);
}
