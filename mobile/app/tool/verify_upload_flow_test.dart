// Real TLS client, SDK frames, NCS DTLS uploader, receipts, playback and OTA.
// The simulated BLE peer joins automatically using a disposable test key.
import 'dart:typed_data';

import 'package:respeaker_app/src/core/platform/credential_store.dart';
import 'package:respeaker_app/src/features/device/data/clip_audio.dart';
import 'package:respeaker_app/src/features/device/data/clip_firmware.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_controller.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_library_page.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

String requiredSetting(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) throw StateError('Missing $name');
  return value;
}

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class _SyntheticClip {
  final id = requiredSetting('CLIP_TEST_DEVICE');
  final credential = Uint8List(88);
  String get scope => hex(credential.sublist(24, 40));
  bool get bound => credential.first == 1;
  int chunks = 0;
  bool available = true;

  void clear() => credential.fillRange(0, credential.length, 0);

  late final control =
      ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
    final data = <String, dynamic>{};
    if (cmd == 'AT+UP?') {
      data.addAll({
        'device': id,
        'count': 0,
        'queued': 0,
        'active': false,
        'scope_id': bound ? scope : '',
        'provisioned': bound,
        'phase': 'idle',
        'owned': false,
        'authorized': false,
        'auto': false,
        'server': bound
            ? InternetAddress.fromRawAddress(credential.sublist(2, 6)).address
            : '',
        'port': ByteData.sublistView(credential).getUint16(6)
      });
    } else if (cmd == 'AT+NET?') {
      data['profiles'] = <String>[];
    } else if (cmd != 'AT+OWN' && cmd != 'AT+OWN=123456') {
      throw StateError('Unexpected simulated control');
    }
    return {'ok': true, 'data': data};
  }, (frames) async {
    if (frames.first != 'AT+CFG=B,T,88' || frames.last != 'AT+CFG=C') {
      throw StateError('Expected one atomic grant');
    }
    int next = 0;
    for (final frame in frames.skip(1).take(frames.length - 2)) {
      final match = RegExp(r'^AT\+CFG=D,(\d+),([a-f0-9]+)$').firstMatch(frame);
      if (frame.length > 20 || match == null || int.parse(match[1]!) != next) {
        throw StateError('Invalid minimum-MTU staging');
      }
      final data = match[2]!;
      for (int i = 0; i < data.length; i += 2) {
        credential[next++] = int.parse(data.substring(i, i + 2), radix: 16);
      }
      chunks++;
    }
    if (next != 88 || hex(credential.sublist(16, 24)) != id) {
      throw StateError('Device identity mismatch');
    }
    return {'ok': true, 'data': <String, dynamic>{}};
  }, () => 20);

  Future<int> send(Uint8List opus, String sid, ClipTarget target,
      {bool stop = false}) async {
    final peer =
        InternetAddress.fromRawAddress(credential.sublist(2, 6)).address;
    final port = ByteData.sublistView(credential).getUint16(6);
    if (!bound ||
        !target.matches(peer, port) ||
        peer != requiredSetting('CLIP_SERVER_IPV4') ||
        port != int.parse(requiredSetting('CLIP_UDP_PORT'))) {
      throw StateError('Refusing an unverified destination');
    }
    final proc = await Process.start(requiredSetting('CLIP_DTLS_SAMPLE'), [
      Uri.parse(requiredSetting('CLIP_PUBLIC_ORIGIN')).host == '127.0.0.1'
          ? '127.0.0.1'
          : target.serviceName ?? peer,
      '$port',
      sid,
      '${opus.length}',
      '1120',
      '16',
      '0',
      stop ? '300000' : '0',
      '2'
    ]);
    try {
      final out = utf8.decoder.bind(proc.stdout).join();
      final errors = proc.stderr.drain<void>();
      proc.stdin
        ..add(ascii.encode(hex(credential.sublist(40, 56))))
        ..add(credential.sublist(56, 88))
        ..add(credential.sublist(16, 40))
        ..add(opus);
      await proc.stdin.close();
      final status = await proc.exitCode.timeout(const Duration(seconds: 60));
      await errors;
      if (status != (stop ? 7 : 0)) {
        throw StateError('C upload failed ($status)');
      }
      final reply = jsonDecode(await out) as Map;
      if (stop) {
        if (reply['new_bytes'] != 0) {
          throw StateError('Interrupted transfer credited');
        }
        return 0;
      }
      final count = reply['new_bytes'] as int;
      if (reply['result'] != 0 ||
          count + (reply['resumed'] as int) != opus.length) {
        throw StateError('Receipt accounting mismatch');
      }
      return count;
    } finally {
      proc.kill();
    }
  }
}

void main() {
  testWidgets('isolated direct upload and app receipt after disconnect',
      (tester) async {
    if (Platform.environment['CLIP_TEST_PUBLIC'] != '1') {
      fail('Run explicitly with CLIP_TEST_PUBLIC=1 and isolated test settings');
    }
    final origin = Uri.parse(requiredSetting('CLIP_PUBLIC_ORIGIN'));
    final private = requiredSetting('CLIP_TEST_PRIVATE');
    final context = origin.host == '127.0.0.1'
        ? (SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates('$private/tunnel-ca.pem'))
        : null;
    final api = ClipManagement.available
        ? ClipManagement.controller()
        : ClipManagement(ClipManagement.controllerAccount, origin, context: context);
    if (api.api != origin) fail('Expected the configured test origin');
    const key = ClipManagement.phoneKey;
    final token = File(requiredSetting('CLIP_TEST_CONTROLLER_FILE'))
        .readAsStringSync()
        .trim();
    await CredentialStore.write(key, token);
    final clip = _SyntheticClip();
    const sid = '20261221123456';
    final model = WifiTransferController(clip.id,
        getControl: () => clip.available ? clip.control : null,
        management: api,
        account: api.account);
    var revoke = false;
    Future<T> online<T>(Future<T> Function() fn) => fn();
    try {
      final verified = await tester.runAsync(() => online(() async {
            final sample = await Process.run(
                requiredSetting('CLIP_OPUS_FIXTURE'), [],
                stdoutEncoding: null, stderrEncoding: null);
            final opus = Uint8List.fromList(sample.stdout as List<int>);
            if (sample.exitCode != 0 ||
                opus.length != 1049600 ||
                sha256.convert(opus).toString() !=
                    '5b2e6912590837b5a50f9046956b2eb3271ddf88635bf1ffa23efa5cd17285ce') {
              throw StateError(
                  'Expected the reproducible synthetic Opus fixture');
            }
            await model.start();
            final target = model.target;
            if (target == null ||
                !target.matches(requiredSetting('CLIP_SERVER_IPV4'),
                    int.parse(requiredSetting('CLIP_UDP_PORT')))) {
              throw StateError(
                  'Test TLS connection or destination failed (${model.error ?? model.serviceError})');
            }
            revoke = true;
            final ok = await model.bind(
                target.server, target.port, () async => '123456',
                rotate: false);
            if (!ok || !model.pendingForClip || clip.chunks <= 1) {
              throw StateError(
                  'Pending grant was not delivered (${model.error ?? model.serviceError})');
            }
            final phones = model.linkedPhones;
            if (phones == null ||
                phones.limit != 5 ||
                phones.entries.length != 1 ||
                !phones.entries.single.current) {
              throw StateError(
                  'Expected the authenticated phone in grant_status');
            }
            // Leave Bluetooth and the phone out of the entire data transfer.
            clip.available = false;
            await model.refresh();
            if (model.linkedPhones?.entries.singleOrNull !=
                phones.entries.single) {
              throw StateError('Phone list changed after Bluetooth disconnect');
            }
            await clip.send(opus, sid, target, stop: true);
            await api.allowLive(clip.id, clip.scope, false);
            await model.refresh();
            final provisional = model.history.single;
            if (provisional['session'] != sid ||
                provisional['uploading'] != true ||
                provisional.containsKey('committed_at') ||
                model.cloudAllowsLive) {
              throw StateError('Missing ordinary upload with live capture off');
            }
            final preview = await ClipAudioSource.prepare(
                api, clip.id, clip.scope, sid, () => model.canSeeCloud);
            late int saved;
            try {
              final part = await preview.request(0, 4096);
              final first = await part.stream.expand((e) => e).toList();
              if (preview.args['snapshot_id'] == null ||
                  preview.bytes >= 4096044 ||
                  ascii.decode(first.sublist(0, 4)) != 'RIFF' ||
                  !first.skip(44).any((sample) => sample != 0)) {
                throw StateError('Expected a playable upload before COMMIT');
              }
              saved = await clip.send(opus, sid, target);
              final replay = await preview.request(0, 4096);
              final after = await replay.stream.expand((e) => e).toList();
              if (sha256.convert(first) != sha256.convert(after)) {
                throw StateError('Upload preview changed during playback');
              }
              debugPrint('Verified upload playback before and after FINISH.');
            } finally {
              preview.close();
            }
            if (saved <= 0 ||
                saved >= opus.length ||
                await clip.send(opus, sid, target) != 0) {
              throw StateError('Resume or duplicate was miscounted');
            }
            await model.refresh();
            if (model.connected ||
                model.history.length != 1 ||
                model.history.single['session'] != sid ||
                model.history.single['audio_bytes'] != opus.length ||
                model.history.single['files'] != 2 ||
                model.history.single['marks'] != true) {
              throw StateError('Missing receipt after BLE disconnect');
            }
            final parts = await api.receipts(clip.id, sid);
            if (parts.map((f) => f['file']).join(',') !=
                'session.json,0001.opus,0002.opus,marks.bin') {
              throw StateError('Missing file receipts');
            }
            final half = opus.length ~/ 2;
            for (int i = 0; i < 2; i++) {
              if (parts[1 + i]['bytes'] != half ||
                  parts[1 + i]['sha256'] !=
                      sha256
                          .convert(opus.sublist(i * half, (i + 1) * half))
                          .toString()) {
                throw StateError('Audio length or SHA-256 mismatch');
              }
            }
            if (parts.last['sha256'] !=
                sha256.convert([66, 77, 82, 75, 1, 0, 7, 0, 0, 0]).toString()) {
              throw StateError('Bookmark mismatch');
            }
            final durations = ClipAudioDurations(
                api, clip.id, clip.scope, () => model.canSeeCloud);
            try {
              final length = await durations.lookup(sid);
              if (length == null ||
                  length != const Duration(seconds: 256) ||
                  clipTime(length) != '04:16') {
                throw StateError('Incorrect duration across both Opus parts');
              }
              debugPrint('Verified one recording of ${clipTime(length)}.');
            } finally {
              durations.close();
            }
            final source = await ClipAudioSource.prepare(
                api, clip.id, clip.scope, sid, () => model.canSeeCloud);
            try {
              final range = await source.request(0, 4096);
              final wave = await range.stream.expand((e) => e).toList();
              if (range.sourceLength != 8192044 ||
                  wave.length != 4096 ||
                  ascii.decode(wave.sublist(0, 4)) != 'RIFF') {
                throw StateError('Incorrect WAV header');
              }
              final cross = await source.request(4095600, 4196600);
              final pcm = await cross.stream.expand((e) => e).toList();
              if (pcm.length != 101000 || !pcm.any((b) => b != 0)) {
                throw StateError('Incomplete audio range');
              }
            } finally {
              source.close();
            }
            final catalog = ClipFirmwareCatalog(api);
            final release = await catalog.check('1.0.0');
            if (release == null) throw StateError('Missing signed APP release');
            final binary = await catalog.fetch(release,
                cancelled: () => false, progress: (_, __) {});
            final tmp =
                await Directory.systemTemp.createTemp('clip-ota-verification-');
            try {
              final file =
                  await File('${tmp.path}/signed.bin').writeAsBytes(binary);
              final images = await OtaFirmwareProcessor.processFile(file);
              if (images.length != 1 ||
                  OtaFirmwareProcessor.verifyImages(images) !=
                      release.version) {
                throw StateError('OTA signature or version mismatch');
              }
              debugPrint(
                  'Verified signed firmware ${release.version}, ${binary.length} bytes.');
            } finally {
              await tmp.delete(recursive: true);
            }
            debugPrint(
                'Verified TLS playback and control, ${clip.chunks} fragments, resumed $saved new audio bytes, 2 Opus hashes, bookmarks and one durable receipt.');
            return true;
          }));
      expect(verified, isTrue);
      await tester.pumpWidget(ProviderScope(overrides: [
        wifiTransferControllerProvider(clip.id).overrideWith((ref) => model)
      ], child: MaterialApp(home: ClipLibraryPage(deviceId: clip.id))));
      await tester.pumpAndSettle();
      expect(find.textContaining('Saved'), findsOneWidget);
      expect(find.text('2026-12-21  12:34:56'), findsOneWidget);
      expect(find.byTooltip('Play recording'), findsOneWidget);
      expect(find.textContaining('1.05 MB'), findsOneWidget);
      final revoked = await tester.runAsync(() => online(() async {
            final ok = await model.revoke(
                () async => throw StateError('No BLE prompt while offline'));
            if (!ok ||
                model.history.isNotEmpty ||
                model.linkedPhones?.entries.isNotEmpty == true ||
                (await api.status(clip.id))['active'] == true) {
              throw StateError('Revocation failed');
            }
            revoke = false;
            return true;
          }));
      expect(revoked, isTrue);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Play recording'), findsNothing);
      debugPrint(
          'Flutter receipt page verified. Temporary test grant revoked.');
    } finally {
      clip.clear();
      await tester.runAsync(() => online(() async {
            try {
              if (revoke) await api.revoke(clip.id);
            } finally {
              await CredentialStore.write(key, null);
            }
          }));
      await tester.pumpWidget(const SizedBox.shrink());
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
