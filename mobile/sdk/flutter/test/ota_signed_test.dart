import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcumgr_flutter/mcumgr_flutter.dart' as mcumgr;
import 'package:mcumgr_flutter/models/firmware_upgrade_mode.dart';
import 'package:sensecraft_voice/src/ota/ota_session.dart';
import 'package:sensecraft_voice/src/utils/sdk_log.dart';
import 'package:sensecraft_voice/src/ota/firmware_processor.dart';

Uint8List _archive(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, data) {
    archive.add(ArchiveFile(name, data.length, data));
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  final invalid = throwsA(isA<OtaFirmwareException>());

  test('numeric upgrades only, fail closed on downgrade and malformed versions',
      () {
    for (final current in ['1.0.0', '1.1.0', '1.1.9']) {
      expect(OtaFirmwareProcessor.isUpgrade(current, '1.1.10'), isTrue);
    }
    for (final target in ['1.0.0', '1.1.1', '1.1.1-dev', 'x.y.z', '2.1']) {
      expect(OtaFirmwareProcessor.isUpgrade('1.1.1', target), isFalse);
    }
  });

  test('refuses raw, truncated or oversized unsigned images', () async {
    for (final n in [0, 1, 1024, 950273]) {
      await expectLater(OtaFirmwareProcessor.processBin(Uint8List(n)), invalid);
    }
  });

  test('ZIP paths, arbitrary filenames and oversized entries are rejected',
      () async {
    for (final name in [
      '../clip.signed.bin',
      '/clip.signed.bin',
      'clip.signed.bin',
      'extra'
    ]) {
      final archive = _archive({
        'manifest.json': utf8.encode('{}'),
        name: Uint8List(name == 'clip.signed.bin' ? 950273 : 20),
      });
      await expectLater(OtaFirmwareProcessor.processZip(archive), invalid);
    }
  });

  test('invalid paths never reach public progress messages or SDK logs',
      () async {
    const marker = 'clip-private-filename';
    final session = OtaSession(deviceId: 'test');
    final messages = <String>[];
    SdkLog.bind(
        (level, message, error, stack) => messages.add('$message $error'));
    addTearDown(() => SdkLog.bind(null));
    final events = session.events.map((e) => e.message).toList();
    expect(await session.upgrade(File('/nonexistent/$marker.bin')), isFalse);
    expect(session.phase, OtaPhase.failed);
    await session.dispose();
    messages.addAll(await events);
    expect(messages.length, greaterThanOrEqualTo(3));
    expect(messages.join(' '), isNot(contains(marker)));
  });

  test('cancelling before transfer never creates a native manager', () async {
    final session = OtaSession(deviceId: 'test');
    await session.cancel();
    expect(await session.upgradeImages([]), isFalse);
    expect(session.phase, OtaPhase.cancelled);
    await session.dispose();
  });

  final path = Platform.environment['CLIP_TEST_OTA'];
  if (path == null) return;
  test('rejects erase, trial or unconfirmed updates before native SMP',
      () async {
    final images = await OtaFirmwareProcessor.processFile(File(path));
    for (final mode in [
      FirmwareUpgradeMode.confirmOnly,
      FirmwareUpgradeMode.testOnly,
      FirmwareUpgradeMode.testAndConfirm,
      FirmwareUpgradeMode.uploadOnly,
    ]) {
      final session = OtaSession(deviceId: 'test');
      final config = mcumgr.FirmwareUpgradeConfiguration(
        firmwareUpgradeMode: mode,
        estimatedSwapTime: Duration.zero,
        eraseAppSettings: mode == FirmwareUpgradeMode.confirmOnly,
      );
      expect(
          await session.upgradeImages(images, configuration: config), isFalse);
      expect(session.phase, OtaPhase.failed);
      expect(session.lastError, isA<OtaFirmwareException>());
      expect(session.lastError.toString(), contains('retained settings'));
      expect(session.targetVersion, Platform.environment['CLIP_TEST_VERSION']);
      await session.dispose();
    }
  });
  test(
      'verifies signed Clip archive, both cores, manifest and signature corruption',
      () async {
    final file = File(path);
    final images = await OtaFirmwareProcessor.processFile(file);
    expect(images.map((i) => i.image), [0, 1]);
    final version = OtaFirmwareProcessor.verifyImages(images);
    expect(version, Platform.environment['CLIP_TEST_VERSION']);
    await OtaFirmwareProcessor.processBin(images.first.data);
    for (final img in images) {
      final bytes = img.data;
      for (final off in [32, 520, bytes.length - 1]) {
        bytes[off] ^= 1;
        expect(() => OtaFirmwareProcessor.verifyImages(images), invalid);
        bytes[off] ^= 1;
      }
    }
    final original = ZipDecoder().decodeBytes(await file.readAsBytes());
    final manifest =
        jsonDecode(utf8.decode(original.find('manifest.json')!.content));
    manifest['files'][0]['version_MCUBOOT'] = '99.0.1+0';
    final renamed = _archive({
      'manifest.json': utf8.encode(jsonEncode(manifest)),
      'clip.signed.bin': images.first.data,
      'ipc_radio.bin': images.last.data,
    });
    await expectLater(OtaFirmwareProcessor.processZip(renamed), invalid);
  });
}
