import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:mcumgr_flutter/mcumgr_flutter.dart' as mcumgr;
import 'package:mcumgr_flutter/models/firmware_upgrade_mode.dart';

import '../utils/sdk_log.dart';
import 'firmware_processor.dart';

/// Simulator-only host transport. The host must independently approve and
/// verify the same images before sending any SMP request.
typedef SimulatorOta = Future<void> Function(
    String device, List<String> hashes, void Function(int, int) progress);

/// High-level OTA upgrade phase, normalised across iOS/Android mcumgr behaviour.
enum OtaPhase {
  /// Initial state before any work has started.
  idle,

  /// Firmware archive is being parsed / verified.
  preparing,

  /// Uploading image bytes over BLE (SMP) — this is where most time is spent.
  uploading,

  /// Validating / testing the uploaded image on the device.
  validating,

  /// Device is rebooting / swapping the active slot.
  resetting,

  /// The native transfer manager reported success. Reconnect and check the
  /// running version before reporting a successful install to the user.
  success,

  /// The upgrade failed; see [OtaSession.lastError].
  failed,

  /// The upgrade was cancelled.
  cancelled,
}

/// A single OTA progress event emitted by [OtaSession.events].
class OtaProgress {
  /// Current phase of the upgrade.
  final OtaPhase phase;

  /// Aggregated progress in `0.0 .. 1.0` across all images in the archive.
  final double progress;

  /// Bytes flashed so far across all images.
  final int bytesSent;

  /// Total bytes to flash across all images.
  final int totalBytes;

  /// Plain-English status text suitable for UI display.
  final String message;

  const OtaProgress({
    required this.phase,
    required this.progress,
    required this.bytesSent,
    required this.totalBytes,
    required this.message,
  });

  @override
  String toString() =>
      'OtaProgress(phase=$phase, progress=${(progress * 100).toStringAsFixed(1)}%, '
      '$bytesSent/$totalBytes, "$message")';
}

/// Drives a single firmware upgrade end-to-end.
///
/// Typical usage:
///
/// ```dart
/// final session = OtaSession(deviceId: conn.device.remoteId.str);
/// session.events.listen((p) => print(p));
/// final ok = await session.upgrade(File('/path/to/firmware.zip'));
/// ```
///
/// The session is single-use; create a new one per upgrade attempt.
class OtaSession {
  /// Device identifier — same as `BluetoothDevice.remoteId.str` from the BLE
  /// client. mcumgr uses this to (re)connect over SMP, independent of the
  /// AT(JSON) BLE link.
  final String deviceId;

  OtaSession({required this.deviceId, this.simulatorOta});
  final SimulatorOta? simulatorOta;
  String? _targetVersion;
  String? get targetVersion => _targetVersion;
  Completer<bool>? _done;
  bool _started = false;

  final _events = StreamController<OtaProgress>.broadcast();

  /// Live progress + phase events. Listen *before* calling [upgrade] to avoid
  /// missing the earliest events.
  Stream<OtaProgress> get events => _events.stream;

  OtaPhase _phase = OtaPhase.idle;
  Object? _lastError;
  StackTrace? _lastStackTrace;
  bool _cancelled = false;

  mcumgr.FirmwareUpdateManager? _manager;
  StreamSubscription<mcumgr.FirmwareUpgradeState>? _stateSub;
  StreamSubscription<mcumgr.ProgressUpdate>? _progressSub;

  OtaPhase get phase => _phase;
  Object? get lastError => _lastError;
  StackTrace? get lastStackTrace => _lastStackTrace;

  /// Run the upgrade. Returns `true` on success, `false` on failure or
  /// cancellation. Detailed reason is available via [phase] / [lastError].
  Future<bool> upgrade(
    File firmwareFile, {
    mcumgr.FirmwareUpgradeConfiguration? configuration,
  }) async {
    _emit(OtaPhase.preparing, 0, 0, 0, 'Parsing firmware...');
    final List<mcumgr.Image> images;
    try {
      images = await OtaFirmwareProcessor.processFile(firmwareFile);
    } catch (e, st) {
      _fail(e, st, 'Could not read the signed firmware package');
      return false;
    }
    return _runUpgrade(images, configuration);
  }

  /// Same as [upgrade] but accepts already-parsed mcumgr images.
  Future<bool> upgradeImages(
    List<mcumgr.Image> images, {
    mcumgr.FirmwareUpgradeConfiguration? configuration,
  }) =>
      _runUpgrade(images, configuration);

  Future<bool> _runUpgrade(
    List<mcumgr.Image> images,
    mcumgr.FirmwareUpgradeConfiguration? configuration,
  ) async {
    if (_cancelled) {
      _emit(OtaPhase.cancelled, 0, 0, 0, 'Cancelled before start');
      return false;
    }

    if (_started) {
      throw StateError('OTA session already used');
    }
    _started = true;
    images = images
        .map((e) => mcumgr.Image(
              image: e.image,
              data: Uint8List.fromList(e.data),
              slot: e.slot,
              hash: e.hash,
            ))
        .toList(growable: false);
    try {
      _targetVersion = OtaFirmwareProcessor.verifyImages(images);
    } catch (e, st) {
      _fail(e, st, 'The signed Clip image could not be verified');
      return false;
    }
    final totalBytes = images.fold<int>(0, (a, e) => a + e.data.length);
    if (totalBytes <= 0) {
      _fail(
        const OtaFirmwareException('No firmware bytes to flash'),
        StackTrace.current,
        'No firmware bytes to flash',
      );
      return false;
    }

    final config = configuration ??
        const mcumgr.FirmwareUpgradeConfiguration(
          estimatedSwapTime: Duration.zero,
          firmwareUpgradeMode: FirmwareUpgradeMode.confirmOnly,
          eraseAppSettings: false,
        );

    if (config.eraseAppSettings ||
        config.firmwareUpgradeMode != FirmwareUpgradeMode.confirmOnly) {
      _fail(
          const OtaFirmwareException(
              'Clip requires confirmOnly and retained settings'),
          StackTrace.current,
          'Unsafe OTA configuration');
      return false;
    }
    final done = _done = Completer<bool>();

    try {
      if (simulatorOta != null) {
        if (!kDebugMode || !Platform.isIOS) {
          throw StateError('Simulator bridge is disabled');
        }
        await simulatorOta!(deviceId,
            images.map((e) => sha256.convert(e.data).toString()).toList(),
            (sent, total) {
          if (total != totalBytes || sent < 0 || sent > total) {
            throw StateError('Invalid SMP upload progress');
          }
          _emit(OtaPhase.uploading, sent / total, sent, total,
              'Uploading firmware...');
        });
        if (_cancelled) return false;
        _emit(OtaPhase.resetting, 1, totalBytes, totalBytes,
            'Waiting for reboot...');
        return true;
      }
      final factory = mcumgr.FirmwareUpdateManagerFactory();
      _manager = await factory.getUpdateManager(deviceId);

      // The manager can report each image separately, or a cumulative total.
      // Use signed lengths to distinguish images from repeated progress for a
      // retried chunk. Ignore notifications for earlier images and devices.
      var index = 0;
      var offset = 0;
      var sent = 0;
      var resetting = false;

      _emit(OtaPhase.preparing, 0, 0, totalBytes, 'Preparing firmware...');

      _progressSub = _manager!.progressStream.listen((p) {
        final size = p.imageSize;
        final n = p.bytesSent;
        if (size <= 0 || n < 0 || n > size || resetting || done.isCompleted) {
          return;
        }
        var next = n;
        if (size != totalBytes) {
          final match = images.indexWhere((i) => i.data.length == size, index);
          if (match < 0) return;
          while (index < match) {
            offset += images[index++].data.length;
          }
          next += offset;
          if (n == size) {
            index++;
            offset = next;
          }
        }
        if (next <= sent || next > totalBytes) return;
        sent = next;
        _emit(OtaPhase.uploading, sent / totalBytes, sent, totalBytes,
            'Uploading firmware...');
      });

      _stateSub = _manager!.setup().listen(
        (state) {
          if (done.isCompleted) return;
          final phase = _mapState(state);
          // iOS queries parameters, bootloader and image slots before byte 1.
          // A skipped, already-active radio image may have no byte events.
          if (phase == OtaPhase.success ||
              (phase == OtaPhase.resetting && sent > 0)) {
            resetting = true;
            sent = totalBytes;
          }
          _emit(phase, sent / totalBytes, sent, totalBytes, _stateText(state));
          if (phase == OtaPhase.success && !done.isCompleted) {
            done.complete(true);
          }
        },
        onError: (Object e, StackTrace? st) {
          if (!done.isCompleted) {
            done.completeError(e, st ?? StackTrace.current);
          }
        },
        onDone: () {
          // mcumgr closes on both completion and cancellation. Only the
          // explicit success transition can authorize version verification.
          if (!done.isCompleted) done.complete(false);
        },
        cancelOnError: false,
      );

      // mcumgr's `update()` returns as soon as DFU is *started*; real
      // completion arrives via the state stream above.
      final update = _manager!.update(images, configuration: config);
      final ok = (await Future.wait<bool>(
                  [done.future, update.then((_) => true)],
                  eagerError: true)
              .timeout(const Duration(minutes: 20)))
          .first;
      if (!ok && !_cancelled) {
        throw StateError('OTA ended before success');
      }
      if (ok) {
        _emit(OtaPhase.success, 1.0, totalBytes, totalBytes,
            'Reconnecting to verify firmware...');
      }
      return ok;
    } catch (e, st) {
      if (_cancelled) {
        _emit(OtaPhase.cancelled, 0, 0, totalBytes, 'Cancelled');
        return false;
      }
      _fail(e, st, 'Firmware transfer failed');
      return false;
    } finally {
      await _cleanup();
    }
  }

  /// Abort the active upgrade. Subsequent events will be a single
  /// [OtaPhase.cancelled] entry; [upgrade] returns `false`.
  Future<void> cancel() async {
    _cancelled = true;
    if (_done != null && !_done!.isCompleted) _done!.complete(false);
    try {
      await _manager?.cancel();
    } finally {
      await _releaseManager();
    }
  }

  Future<void> _cleanup() async {
    await _progressSub?.cancel();
    await _stateSub?.cancel();
    _progressSub = null;
    _stateSub = null;
    await _releaseManager();
  }

  /// Release the native mcumgr manager so a subsequent OTA on the same device
  /// does not fail with `updateManagerExists`.
  Future<void> _releaseManager() async {
    final manager = _manager;
    _manager = null;
    if (manager == null) return;
    try {
      await manager.kill();
    } catch (e, st) {
      SdkLog.w('OtaSession: manager.kill failed', e.runtimeType, st);
    }
  }

  /// Closes the event stream. Call after the consumer is done listening.
  Future<void> dispose() async {
    await _cleanup();
    await _events.close();
  }

  void _emit(
    OtaPhase phase,
    double progress,
    int bytesSent,
    int totalBytes,
    String message,
  ) {
    _phase = phase;
    if (_events.isClosed) return;
    _events.add(OtaProgress(
      phase: phase,
      progress: progress,
      bytesSent: bytesSent,
      totalBytes: totalBytes,
      message: message,
    ));
  }

  void _fail(Object error, StackTrace stackTrace, String message) {
    _lastError = error;
    _lastStackTrace = stackTrace;
    _emit(OtaPhase.failed, -1, 0, 0, message);
    SdkLog.w('OtaSession failed', error.runtimeType, stackTrace);
  }

  static OtaPhase _mapState(mcumgr.FirmwareUpgradeState s) {
    switch (s) {
      case mcumgr.FirmwareUpgradeState.upload:
        return OtaPhase.uploading;
      case mcumgr.FirmwareUpgradeState.validate:
      case mcumgr.FirmwareUpgradeState.test:
      case mcumgr.FirmwareUpgradeState.confirm:
        return OtaPhase.validating;
      case mcumgr.FirmwareUpgradeState.reset:
      case mcumgr.FirmwareUpgradeState.eraseAppSettings:
        return OtaPhase.resetting;
      case mcumgr.FirmwareUpgradeState.bootloaderInfo:
      case mcumgr.FirmwareUpgradeState.requestMcuMgrParameters:
        return OtaPhase.preparing;
      case mcumgr.FirmwareUpgradeState.success:
        return OtaPhase.success;
      // ignore: unreachable_switch_default
      default:
        return OtaPhase.preparing;
    }
  }

  static String _stateText(mcumgr.FirmwareUpgradeState s) {
    return switch (s) {
      mcumgr.FirmwareUpgradeState.upload => 'Uploading firmware...',
      mcumgr.FirmwareUpgradeState.validate => 'Validating...',
      mcumgr.FirmwareUpgradeState.test => 'Testing...',
      mcumgr.FirmwareUpgradeState.confirm => 'Confirming...',
      mcumgr.FirmwareUpgradeState.reset => 'Resetting device...',
      mcumgr.FirmwareUpgradeState.eraseAppSettings => 'Erasing settings...',
      mcumgr.FirmwareUpgradeState.bootloaderInfo =>
        'Reading bootloader info...',
      mcumgr.FirmwareUpgradeState.requestMcuMgrParameters =>
        'Requesting parameters...',
      mcumgr.FirmwareUpgradeState.success =>
        'Reconnecting to verify firmware...',
      // ignore: unreachable_switch_default
      _ => s.toString(),
    };
  }
}
