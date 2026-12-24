import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/log/app_log.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import '../../../core/observability/sentry_service.dart';
import '../data/device_repository.dart';
import '../data/clip_registration.dart';
import '../../../core/db/clip_account.dart';
import '../../recordings/domain/recording.dart';
import '../../recordings/presentation/recordings_controller.dart';

part 'clip_initialization.dart';

final bleClientProvider =
    Provider<SenseCraftVoiceClient>((ref) => SenseCraftVoiceClient());

bool isBluetoothAdapterDisabled(BluetoothAdapterState state) =>
    state == BluetoothAdapterState.off ||
    state == BluetoothAdapterState.unavailable ||
    state == BluetoothAdapterState.turningOff;

final deviceControllerProvider =
    NotifierProvider<DeviceController, DeviceUiState>(DeviceController.new);

({Future<void> future, void Function() cancel}) debouncedDisconnectFuture(
  BluetoothDevice device, {
  Duration debounce = const Duration(milliseconds: 500),
}) {
  final completer = Completer<void>();
  Timer? debounceTimer;
  StreamSubscription<BluetoothConnectionState>? sub;
  sub = device.connectionState.listen((s) {
    if (s == BluetoothConnectionState.disconnected) {
      debounceTimer?.cancel();
      debounceTimer = Timer(debounce, () {
        if (!completer.isCompleted) {
          // Normal completion — [Future.any] treats this as disconnect without
          // leaving a rejected future that triggers PlatformDispatcher if the
          // leg already finished first.
          completer.complete();
        }
        sub?.cancel();
      });
    } else {
      debounceTimer?.cancel();
      debounceTimer = null;
    }
  });
  void cancel() {
    debounceTimer?.cancel();
    sub?.cancel();
  }

  return (future: completer.future, cancel: cancel);
}

const _kIosPairingResetTombstonePrefix = 'device.ios_pairing_reset.';
const _kIosPairingResetTombstoneTtl = Duration(hours: 24);
const _kIosPeerRemovedPairingInfoErrorCode = 'ios_peer_removed_pairing_info';
const _kIosStaleBluetoothPairingErrorCode = 'ios_stale_bluetooth_pairing';

bool _isIosPeerRemovedPairingInfo(Object error) {
  final msg = error.toString().toLowerCase();
  return msg.contains('peer removed pairing information') ||
      (ClipSimulatorBridge.installed && msg.contains('stale mac pairing')) ||
      (msg.contains('apple-code: 14') && msg.contains('pair'));
}

bool _looksLikeIosStaleBondError(Object error) {
  if (_isIosPeerRemovedPairingInfo(error)) return false;
  final msg = error.toString().toLowerCase();
  return msg.contains('insufficient authentication') ||
      msg.contains('insufficient encryption') ||
      msg.contains('auth_fail') ||
      msg.contains('authentication') ||
      msg.contains('encryption') ||
      msg.contains('pair') ||
      msg.contains('bond') ||
      msg.contains('not authorized') ||
      msg.contains('permission') ||
      msg.contains('status 5') ||
      msg.contains('status 15') ||
      msg.contains('status 137') ||
      msg.contains('characteristics not found') ||
      msg.contains('did not respond');
}

/// Narrower than [_looksLikeIosStaleBondError]: only crypto/bond failures that
/// warrant telling the user to Forget the device in iOS Settings.
bool _isIosDefiniteStaleBondError(Object error) {
  if (_isIosPeerRemovedPairingInfo(error)) return true;
  final msg = error.toString().toLowerCase();
  return msg.contains('insufficient authentication') ||
      msg.contains('insufficient encryption') ||
      msg.contains('auth_fail') ||
      msg.contains('authentication failure') ||
      msg.contains('encryption failure') ||
      msg.contains('status 5') ||
      msg.contains('status 15') ||
      msg.contains('status 137');
}

/// Compare session ids with paths persisted by earlier releases.
String _normalizeRecordingSessionRoot(String? raw) {
  var s = (raw ?? '').trim();
  if (s.isEmpty) return '';
  final i = s.indexOf('/');
  if (i >= 0) {
    s = s.substring(0, i).trim();
  }
  return s;
}

String? _recordingStartErrorMessageFromResponse(Map<String, dynamic> resp) {
  for (final key in ['msg', 'error', 'message']) {
    final o = resp[key];
    if (o != null && o.toString().trim().isNotEmpty) return o.toString().trim();
  }
  final data = resp['data'];
  if (data is Map) {
    final m = Map<String, dynamic>.from(data);
    for (final key in ['msg', 'error', 'message']) {
      final o = m[key];
      if (o != null && o.toString().trim().isNotEmpty) {
        return o.toString().trim();
      }
    }
  }
  return null;
}

bool _isNoActiveSessionStopResponse(Map<String, dynamic> resp) {
  // Firmware protocol AT+STOP error code 4005 = "Not currently recording".
  // (`py_test/docs/protocol.md` §AT+STOP → Error Cases.)
  // Treat code 4005 as a signal that the device is already idle no matter
  // which language/wording the firmware uses for the human-readable msg.
  int? parseInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  final rootCode = parseInt(resp['code']);
  if (rootCode == 4005) return true;
  final data = resp['data'];
  if (data is Map) {
    final dataCode = parseInt(data['code']);
    if (dataCode == 4005) return true;
  }

  final parts = <String>[
    (resp['error'] ?? '').toString(),
    (resp['msg'] ?? '').toString(),
    (resp['message'] ?? '').toString(),
  ];
  if (data is Map) {
    final m = Map<String, dynamic>.from(data);
    parts.addAll([
      (m['error'] ?? '').toString(),
      (m['msg'] ?? '').toString(),
      (m['message'] ?? '').toString(),
    ]);
  }
  final s = parts.join(' ').toLowerCase();
  return s.contains('no active session') ||
      s.contains('no active recording') ||
      s.contains('not currently recording') ||
      s.contains('not recording') ||
      s.contains('already stopped') ||
      s.contains('already idle');
}

/// Outcome of a recording start request.
class RecordingStartResult {
  const RecordingStartResult._({required this.ok, this.atErrorMessage});
  const RecordingStartResult.success() : this._(ok: true);

  final bool ok;
  final String? atErrorMessage;

  factory RecordingStartResult.failure({String? atErrorMessage}) {
    return RecordingStartResult._(ok: false, atErrorMessage: atErrorMessage);
  }
}

/// Outcome of [DeviceController.applyDeviceName].
///
/// `errorCode` values:
/// - `name_invalid` — App-side validation rejected the input (length /
///   control chars). UI should show an inline form error.
/// - `device_offline` — `requireDevice=true` but no live BLE link.
/// - `device_rejected` — firmware returned `ok:false` (typically "Name too
///   long" once UTF-8 byte length is included). UI should suggest a shorter
///   name.
/// - `at_failed` — write timed out or BLE error. Local DB is unchanged.
class DeviceNameApplyResult {
  final bool ok;

  /// `true` only when AT+NAME was successfully written. `false` for offline
  /// local-only saves (so the UI can show "will sync on next connect").
  final bool savedOnDeviceToo;

  /// `null` when [ok] is true.
  final String? errorCode;

  /// Best-effort firmware error message when `errorCode == 'device_rejected'`
  /// or `'at_failed'`.
  final String? atErrorMessage;

  const DeviceNameApplyResult._({
    required this.ok,
    required this.savedOnDeviceToo,
    this.errorCode,
    this.atErrorMessage,
  });

  const DeviceNameApplyResult.success({required bool savedOnDeviceToo})
      : this._(ok: true, savedOnDeviceToo: savedOnDeviceToo);

  const DeviceNameApplyResult.failure({
    required String errorCode,
    String? atErrorMessage,
  }) : this._(
          ok: false,
          savedOnDeviceToo: false,
          errorCode: errorCode,
          atErrorMessage: atErrorMessage,
        );
}

/// A simple revision counter to make "device DB readers" refresh when we persist
/// new device info (battery/firmware/mode/online).
final deviceDbRevisionProvider = StateProvider<int>((ref) => 0);

/// Bound devices from local DB; refreshes after rename / persist / bind.
final devicesListProvider = FutureProvider<List<Device>>((ref) async {
  ref.watch(deviceDbRevisionProvider);
  final repo = await ref.watch(deviceRepositoryProvider.future);
  return repo.listAll();
});

/// DB [Device.isOnline] can lag behind a live BLE link (startup race with
/// [DeviceRepository.markAllOffline], or [pollGstatAndPersist] skipped during OTA).
///
/// Multi-device aware: returns true when the device is either the active
/// foreground connection OR currently kept alive as a background link
/// (see [DeviceController] background-pool docs).
bool isDeviceEffectivelyOnline(Device device, DeviceUiState deviceState) {
  final connId = deviceState.connection?.device.remoteId.toString();
  if (connId != null && connId == device.id) return true;
  if (deviceState.backgroundConnectedIds.contains(device.id)) return true;
  return device.isOnline;
}

class DeviceUiState {
  final bool isScanning;
  final BluetoothAdapterState adapterState;
  final List<ScanResult> results;
  final SenseCraftVoiceConnection? connection;
  final String? lastResponse;
  final int mtu;
  final String? error;

  /// Optional error code for i18n (e.g. device_disconnected_resume).
  final String? errorCode;

  /// Device ID of last connected device; kept on disconnect for auto-reconnect.
  final String? lastConnectedDeviceId;

  /// 'idle' | 'reconnecting' | 'success' | 'failed'
  final String reconnectStatus;

  /// Last known `AT+GSTAT` session state: `idle` | `recording` | `paused`. Null when unknown / disconnected.
  /// Used to hide Fast Sync while the device is recording (Wi‑Fi sync is not allowed then).
  final String? firmwareRecState;

  /// Most recent bookmark notification reported by the device (via
  /// `event:"mark"`, see `protocol.md` 7.1.2 / Appendix E.5).
  ///
  /// Populated on both AT+MARK ack (when the firmware echoes the unsolicited
  /// event) and physical short-press on the device button. UI listens to
  /// this in [RecordingSessionSheet] to show "device added a bookmark"
  /// feedback even when the phone is asleep / sheet is in the background.
  final DeviceBookmarkNotice? lastBookmark;

  /// Device IDs of background-pool BLE links. These are devices the user
  /// previously connected to and switched away from — the GATT link is kept
  /// alive (battery notify still updates DB, disconnect is detected) so the
  /// UI shows them as "online" and switching back is instant. AT/file/recording
  /// subscriptions are NOT active for these devices; only the foreground
  /// [connection] gets full controller plumbing.
  final Set<String> backgroundConnectedIds;

  const DeviceUiState({
    required this.isScanning,
    this.adapterState = BluetoothAdapterState.unknown,
    required this.results,
    required this.connection,
    required this.lastResponse,
    required this.mtu,
    required this.error,
    this.errorCode,
    this.lastConnectedDeviceId,
    this.reconnectStatus = 'idle',
    this.firmwareRecState,
    this.lastBookmark,
    this.backgroundConnectedIds = const <String>{},
  });

  bool get firmwareAppearsRecordingOrPaused =>
      firmwareRecState == 'recording' || firmwareRecState == 'paused';

  factory DeviceUiState.initial() => const DeviceUiState(
        isScanning: false,
        adapterState: BluetoothAdapterState.unknown,
        results: [],
        connection: null,
        lastResponse: null,
        mtu: 23,
        error: null,
        lastConnectedDeviceId: null,
        reconnectStatus: 'idle',
        firmwareRecState: null,
        lastBookmark: null,
        backgroundConnectedIds: <String>{},
      );

  DeviceUiState copyWith({
    bool? isScanning,
    BluetoothAdapterState? adapterState,
    List<ScanResult>? results,
    SenseCraftVoiceConnection? connection,
    bool clearConnection = false,
    String? lastResponse,
    int? mtu,
    String? error,
    String? errorCode,
    bool clearErrorCode = false,
    String? lastConnectedDeviceId,
    bool clearLastConnectedDeviceId = false,
    String? reconnectStatus,
    String? firmwareRecState,
    bool clearFirmwareRecState = false,
    DeviceBookmarkNotice? lastBookmark,
    bool clearLastBookmark = false,
    Set<String>? backgroundConnectedIds,
  }) {
    return DeviceUiState(
      isScanning: isScanning ?? this.isScanning,
      adapterState: adapterState ?? this.adapterState,
      results: results ?? this.results,
      // `connection: null` does NOT clear via `??` (Dart can't distinguish
      // "not passed" from "passed null" in optional parameters). Callers must
      // pass `clearConnection: true` to explicitly null the link — disconnect,
      // GATT-drop handlers and `_demoteCurrentToBackground` rely on this.
      connection: clearConnection ? null : (connection ?? this.connection),
      lastResponse: lastResponse ?? this.lastResponse,
      mtu: mtu ?? this.mtu,
      error: error,
      errorCode: clearErrorCode
          ? null
          : (errorCode ?? (error != null ? null : this.errorCode)),
      lastConnectedDeviceId: clearLastConnectedDeviceId
          ? null
          : (lastConnectedDeviceId ?? this.lastConnectedDeviceId),
      reconnectStatus: reconnectStatus ?? this.reconnectStatus,
      firmwareRecState: clearFirmwareRecState
          ? null
          : (firmwareRecState ?? this.firmwareRecState),
      lastBookmark:
          clearLastBookmark ? null : (lastBookmark ?? this.lastBookmark),
      backgroundConnectedIds:
          backgroundConnectedIds ?? this.backgroundConnectedIds,
    );
  }
}

class _BackgroundLink {
  final SenseCraftVoiceConnection conn;
  final AtTransport at;
  StreamSubscription<BluetoothConnectionState>? connSub;
  StreamSubscription<int>? batterySub;

  /// Periodic AT+GSTAT keepalive on this dormant link. Android may silently
  /// allow a no-traffic LE connection to degrade so the next AT after promote
  /// times out even though the OS still reports "connected" — that surfaces
  /// to the user as "switched over, shows online but commands can't be sent". Pinging every few seconds
  /// keeps the radio active and also gives us an early signal when the peer
  /// has gone (so the pool entry can be evicted before the user tries to
  /// switch).
  Timer? keepaliveTimer;

  /// Consecutive keepalive failures. After [DeviceController._kBackgroundKeepaliveMaxFailures]
  /// the link is evicted so the UI no longer claims this device is online.
  int consecutiveKeepaliveFailures = 0;

  _BackgroundLink({
    required this.conn,
    required this.at,
    required this.connSub,
    required this.batterySub,
  });

  String get deviceId => conn.device.remoteId.toString();
}

/// Snapshot of the latest `event:"mark"` notification (per protocol 7.1.2).
///
/// Each instance is uniquely identifiable by its [seq] counter — UI widgets
/// use `seq` to detect that a new device-side bookmark arrived even when
/// `markCount` is unchanged (e.g. legacy firmware that always returns 0).
class DeviceBookmarkNotice {
  /// Monotonic counter incremented each time the controller receives an
  /// `event:"mark"`. Always strictly greater than the previous value.
  final int seq;

  /// Session ID reported by the firmware. Empty when not provided.
  final String sessionId;

  /// `mark_count` field from the event when reported (`null` for legacy
  /// firmwares that omit it).
  final int? markCount;

  /// Optional second-offset from session start.
  final int? offsetSeconds;

  /// `true` when the bookmark almost certainly came from the device button
  /// rather than an AT+MARK we just sent. The controller marks AT-driven
  /// bookmarks with `false` so the sheet does not double-toast.
  final bool fromDeviceButton;

  /// When the controller observed the event (App-side clock).
  final DateTime receivedAt;

  const DeviceBookmarkNotice({
    required this.seq,
    required this.sessionId,
    required this.markCount,
    required this.offsetSeconds,
    required this.fromDeviceButton,
    required this.receivedAt,
  });
}

/// True when [sessionId] and [Recording.devicePath] refer to the same firmware session root.
bool recordingMatchesFirmwareSession(Recording r, String? sessionId) {
  final sid = (sessionId ?? '').trim();
  if (sid.isEmpty) return false;
  final ourRoot = _normalizeRecordingSessionRoot(r.devicePath);
  final liveRoot = _normalizeRecordingSessionRoot(sid);
  return ourRoot.isNotEmpty && liveRoot.isNotEmpty && ourRoot == liveRoot;
}

class _RecordingClockSnapshot {
  const _RecordingClockSnapshot({
    required this.sessionId,
    required this.firmwareRecState,
    required this.startedAt,
    required this.offsetSeconds,
  });

  final String? sessionId;
  final String? firmwareRecState;
  final DateTime? startedAt;
  final int offsetSeconds;
}

class DeviceController extends Notifier<DeviceUiState>
    implements FirmwareController {
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  StreamSubscription<Map<String, dynamic>>? _jsonSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<int>? _batterySub;
  AtTransport? _at;
  String? _otaDevice;
  AtTransport? _upgradeLink;
  @override
  bool get upgrading => _otaDevice != null;

  ClipUploadControl? uploadControl(String deviceId) {
    final at = _at;
    if (upgrading ||
        at == null ||
        state.connection?.device.remoteId.toString() != deviceId) {
      return null;
    }
    return ClipUploadControl(at);
  }

  static String _readFirmware(Map<String, dynamic> response) {
    final nested = response['data'];
    final raw =
        response['firmware'] ?? (nested is Map ? nested['firmware'] : null);
    if (response['ok'] != true ||
        raw is! String ||
        !RegExp(r'^v?\d+\.\d+\.\d+([+-][\w.]+)?$').hasMatch(raw)) {
      throw const ClipControlException('version_missing');
    }
    return raw.replaceFirst(RegExp('^v'), '').split('+').first;
  }

  @override
  Future<String> beginFirmwareUpgrade(String deviceId, String target,
      {required Future<String?> Function() prompt}) async {
    final at = _at;
    if (upgrading ||
        at == null ||
        state.connection?.device.remoteId.toString() != deviceId) {
      throw const ClipControlException('disconnected');
    }
    _otaDevice = deviceId;
    try {
      final ready = await _prepareUpgrade(at, target,
          prompt: prompt,
          stillConnected: () =>
              !_disposed &&
              _at == at &&
              _otaDevice == deviceId &&
              state.connection?.device.remoteId.toString() == deviceId);
      if (ready.authorized) _upgradeLink = at;
      return ready.current;
    } catch (_) {
      _otaDevice = null;
      rethrow;
    }
  }

  @override
  Future<String> confirmFirmwareUpgrade(String deviceId, String target) async {
    if (_otaDevice != deviceId) {
      throw const ClipControlException('link_changed');
    }
    final before = state.connection;
    if (before != null && before.device.remoteId.toString() == deviceId) {
      await _tearDownBleWithoutClearingLastDevice(before);
    }
    final clock = Stopwatch()..start();
    while (!_disposed && clock.elapsed < const Duration(seconds: 120)) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (_disposed || _otaDevice != deviceId) break;
      try {
        // A new connection re-discovers GATT, including a 1.0 -> 1.1 change.
        if (!await connectById(deviceId)) continue;
        final at = _at;
        if (at == null ||
            state.connection?.device.remoteId.toString() != deviceId) {
          continue;
        }
        final actual = _readFirmware(await at.send('AT+VERSION'));
        if (actual != target) {
          // A pre-reboot reconnect is possible while the reset is still pending.
          final stale = state.connection;
          if (stale != null) await _tearDownBleWithoutClearingLastDevice(stale);
          continue;
        }
        final repo = await ref.read(deviceRepositoryProvider.future);
        await repo.updateFirmwareInfo(
            id: deviceId, firmwareVersion: actual, hasFirmwareUpdate: false);
        _forceBumpDeviceDbRevision();
        return actual;
      } catch (_) {
        // Bootloader copy and radio initialization may take several retries.
      }
    }
    throw const ClipControlException('version_unverified');
  }

  @override
  Future<void> endFirmwareUpgrade(String deviceId) async {
    if (_otaDevice != deviceId) return;
    final authorized = _upgradeLink;
    _upgradeLink = null;
    if (!_disposed && authorized != null && authorized == _at) {
      try {
        await ClipUploadControl(authorized).cancelUpgrade();
      } catch (_) {
        // After the first SMP write the device rejects other mutations.
        // Disconnect the original BLE link to revoke its permission.
        if (!_disposed && authorized == _at && state.connection != null) {
          try {
            await _tearDownBleWithoutClearingLastDevice(state.connection!);
          } catch (_) {
            // The device independently enforces the inactivity deadline.
          }
        }
      }
    }
    _otaDevice = null;
    if (!_disposed && state.connection == null) {
      unawaited(kickAutoReconnect(initialDelay: const Duration(seconds: 3)));
    } else if (!_disposed) {
      unawaited(syncConnectedDeviceInfo());
    }
  }

  bool _disposed = false;

  /// Background-pool BLE links (multi-device "keep alive" support, see
  /// [_BackgroundLink]). When the user switches the active device, the
  /// previous foreground link is demoted here instead of being torn down;
  /// switching back is then instant. Keyed by device remoteId string.
  final Map<String, _BackgroundLink> _backgrounds = <String, _BackgroundLink>{};

  /// Include paired links retained while the user selects another recorder.
  Map<String, SenseCraftVoiceConnection> get uploadLinks {
    final foreground = state.connection;
    return {
      for (final e in _backgrounds.entries) e.key: e.value.conn,
      if (foreground != null) foreground.device.remoteId.toString(): foreground,
    };
  }

  /// True iff [deviceId] is either the active foreground connection or sits
  /// in the background pool. Used by UI callers to detect "fast-switch"
  /// availability (no GATT round-trip needed).
  bool isLinked(String deviceId) {
    if (deviceId.isEmpty) return false;
    if (state.connection?.device.remoteId.toString() == deviceId) return true;
    return _backgrounds.containsKey(deviceId);
  }

  /// Track which device IDs we've already logged during the current scan,
  /// so we don't spam logs for the same device on every scan batch.
  final Set<String> _loggedScanDeviceIds = {};

  /// Incremented on each new scan subscription so stale [scanResults] replays
  /// from flutter_blue_plus cannot repopulate the UI after cancel / rescan.
  int _scanGeneration = 0;

  /// False until [SenseCraftVoiceClient.startScan] succeeds — blocks the
  /// immediate cached replay emitted when subscribing to [scanResults].
  bool _acceptScanResults = false;

  /// iOS can't remove a stale system bond. After `AT+PAIR=reset`, remember the
  /// device briefly and try one scan-based repair on the next failed connect.
  final Set<String> _iosStaleBondRepairTried = <String>{};

  DateTime? _recordingStartedAt;
  int _recordingStartOffsetSeconds = 0;
  String? _activeRecordingSessionId;
  String? _pauseCommandInFlightSessionId;

  /// Long session id for the current device recording (from AT+START),
  /// e.g. `20250227_120000`. This matches Python tools' session id.
  String? get activeRecordingSessionId => _activeRecordingSessionId;

  /// Best-effort App-side view of the active recording duration. Used by UI
  /// when iOS BLE delivers a GSTAT notify without a usable `duration` field.
  int? get activeRecordingDurationSeconds {
    final sid = (_activeRecordingSessionId ?? '').trim();
    if (sid.isEmpty) return null;
    final now = DateTime.now();
    var seconds = _recordingStartOffsetSeconds;
    final startedAt = _recordingStartedAt;
    if (startedAt != null && state.firmwareRecState == 'recording') {
      seconds += now.difference(startedAt).inSeconds;
    }
    if (seconds <= 0 && state.firmwareRecState != 'paused') {
      final sessionStart = _parseSessionTimestamp(sid);
      if (sessionStart != null) {
        final inferred = now.difference(sessionStart).inSeconds;
        if (inferred >= 0 && inferred <= 24 * 3600) {
          seconds = inferred;
        }
      }
    }
    return seconds.clamp(0, 24 * 3600).toInt();
  }

  String _iosPairingResetTombstoneKey(String deviceId) =>
      '$_kIosPairingResetTombstonePrefix$deviceId';

  Future<bool> _hasRecentIosPairingResetTombstone(String deviceId) async {
    if (!Platform.isIOS || deviceId.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ts = prefs.getInt(_iosPairingResetTombstoneKey(deviceId));
      if (ts == null) return false;
      final age = DateTime.now().difference(
        DateTime.fromMillisecondsSinceEpoch(ts),
      );
      if (age <= _kIosPairingResetTombstoneTtl) return true;
      await prefs.remove(_iosPairingResetTombstoneKey(deviceId));
    } catch (e, st) {
      AppLog.w('DeviceController: read iOS tombstone failed', e, st);
    }
    return false;
  }

  Future<void> _clearIosPairingResetTombstone(String deviceId) async {
    if (!Platform.isIOS || deviceId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_iosPairingResetTombstoneKey(deviceId));
      _iosStaleBondRepairTried.remove(deviceId);
    } catch (e, st) {
      AppLog.w('DeviceController: clear iOS tombstone failed', e, st);
    }
  }

  int _currentRecordingClockSeconds({String? sessionId, int? reportedSeconds}) {
    final reported = reportedSeconds ?? 0;
    if (reported > 0) return reported.clamp(0, 24 * 3600).toInt();

    final now = DateTime.now();
    var seconds = _recordingStartOffsetSeconds;
    final startedAt = _recordingStartedAt;
    if (startedAt != null) {
      seconds += now.difference(startedAt).inSeconds;
    }
    if (seconds <= 0) {
      final sessionStart =
          _parseSessionTimestamp(sessionId ?? _activeRecordingSessionId ?? '');
      if (sessionStart != null) {
        final inferred = now.difference(sessionStart).inSeconds;
        if (inferred >= 0 && inferred <= 24 * 3600) {
          seconds = inferred;
        }
      }
    }
    return seconds.clamp(0, 24 * 3600).toInt();
  }

  void _freezeRecordingClock({String? sessionId, int? reportedSeconds}) {
    _recordingStartOffsetSeconds = _currentRecordingClockSeconds(
      sessionId: sessionId,
      reportedSeconds: reportedSeconds,
    );
    _recordingStartedAt = null;
  }

  void _resumeRecordingClock({String? sessionId, int? reportedSeconds}) {
    _recordingStartOffsetSeconds = _currentRecordingClockSeconds(
      sessionId: sessionId,
      reportedSeconds: reportedSeconds,
    );
    _recordingStartedAt = DateTime.now();
  }

  _RecordingClockSnapshot? _beginOptimisticPauseClock() {
    final sid = (_activeRecordingSessionId ?? '').trim();
    final firmwareState = state.firmwareRecState;
    if (sid.isEmpty && firmwareState != 'recording') return null;

    final snapshot = _RecordingClockSnapshot(
      sessionId: sid.isEmpty ? null : sid,
      firmwareRecState: firmwareState,
      startedAt: _recordingStartedAt,
      offsetSeconds: _recordingStartOffsetSeconds,
    );
    _pauseCommandInFlightSessionId = sid.isEmpty ? null : sid;
    _freezeRecordingClock(sessionId: sid.isEmpty ? null : sid);
    _setFirmwareRecState('paused');
    return snapshot;
  }

  bool _pauseCommandMatchesSession(String? sessionId) {
    final pending = (_pauseCommandInFlightSessionId ?? '').trim();
    if (pending.isEmpty) return false;
    final sid = (sessionId ?? '').trim();
    return sid.isEmpty || sid == pending;
  }

  bool _ignoreStaleRecordingWhilePauseInFlight(
    String? sessionId,
    String source,
  ) {
    if (!_pauseCommandMatchesSession(sessionId)) return false;
    AppLog.d(
      'DeviceController: ignore stale RECORDING from $source while '
      'AT+PAUSE is in-flight (session=${sessionId ?? "(empty)"})',
    );
    return true;
  }

  void _clearPauseCommandInFlightIfMatched(String? sessionId) {
    if (_pauseCommandMatchesSession(sessionId)) {
      _pauseCommandInFlightSessionId = null;
    }
  }

  void _restoreOptimisticPauseClock(_RecordingClockSnapshot? snapshot) {
    if (snapshot == null) return;
    final snapSid = (snapshot.sessionId ?? '').trim();
    final currentSid = (_activeRecordingSessionId ?? '').trim();
    if (snapSid.isNotEmpty && currentSid.isNotEmpty && currentSid != snapSid) {
      return;
    }
    if (snapSid.isNotEmpty && !_pauseCommandMatchesSession(snapSid)) {
      return;
    }
    if (_pauseCommandMatchesSession(snapSid)) {
      _pauseCommandInFlightSessionId = null;
    }
    if (state.firmwareRecState != 'paused') return;
    _recordingStartedAt = snapshot.startedAt;
    _recordingStartOffsetSeconds = snapshot.offsetSeconds;
    _setFirmwareRecState(
        snapshot.firmwareRecState ?? (snapSid.isNotEmpty ? 'recording' : null));
  }

  String _deriveRecStateFromGstatMap(Map<String, dynamic> dataMap) {
    final rawState = (dataMap['state'] ?? '').toString().toUpperCase().trim();
    // Explicit session state wins when legacy GSTAT flags disagree.
    if (rawState == 'TRANSMITTING' ||
        rawState == 'TRANSFER' ||
        rawState == 'TRANSFERING' ||
        rawState == 'TRANSFERRING' ||
        rawState == 'WIFI_SYNC') {
      return 'transmitting';
    }
    if (rawState == 'RECORDING' || rawState == 'REC') return 'recording';
    if (rawState == 'PAUSED') return 'paused';
    final recordingFlag = _parseTriBool(dataMap['recording']);
    if (recordingFlag == true) return 'recording';
    if (recordingFlag == false) return 'idle';
    return 'idle';
  }

  /// Set when [startRecording] succeeds on the adopt path (firmware already recording); consumed by UI once.
  int? _adoptedRecordingDurationSecondsFromLastStart;

  /// Non-null once after an adopt-path [startRecording]; cleared on read.
  int? consumeAdoptedRecordingDurationFromLastStart() {
    final d = _adoptedRecordingDurationSecondsFromLastStart;
    _adoptedRecordingDurationSecondsFromLastStart = null;
    return d;
  }

  void _setFirmwareRecState(String? s) {
    if (_disposed) return;
    if (s == null) {
      state = state.copyWith(clearFirmwareRecState: true);
    } else {
      state = state.copyWith(firmwareRecState: s);
    }
  }

  /// Follow state changes from both AT controls and physical buttons.
  ///
  /// Per `py_test/docs/protocol.md` 7.1.1 and Appendix E.5, the device emits
  /// `{"event":"state", "state":"RECORDING|IDLE|PAUSED", "session":"...",
  /// "duration":N?}` on **both** AT-driven and physical-button-driven
  /// recording transitions. Some legacy builds still ship the older
  /// `{"event":"state_change","new":"RECORDING",...}` shape — we accept
  /// either to stay compatible during the firmware rollout.
  void _maybeApplyBleEventForFirmwareState(Map<String, dynamic> msg) {
    if (_disposed) return;
    final data = msg['data'];
    final dataMap =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final event =
        (msg['event'] ?? dataMap['event'] ?? '').toString().toLowerCase();
    if (event != 'state' && event != 'state_change') return;
    // Protocol spec uses `state`; legacy shipped `new`.
    final newState =
        (dataMap['state'] ?? msg['state'] ?? dataMap['new'] ?? msg['new'] ?? '')
            .toString()
            .toUpperCase()
            .trim();
    final derived = switch (newState) {
      'IDLE' => 'idle',
      'RECORDING' => 'recording',
      'REC' => 'recording',
      'PAUSED' => 'paused',
      'TRANSMITTING' ||
      'TRANSFER' ||
      'TRANSFERING' ||
      'TRANSFERRING' ||
      'WIFI_SYNC' =>
        'transmitting',
      _ => null,
    };
    if (derived == null) return;

    final sid = (dataMap['session'] ?? msg['session'] ?? '').toString().trim();
    final durationSec = _parseInt(dataMap['duration'] ?? msg['duration']) ?? 0;
    if (derived == 'recording' &&
        _ignoreStaleRecordingWhilePauseInFlight(sid, 'event:$event')) {
      return;
    }
    if (derived == 'paused' || derived == 'idle') {
      _clearPauseCommandInFlightIfMatched(sid);
    }

    // IMPORTANT: update [_activeRecordingSessionId] **before**
    // [_setFirmwareRecState]. [ref.listen] on [firmwareRecState] runs
    // synchronously when we assign [state]; the recording sheet tests
    // `activeRecordingSessionId.isEmpty && nextFr == 'idle'` to detect a
    // device-button STOP. If we published `idle` first, listeners still saw
    // the old non-empty session id and skipped leaving the recording UI.
    if (derived == 'idle') {
      // Device stopped recording (long press or AT+STOP we missed).
      final activeBefore = (_activeRecordingSessionId ?? '').trim();
      if (activeBefore.isNotEmpty && (sid.isEmpty || sid == activeBefore)) {
        AppLog.i(
          'DeviceController: cleared active session $activeBefore on '
          'event:"$event" → IDLE (duration=${durationSec}s)',
        );
        // This notification describes a recording on the Clip. An older
        // local recording can have the same ID after a device clock reset.
        _activeRecordingSessionId = null;
        _recordingStartedAt = null;
        _recordingStartOffsetSeconds = 0;
      }
      _setFirmwareRecState('idle');
      return;
    }

    if (derived == 'recording' && sid.isNotEmpty) {
      final activeBefore = (_activeRecordingSessionId ?? '').trim();
      if (activeBefore != sid) {
        _activeRecordingSessionId = sid;
        // Estimated start time: if firmware reports a non-zero duration
        // we are adopting an in-flight recording; subtract the elapsed
        // window so the App-side clock stays aligned.
        _recordingStartedAt = DateTime.now().subtract(
          Duration(seconds: durationSec.clamp(0, 24 * 3600)),
        );
        _recordingStartOffsetSeconds = 0;
        AppLog.i(
          'DeviceController: adopted device-side recording session '
          '$sid from event:"$event" (duration=${durationSec}s)',
        );
      } else if (state.firmwareRecState == 'paused' ||
          _recordingStartedAt == null) {
        _resumeRecordingClock(
          sessionId: sid,
          reportedSeconds: durationSec > 0 ? durationSec : null,
        );
      }
    }

    if (derived == 'paused') {
      if (sid.isNotEmpty && (_activeRecordingSessionId ?? '').trim().isEmpty) {
        _activeRecordingSessionId = sid;
      }
      _freezeRecordingClock(
        sessionId: sid.isNotEmpty ? sid : null,
        reportedSeconds: durationSec > 0 ? durationSec : null,
      );
    }

    _setFirmwareRecState(derived);
  }

  /// Apply a typed `event:"mark"` notification (protocol 7.1.2).
  ///
  /// Called for every bookmark — AT+MARK acks **and** physical short-press
  /// during recording (Appendix E.2). [fromDeviceButton] is set when the
  /// controller has no in-flight AT+MARK request (a heuristic: the App-side
  /// AT+MARK call always sees the ack inline via [AtTransport.send] so the
  /// notify generally arrives as well; UI uses [DeviceBookmarkNotice.seq] to
  /// detect new entries regardless).
  void _maybeApplyBleEventForBookmark(Map<String, dynamic> msg) {
    if (_disposed) return;
    final data = msg['data'];
    final dataMap =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final event =
        (msg['event'] ?? dataMap['event'] ?? '').toString().toLowerCase();
    if (event != 'mark' && event != 'bookmark') return;

    final sid = (dataMap['session'] ?? msg['session'] ?? '').toString().trim();
    final markCount = _parseInt(dataMap['mark_count'] ??
        msg['mark_count'] ??
        dataMap['count'] ??
        msg['count']);
    final offset = _parseInt(dataMap['offset'] ?? msg['offset']);
    final seq = ++_bookmarkEventSeq;
    final now = DateTime.now();

    final fromButton = !_appInitiatedMarkPending;
    if (_appInitiatedMarkPending) {
      // Consume the App-driven mark hint; subsequent marks default to
      // device-button source.
      _appInitiatedMarkPending = false;
    }

    AppLog.i(
      'DeviceController: bookmark event session=$sid count=$markCount '
      'offset=${offset}s fromButton=$fromButton',
    );

    state = state.copyWith(
      lastBookmark: DeviceBookmarkNotice(
        seq: seq,
        sessionId: sid,
        markCount: markCount,
        offsetSeconds: offset,
        fromDeviceButton: fromButton,
        receivedAt: now,
      ),
    );
  }

  /// Internal counter for bookmark events; bumps on every notify so listeners
  /// can detect new arrivals via reference (== seq) comparison even when
  /// `markCount` repeats / is omitted.
  int _bookmarkEventSeq = 0;

  /// Set by [markRecording] just before sending AT+MARK so the inbound
  /// notify is attributed to the App rather than the device button.
  bool _appInitiatedMarkPending = false;

  /// Broadcast bus for typed device events (button-driven start/stop, marks,
  /// battery_low, storage_low, error, …) parsed from the AT notify stream.
  ///
  /// Exposed for UI widgets that want to react to one specific event type
  /// without re-implementing the JSON parsing — see [DeviceEvent] subclasses
  /// in `package:sensecraft_voice/sensecraft_voice.dart`.
  Stream<DeviceEvent> get deviceEvents => _deviceEvents.stream;
  final StreamController<DeviceEvent> _deviceEvents =
      StreamController<DeviceEvent>.broadcast();

  /// Push a parsed [event] onto [deviceEvents]. Safe to call from anywhere
  /// (no-op when the controller is disposed).
  void _publishDeviceEvent(DeviceEvent event) {
    if (_disposed || _deviceEvents.isClosed) return;
    _deviceEvents.add(event);
  }

  /// Apply battery_low / storage_low / error events from `protocol.md` 7.1.3
  /// – 7.1.5. The controller stashes the data in [DeviceUiState.error] /
  /// [errorCode] so existing snackbar plumbing surfaces it, and re-emits the
  /// parsed [DeviceEvent] on [deviceEvents] for richer UI handlers.
  void _maybeApplyBleEventForBatteryStorageError(Map<String, dynamic> msg) {
    if (_disposed) return;
    final parsed = parseDeviceEvent(msg);
    if (parsed == null) return;

    // Always relay to listeners (typed). The first three handlers above
    // already mutate `state` for state/mark; this one only sets `state.error`
    // for the warning families. We still publish the recording state / mark
    // events here so subscribers don't need to consume two streams.
    _publishDeviceEvent(parsed);

    switch (parsed) {
      case DeviceBatteryLowEvent(:final level):
        AppLog.w(
          'DeviceController: battery_low notify (level=${level ?? '?'}%)',
        );
        state = state.copyWith(
          error: 'Device battery low (${level ?? '<10'}%)',
          errorCode: 'device_battery_low',
        );
        break;
      case DeviceStorageLowEvent(:final freeMb):
        AppLog.w(
          'DeviceController: storage_low notify (free=${freeMb ?? '?'}MB)',
        );
        state = state.copyWith(
          error: 'Device storage low (${freeMb ?? '<100'}MB free)',
          errorCode: 'device_storage_low',
        );
        break;
      case DeviceErrorEvent(:final code, :final message):
        AppLog.w('DeviceController: device error event '
            'code=${code ?? '?'} message="${message ?? ''}"');
        state = state.copyWith(
          error: message ?? 'Device error ${code ?? ''}'.trim(),
          errorCode: 'device_error_${code ?? 'unknown'}',
        );
        break;
      case DeviceConnectedEvent():
      case DeviceDisconnectedEvent():
      case DeviceRecordingStateEvent():
      case DeviceBookmarkEvent():
      case DeviceUnknownEvent():
        // Non-warning events: nothing extra here. Recording state / marks
        // are mutated by their dedicated handlers above; connected /
        // disconnected events are informational.
        break;
    }
  }

  /// GSTAT-shaped JSON on the notify stream (reply to AT+GSTAT or same payload from firmware).
  void _maybeApplyGstatNotifyToFirmwareState(Map<String, dynamic> msg) {
    if (_disposed) return;
    if (!AtTransport.looksLikeGstatOkReply(msg)) return;
    final data = msg['data'];
    if (data is! Map) return;
    final dataMap = Map<String, dynamic>.from(data);
    final derived = _deriveRecStateFromGstatMap(dataMap);
    final sid =
        (dataMap['session_id'] ?? dataMap['session'] ?? '').toString().trim();
    if (derived == 'recording' &&
        _ignoreStaleRecordingWhilePauseInFlight(sid, 'GSTAT notify')) {
      return;
    }
    if (derived == 'paused' || derived == 'idle') {
      _clearPauseCommandInFlightIfMatched(sid);
    }
    _adoptForegroundRecordingFromGstatMap(dataMap);

    final durationSec =
        _parseInt(dataMap['duration']) ?? _parseInt(dataMap['duration_s']);
    final stateEvent = switch (derived) {
      'recording' => DeviceRecordingState.recording,
      'paused' => DeviceRecordingState.paused,
      'idle' => DeviceRecordingState.idle,
      'transmitting' => DeviceRecordingState.transmitting,
      _ => DeviceRecordingState.unknown,
    };
    if (stateEvent != DeviceRecordingState.unknown) {
      _publishDeviceEvent(DeviceRecordingStateEvent(
        state: stateEvent,
        sessionId: sid.isEmpty ? null : sid,
        durationSeconds: durationSec,
        mode: null,
        raw: msg,
      ));
    }
  }

  /// Restore the foreground recording clock after connect or promotion.
  void _adoptForegroundRecordingFromGstatMap(Map<String, dynamic> dataMap) {
    if (_disposed) return;
    final derived = _deriveRecStateFromGstatMap(dataMap);
    final sid =
        (dataMap['session_id'] ?? dataMap['session'] ?? '').toString().trim();
    final durationSec =
        _parseInt(dataMap['duration']) ?? _parseInt(dataMap['duration_s']) ?? 0;

    if ((derived == 'recording' || derived == 'paused') && sid.isNotEmpty) {
      final active = (_activeRecordingSessionId ?? '').trim();
      if (active.isEmpty || active == sid) {
        _activeRecordingSessionId = sid;
        if (durationSec > 0) {
          _recordingStartOffsetSeconds =
              durationSec.clamp(0, 24 * 3600).toInt();
          _recordingStartedAt = derived == 'paused' ? null : DateTime.now();
        } else if (derived == 'paused') {
          _freezeRecordingClock(sessionId: sid);
        } else {
          _recordingStartedAt ??= DateTime.now();
        }
        AppLog.i(
          'DeviceController: synced active session=$sid from GSTAT '
          '(state=$derived, duration=${durationSec}s)',
        );
      }
    }

    _setFirmwareRecState(derived);

    if ((derived == 'recording' || derived == 'paused') && sid.isNotEmpty) {
      bumpRecordingsLists(ref);
    }
  }

  /// Hardware STOP (or STOP notify arriving outside [AtTransport.send]): clear session so UI can exit recording.
  void _maybeApplyUnsolicitedStopAck(Map<String, dynamic> msg) {
    if (_disposed) return;
    final active = (_activeRecordingSessionId ?? '').trim();
    if (active.isEmpty) return;
    if (!_looksLikeConcreteStopSuccess(msg)) return;
    final data = msg['data'];
    final dataMap =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final sid = (dataMap['session'] ?? msg['session'] ?? '').toString().trim();
    if (sid.isNotEmpty && sid != active) return;
    AppLog.i(
        'DeviceController: unsolicited STOP-shaped notify, clearing active session');
    _activeRecordingSessionId = null;
    _recordingStartedAt = null;
    _recordingStartOffsetSeconds = 0;
    _setFirmwareRecState('idle');
  }

  bool _looksLikeConcreteStopSuccess(Map<String, dynamic> msg) {
    if (msg['ok'] != true) return false;
    final data = msg['data'];
    final dataMap =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final cmd =
        (msg['cmd'] ?? dataMap['cmd'] ?? '').toString().trim().toUpperCase();
    if (cmd == 'STOP') return true;
    if (dataMap.containsKey('frames') ||
        dataMap.containsKey('file_count') ||
        dataMap.containsKey('total_size')) {
      return true;
    }

    return false;
  }

  /// Prevents duplicate concurrent reconnects (recording sheet and controller disconnect callback may fire together).
  bool _reconnectInProgress = false;

  /// Shared in-flight reconnect; concurrent callers await this instead of failing early.
  Future<bool>? _ongoingReconnect;

  /// While non-null, suppress auto-reconnect for this device (unbind / pair reset).
  String? _unbindInProgressFor;

  /// Last successful connection time, for auto-reconnect in the "recently connected" case (also when idle, not only during recording/transfer).
  DateTime? _lastConnectedAt;

  /// Per-device last successful `AT+TIME=`; used to throttle idle re-syncs.
  final Map<String, DateTime> _lastDeviceTimeSyncAt = {};

  /// Last time the user opened device details (foreground connected device).
  DateTime? _lastDeviceDetailsVisitAt;

  /// Earliest next eligibility check for [maybeSyncDeviceTimeWhenIdle]
  /// (does not mean sync every 30 min — actual sync still requires ≥1 h idle).
  DateTime _nextIdleTimeSyncCheckAt = DateTime.fromMillisecondsSinceEpoch(0);

  static const Duration _kDeviceTimeSyncMinInterval = Duration(hours: 1);
  static const Duration _kIdleTimeSyncCheckInterval = Duration(minutes: 30);

  /// Debounce: avoid bumping deviceDbRevision too often in short time, which would cause device detail page etc. to refresh excessively.
  Timer? _bumpRevisionTimer;
  static const _bumpRevisionDebounce = Duration(milliseconds: 300);

  /// How often the multi-device background pool pings dormant peers with
  /// AT+GSTAT to keep the BLE link warm. See [_BackgroundLink.keepaliveTimer].
  /// Tuned to be short enough that Android doesn't let the radio go idle, long
  /// enough to be effectively free in terms of battery / airtime.
  static const Duration _kBackgroundKeepaliveInterval = Duration(seconds: 12);

  /// Per-ping timeout. Must comfortably exceed a healthy AT round-trip
  /// (~30-150ms in practice) but stay well under the keepalive interval so a
  /// slow ping doesn't bleed into the next one.
  static const Duration _kBackgroundKeepaliveTimeout = Duration(seconds: 3);

  /// Consecutive keepalive failures tolerated before we evict the background
  /// link. 3 means we give the peer ~36 s to come back before declaring it
  /// dead — generous enough to tolerate transient RF dropouts while still
  /// preventing the dropdown from showing stale "online" devices.
  static const int _kBackgroundKeepaliveMaxFailures = 3;

  Future<Map<String, dynamic>> _sendAtWithDisconnect(
    SenseCraftVoiceConnection conn,
    AtTransport at,
    String cmd, {
    required Duration timeout,
    bool disconnectMeansSuccess = false,
  }) async {
    final disconnectFuture = conn.device.connectionState
        .where((s) => s == BluetoothConnectionState.disconnected)
        .first;
    final winner = await Future.any([
      at.send(cmd, timeout: timeout).then((r) => ('send', r)),
      disconnectFuture.then((_) => ('disconnect', null)),
    ]);
    if (winner.$1 == 'disconnect') {
      if (disconnectMeansSuccess) {
        return const {'ok': true, 'rebooting': true};
      }
      throw StateError('device disconnected');
    }
    return winner.$2 as Map<String, dynamic>;
  }

  /// After GATT connects, confirm the Clip AT channel works before reporting success to UI / starting resume.
  /// Avoids false "connected" when the stack reports linked but writes/notifies are not ready yet.
  Future<bool> _verifyAtLinkReady() async {
    final at = _at;
    if (at == null) return false;
    try {
      final resp =
          await at.send('AT+GSTAT', timeout: const Duration(seconds: 4));
      final ok = resp['ok'] == true;
      if (!ok) {
        AppLog.w('_verifyAtLinkReady: AT+GSTAT ok=false');
      }
      return ok;
    } catch (e, st) {
      AppLog.w('_verifyAtLinkReady: ping failed', e, st);
      return false;
    }
  }

  /// GATT can come up before AT notify/write is ready; retry briefly before declaring failure.
  Future<bool> _verifyAtLinkReadyWithRetry({
    int attempts = 3,
    Duration gap = const Duration(milliseconds: 450),
  }) async {
    for (var i = 0; i < attempts; i++) {
      if (_disposed) return false;
      if (await _verifyAtLinkReady()) return true;
      if (i < attempts - 1) {
        await Future<void>.delayed(gap);
      }
    }
    return false;
  }

  void _markReconnectOutcome(bool success) {
    if (_disposed) return;
    state = state.copyWith(
      reconnectStatus: success ? 'success' : 'failed',
      error: success ? null : state.error,
      clearErrorCode: success,
    );
    Future<void>.delayed(const Duration(seconds: 3), () {
      if (!_disposed && state.reconnectStatus != 'reconnecting') {
        state = state.copyWith(reconnectStatus: 'idle');
      }
    });
  }

  /// Snapshot the keys of [_backgrounds] into [DeviceUiState.backgroundConnectedIds]
  /// so UI consumers (e.g. [DeviceSelectorDropdown]) refresh.
  void _publishBackgroundIds() {
    if (_disposed) return;
    state = state.copyWith(
      backgroundConnectedIds:
          Set<String>.unmodifiable(_backgrounds.keys.toSet()),
    );
  }

  /// Active-device caches that only make sense for the currently-foreground
  /// connection. Cleared on demote so the next promote starts fresh.
  void _resetActiveDeviceCachesForSwitch() {
    _recordingStartedAt = null;
    _recordingStartOffsetSeconds = 0;
    _activeRecordingSessionId = null;
    _adoptedRecordingDurationSecondsFromLastStart = null;
  }

  /// Start the per-link keepalive timer for [link]. Safe to call multiple
  /// times — any previous timer on [link] is cancelled first.
  ///
  /// Each tick fires an AT+GSTAT against the dormant peer; on success the
  /// failure counter resets, on failure we increment and (after
  /// [_kBackgroundKeepaliveMaxFailures]) evict the link so the dropdown stops
  /// claiming it's online.
  void _startBackgroundKeepalive(_BackgroundLink link) {
    link.keepaliveTimer?.cancel();
    final deviceId = link.deviceId;
    link.keepaliveTimer =
        Timer.periodic(_kBackgroundKeepaliveInterval, (_) async {
      if (_disposed) return;
      // Re-fetch from the map every tick: the link object we captured may
      // have been promoted / evicted between ticks; we must not keep pinging
      // a foreground (active) device through its background AtTransport (the
      // foreground path owns send semantics now).
      final current = _backgrounds[deviceId];
      if (current == null || !identical(current, link)) {
        link.keepaliveTimer?.cancel();
        link.keepaliveTimer = null;
        return;
      }
      try {
        await link.at.send(
          'AT+GSTAT',
          timeout: _kBackgroundKeepaliveTimeout,
        );
        if (link.consecutiveKeepaliveFailures != 0) {
          AppLog.i(
              'DeviceController: background keepalive recovered for $deviceId');
        }
        link.consecutiveKeepaliveFailures = 0;
      } catch (e) {
        link.consecutiveKeepaliveFailures++;
        AppLog.w('DeviceController: background keepalive failed for $deviceId '
            '(consecutive=${link.consecutiveKeepaliveFailures}/$_kBackgroundKeepaliveMaxFailures): $e');
        if (link.consecutiveKeepaliveFailures >=
            _kBackgroundKeepaliveMaxFailures) {
          await _evictBackgroundLink(deviceId,
              reason:
                  'keepalive failed $_kBackgroundKeepaliveMaxFailures times');
        }
      }
    });
  }

  /// Drop a background-pool entry, cancel all of its subscriptions / timer,
  /// mark the device offline and tear down the underlying GATT connection.
  /// No-op when [deviceId] is not in the pool.
  ///
  /// Used by both the keepalive failure path and the GATT-drop watcher set
  /// up in [_demoteCurrentToBackground].
  Future<void> _evictBackgroundLink(String deviceId,
      {required String reason}) async {
    final link = _backgrounds.remove(deviceId);
    if (link == null) return;
    AppLog.w('DeviceController: evicting background link $deviceId ($reason)');
    link.keepaliveTimer?.cancel();
    link.keepaliveTimer = null;
    _publishBackgroundIds();

    // STEP 2 — Cancel sub *before* DB flip so a late-arriving battery notify
    // (handler runs `updateStatus(isOnline: true)`) cannot race us. The
    // handler also has a stale-link guard, but cancelling first removes the
    // window entirely.
    try {
      await link.connSub?.cancel();
    } catch (_) {}
    try {
      await link.batterySub?.cancel();
    } catch (_) {}

    // STEP 3 — Persist offline + force-bump so the device list provider
    // (debounced bump can be starved by another device's frequent notifies).
    try {
      final repo = await ref.read(deviceRepositoryProvider.future);
      await repo.updateStatus(id: deviceId, isOnline: false);
    } catch (_) {}
    _forceBumpDeviceDbRevision();

    // STEP 4 — Slow GATT teardown. UI already shows offline.
    try {
      await ref.read(bleClientProvider).disconnect(link.conn);
    } catch (_) {}
  }

  /// Demote the current foreground connection to the background pool.
  ///
  /// Keeps the GATT link alive (battery notify and disconnect detection stay
  /// subscribed) so the user can switch back instantly.
  ///
  /// Returns true if a connection was actually demoted; false when there was
  /// nothing to demote.
  Future<bool> _demoteCurrentToBackground() async {
    final conn = state.connection;
    if (conn == null) return false;
    final deviceId = conn.device.remoteId.toString();
    await _jsonSub?.cancel();
    _jsonSub = null;
    await _connSub?.cancel();
    _connSub = null;
    final preservedBatterySub = _batterySub;
    _batterySub = null;
    final preservedAt = _at;
    _at = null;
    _resetActiveDeviceCachesForSwitch();

    // Background-variant disconnect watcher: if the OS drops the link, just
    // evict from the pool and mark the row offline. No reconnect kick — the
    // user will see "offline" in the dropdown and can re-tap to reconnect.
    final bgConnSub = conn.device.connectionState.listen((s) async {
      if (s != BluetoothConnectionState.disconnected) return;
      if (!_backgrounds.containsKey(deviceId)) return;
      await _evictBackgroundLink(deviceId, reason: 'GATT disconnected');
    });

    if (preservedAt == null) {
      // Should never happen — having `state.connection` without `_at` means
      // _applyConnection didn't finish. Bail out of the demote so we don't
      // leave an unusable link in the pool.
      AppLog.w(
          '_demoteCurrentToBackground: no AtTransport for $deviceId, aborting demote and fully disconnecting');
      await bgConnSub.cancel();
      try {
        await preservedBatterySub?.cancel();
      } catch (_) {}
      try {
        await ref.read(bleClientProvider).disconnect(conn);
      } catch (_) {}
      return false;
    }
    final link = _BackgroundLink(
      conn: conn,
      at: preservedAt,
      connSub: bgConnSub,
      batterySub: preservedBatterySub,
    );
    _backgrounds[deviceId] = link;
    _startBackgroundKeepalive(link);

    // Drop the foreground reference. lastConnectedDeviceId is intentionally
    // preserved here — the next `_applyConnection` will overwrite it with the
    // promoted device's id.
    state = state.copyWith(
      clearConnection: true,
      lastResponse: null,
      mtu: 23,
      clearFirmwareRecState: true,
    );
    _publishBackgroundIds();
    return true;
  }

  /// Promote a background-pool link back to the foreground.
  ///
  /// Re-initializes AT transport / JSON listener / battery handler / active
  /// connSub by reusing the shared [_applyConnection] path. Returns true if
  /// the device was found in the pool and successfully wired up (AT ping
  /// included). Returns false when the device wasn't in the pool, or when
  /// the AT verify failed (in which case the link is fully torn down so the
  /// caller can fall back to a fresh connect).
  Future<bool> _promoteFromBackground(String deviceId,
      {String? displayName}) async {
    final link = _backgrounds.remove(deviceId);
    if (link == null) return false;
    AppLog.i(
        'DeviceController._promoteFromBackground: $deviceId (pool size now ${_backgrounds.length})');

    // Stop the background keepalive timer immediately so it doesn't race the
    // foreground caller's first AT command through the same AtTransport's
    // serial queue.
    link.keepaliveTimer?.cancel();
    link.keepaliveTimer = null;

    // Cancel only the background-variant connSub (its closure does pool
    // eviction). DO NOT cancel `link.batterySub` — that subscription is on a
    // single-subscription stream (`conn.batteryLevelStream`); cancelling
    // would close the underlying controller and subsequent re-`listen()`
    // would crash. Transfer ownership directly into `_batterySub`.
    try {
      await link.connSub?.cancel();
    } catch (_) {}
    _publishBackgroundIds();

    // PRE-FLIGHT health check on `link.at` *before* we flip `state.connection`
    // to this device. The 12 s keepalive can miss windows where the Android
    // BT stack silently freezes a backgrounded GATT link without firing
    // `onConnectionStateChange` (seen in the wild: AT+GSTAT promote times out
    // at 4 s, then `AT+VERSION` from `syncConnectedDeviceInfo` racks up
    // another 5 s, then GATT teardown ~5 s — the user sees a "connected"
    // header for 14+ s while every command fails). Doing the verify here,
    // before `_applyConnection`, keeps the UI honest: either we promote
    // successfully and the link is genuinely usable, or we discard the stale
    // link and the caller falls through to a fresh GATT connect.
    bool linkHealthy;
    try {
      final pong =
          await link.at.send('AT+GSTAT', timeout: const Duration(seconds: 2));
      linkHealthy = pong['ok'] == true;
    } catch (e, st) {
      AppLog.w(
          'DeviceController._promoteFromBackground: pre-flight AT+GSTAT failed',
          e,
          st);
      linkHealthy = false;
    }

    if (!linkHealthy) {
      AppLog.w(
          'DeviceController._promoteFromBackground: $deviceId link is stale, discarding (fresh connect required)');
      // Mark offline immediately so dropdown / details reflect it; the slow
      // GATT close that follows happens in the background.
      try {
        final repo = await ref.read(deviceRepositoryProvider.future);
        await repo.updateStatus(id: deviceId, isOnline: false);
      } catch (_) {}
      _forceBumpDeviceDbRevision();
      try {
        await link.batterySub?.cancel();
      } catch (_) {}
      try {
        await ref.read(bleClientProvider).disconnect(link.conn);
      } catch (_) {}
      return false;
    }

    // Reuse the previously-established transport + battery subscription so we
    // never touch the single-subscription notify streams a second time.
    _at = link.at;
    _batterySub = link.batterySub;

    state =
        state.copyWith(error: null, clearErrorCode: true, lastResponse: null);
    await _applyConnection(link.conn,
        deviceNameOverride: displayName, reuseExisting: true);
    return true;
  }

  /// Drop a specific device's link — works for both the active foreground
  /// connection and any background-pool entry. Used by the unbind flow so
  /// "remove this paired device" cleanly tears down whichever pool it lives
  /// in.
  Future<void> disconnectDevice(String deviceId) async {
    if (deviceId.isEmpty) return;
    final activeId = state.connection?.device.remoteId.toString();
    if (activeId == deviceId) {
      await disconnect();
      return;
    }
    if (!_backgrounds.containsKey(deviceId)) return;
    await _evictBackgroundLink(deviceId, reason: 'user disconnect');
  }

  /// Tear down BLE without clearing [lastConnectedDeviceId] (auto-reconnect may retry).
  Future<void> _tearDownBleWithoutClearingLastDevice(
      SenseCraftVoiceConnection conn) async {
    await _connSub?.cancel();
    _connSub = null;
    await _jsonSub?.cancel();
    _jsonSub = null;
    await _batterySub?.cancel();
    _batterySub = null;
    _at = null;

    final id = conn.device.remoteId.toString();
    try {
      final repo = await ref.read(deviceRepositoryProvider.future);
      await repo.updateStatus(id: id, isOnline: false);
      _bumpDeviceDbRevision();
    } catch (_) {}
    try {
      await ref.read(bleClientProvider).disconnect(conn);
    } catch (_) {}
    if (!_disposed &&
        state.connection?.device.remoteId == conn.device.remoteId) {
      state = state.copyWith(
        clearConnection: true,
        lastResponse: null,
        mtu: 23,
        clearFirmwareRecState: true,
      );
    }
  }

  @override
  DeviceUiState build() {
    // [DeviceRepository] marks every device offline on init. If BLE reconnect
    // wins that race, restore online for the live link so UI matches reality.
    ref.listen<AsyncValue<DeviceRepository>>(
      deviceRepositoryProvider,
      (_, next) {
        next.whenData((_) => unawaited(_persistConnectedOnline()));
      },
      fireImmediately: true,
    );
    final client = ref.read(bleClientProvider);
    _adapterSub?.cancel();
    _adapterSub = client.adapterState.listen((adapterState) {
      if (_disposed) return;
      if (isBluetoothAdapterDisabled(adapterState)) {
        unawaited(_handleBluetoothAdapterOff(adapterState));
      } else {
        state = state.copyWith(adapterState: adapterState);
      }
    });

    ref.onDispose(() async {
      _disposed = true;
      _bumpRevisionTimer?.cancel();
      _bumpRevisionTimer = null;
      await _adapterSub?.cancel();
      await _scanSub?.cancel();
      await _jsonSub?.cancel();
      await _connSub?.cancel();
      await _batterySub?.cancel();
      if (!_deviceEvents.isClosed) {
        await _deviceEvents.close();
      }
      final conn = state.connection;
      if (conn != null) {
        try {
          await ref.read(bleClientProvider).disconnect(conn);
        } catch (_) {}
      }
      // Tear down every background-pool link too — otherwise the GATT
      // connections would survive a controller dispose (e.g. hot-restart in
      // dev or provider invalidation) and the OS would refuse a fresh connect
      // the next time the user opens the device sheet.
      final pool = List<_BackgroundLink>.from(_backgrounds.values);
      _backgrounds.clear();
      for (final link in pool) {
        link.keepaliveTimer?.cancel();
        link.keepaliveTimer = null;
        try {
          await link.connSub?.cancel();
        } catch (_) {}
        try {
          await link.batterySub?.cancel();
        } catch (_) {}
        try {
          await ref.read(bleClientProvider).disconnect(link.conn);
        } catch (_) {}
      }
    });
    return DeviceUiState.initial();
  }

  void _bumpDeviceDbRevision() {
    _bumpRevisionTimer?.cancel();
    _bumpRevisionTimer = Timer(_bumpRevisionDebounce, () {
      _bumpRevisionTimer = null;
      if (_disposed) return;
      final n = ref.read(deviceDbRevisionProvider.notifier);
      n.state = n.state + 1;
    });
  }

  /// Same as [_bumpDeviceDbRevision] but bypasses the 300 ms debounce.
  ///
  /// Use on user-initiated disconnect / background-pool eviction so the
  /// device dropdown's `isOnline` flag flips to false on the very next
  /// frame instead of waiting for the next debounced bump (which can be
  /// indefinitely delayed by frequent battery notifies from *another*
  /// device — every notify resets the debounce timer).
  void _forceBumpDeviceDbRevision() {
    _bumpRevisionTimer?.cancel();
    _bumpRevisionTimer = null;
    if (_disposed) return;
    final n = ref.read(deviceDbRevisionProvider.notifier);
    n.state = n.state + 1;
  }

  Future<BluetoothAdapterState> _fetchAdapterState() async {
    return ref.read(bleClientProvider).getCurrentAdapterState();
  }

  Future<void> stopScan() async {
    await _stopScanInternal();
    if (!_disposed && _scanSub == null && state.isScanning) {
      state = state.copyWith(isScanning: false);
    }
  }

  Future<void> _stopScanInternal() async {
    _scanGeneration++;
    _acceptScanResults = false;
    await _scanSub?.cancel();
    _scanSub = null;
    try {
      await ref.read(bleClientProvider).stopScan();
    } catch (_) {}
  }

  Future<void> _handleBluetoothAdapterOff(
    BluetoothAdapterState adapterState,
  ) async {
    if (_disposed) return;
    AppLog.i(
      'DeviceController: Bluetooth adapter disabled ($adapterState) — clearing scan state',
    );
    await _stopScanInternal();
    _loggedScanDeviceIds.clear();
    state = state.copyWith(
      adapterState: adapterState,
      results: const [],
      isScanning: false,
      clearErrorCode: true,
    );
  }

  /// User tapped "Rescan" — always tear down the previous scan and ignore
  /// flutter_blue_plus cached [scanResults] before starting again.
  Future<void> rescan() async {
    if (_disposed) return;
    await _stopScanInternal();
    _loggedScanDeviceIds.clear();
    state = state.copyWith(isScanning: false, results: const []);
    await startScan();
  }

  Future<void> startScan({
    Duration timeout = const Duration(seconds: 12),
    bool forReconnect = false,
  }) async {
    if (state.isScanning) {
      AppLog.d('DeviceController.startScan: already scanning, skip duplicate');
      return;
    }
    final client = ref.read(bleClientProvider);
    final adapter = await _fetchAdapterState();
    if (isBluetoothAdapterDisabled(adapter)) {
      AppLog.i('DeviceController.startScan: Bluetooth adapter disabled');
      await _stopScanInternal();
      _loggedScanDeviceIds.clear();
      state = state.copyWith(
        adapterState: adapter,
        isScanning: false,
        results: const [],
      );
      return;
    }

    await _stopScanInternal();
    _loggedScanDeviceIds.clear();
    final scanGen = ++_scanGeneration;
    _acceptScanResults = false;

    state = state.copyWith(
      adapterState: adapter,
      isScanning: true,
      results: const [],
      error: null,
    );

    AppLog.i('DeviceController.startScan: subscribing to scanResults');
    _scanSub = client.scanResults.listen((results) {
      if (_disposed || scanGen != _scanGeneration || !_acceptScanResults) {
        return;
      }
      if (isBluetoothAdapterDisabled(state.adapterState)) {
        return;
      }
      AppLog.i(
          'DeviceController.startScan: received scan batch count=${results.length}');
      // Keep unique by remoteId
      final map = <String, ScanResult>{};
      for (final r in results) {
        final id = r.device.remoteId.toString();

        final platformName = r.device.platformName.trim();
        final advName = r.advertisementData.advName.trim();
        final effectiveName = platformName.isNotEmpty ? platformName : advName;
        final isClipName = effectiveName.toLowerCase().contains('clip');

        // Log sparingly for target devices: same device only once per scan cycle.
        // Note: this only controls which logs are printed, not filtering UI / result list,
        // so we don't hide devices that appear "not found" when name changes.
        if (isClipName && !_loggedScanDeviceIds.contains(id)) {
          _loggedScanDeviceIds.add(id);
          AppLog.i(
            'BLE scan result (Clip): id=${r.device.remoteId} '
            'platformName="$platformName" advName="$advName" '
            'effectiveName="$effectiveName" rssi=${r.rssi}',
          );
        }

        // Always put scanned devices in the list so we can reconnect by saved deviceId even when name is not "Clip".
        map[id] = r;
      }
      state = state.copyWith(results: map.values.toList());
    });

    try {
      AppLog.i(
          'DeviceController.startScan: startScan timeout=${timeout.inSeconds}s forReconnect=$forReconnect');
      await client.startScan(timeout: timeout, filterByService: false);
      if (_disposed || scanGen != _scanGeneration) return;
      _acceptScanResults = true;
    } catch (e) {
      AppLog.e('DeviceController.startScan error', e as Object?);
      _acceptScanResults = false;
      state = state.copyWith(
        error: e.toString(),
        isScanning: false,
        results: const [],
      );
      return;
    }

    // scan auto-stops by timeout; reflect state after a short delay
    Future.delayed(timeout + const Duration(seconds: 1), () {
      if (_disposed || scanGen != _scanGeneration) return;
      state = state.copyWith(isScanning: false);
    });
  }

  /// Apply connection state after connect (from scan or direct connect). Shared by connect() and reconnect direct-connect path.
  ///
  /// When [reuseExisting] is true (promote-from-background path), the caller
  /// has already populated [_at] and [_batterySub] with the existing
  /// background-pool instances. We skip recreating those — see
  /// `_BackgroundLink` docs for why a fresh subscribe on the same notify
  /// characteristics would crash with "Stream has already been listened to.".
  Future<void> _applyConnection(SenseCraftVoiceConnection conn,
      {String? deviceNameOverride, bool reuseExisting = false}) async {
    AppLog.i(
        'DeviceController: applying connection id=${conn.device.remoteId} name=${conn.device.platformName} reuseExisting=$reuseExisting');
    // Publish the AT transport and connection together. A dashboard may
    // ask for status immediately when the connection changes, before the
    // asynchronous database update below completes.
    final at = conn.createAtTransport();
    _at = at;
    _lastConnectedAt = DateTime.now();
    state = state.copyWith(
      connection: conn,
      mtu: conn.mtu.mtu,
      lastConnectedDeviceId: conn.device.remoteId.toString(),
      error: null,
      clearErrorCode: true,
    );
    final deviceRepo = await ref.read(deviceRepositoryProvider.future);
    final deviceId = conn.device.remoteId.toString();
    final deviceName = (deviceNameOverride ?? conn.device.platformName).trim();
    final model = deviceName.isNotEmpty ? deviceName : 'SenseCraft Voice Lav';

    // Check if device exists
    final existing = await deviceRepo.getById(deviceId);
    final now = DateTime.now();
    if (existing != null) {
      await deviceRepo.updateStatus(
        id: deviceId,
        isOnline: true,
        batteryPercent: null,
      );
    } else {
      await deviceRepo.upsert(Device(
        id: deviceId,
        setupPending: ClipAccount.enabled,
        name: model,
        model: model,
        batteryPercent: null,
        isOnline: true,
        lastSeen: now,
        createdAt: now,
        updatedAt: now,
      ));
    }
    _bumpDeviceDbRevision();

    await _jsonSub?.cancel();
    _jsonSub = at.jsonMessages.listen((msg) {
      final text = jsonEncode(msg);
      _maybeApplyBleEventForFirmwareState(msg);
      _maybeApplyBleEventForBookmark(msg);
      _maybeApplyBleEventForBatteryStorageError(msg);
      _maybeApplyGstatNotifyToFirmwareState(msg);
      _maybeApplyUnsolicitedStopAck(msg);
      state = state.copyWith(lastResponse: text, mtu: conn.mtu.mtu);
    });
    if (!reuseExisting) {
      await _batterySub?.cancel();
      final batteryStream = conn.batteryLevelStream;
      if (batteryStream != null) {
        _batterySub = batteryStream.listen((percent) async {
          // Stale-link guard: this same closure is preserved on demote (its
          // subscription is transferred to a [_BackgroundLink]), so it keeps
          // firing for as long as the GATT link is alive — INCLUDING the brief
          // window after the user has explicitly disconnected this device or
          // we've evicted the background link, but before the OS has finished
          // closing GATT. Without this guard the handler races our cleanup
          // and re-writes `isOnline: true`, leaving the dropdown showing the
          // device as online for several seconds after disconnect (see
          // [DeviceController.disconnect] / [_evictBackgroundLink]).
          final id = conn.device.remoteId.toString();
          final stillForeground =
              state.connection?.device.remoteId.toString() == id;
          final stillBackground = _backgrounds.containsKey(id);
          if (!stillForeground && !stillBackground) return;
          try {
            final repo = await ref.read(deviceRepositoryProvider.future);
            await repo.updateStatus(
              id: id,
              isOnline: true,
              batteryPercent: percent,
            );
            _bumpDeviceDbRevision();
          } catch (_) {}
        });
      }
    }
    await _connSub?.cancel();
    _connSub = conn.device.connectionState.listen((s) async {
      AppLog.i(
          'DeviceController: connectionState for ${conn.device.remoteId} changed to $s');
      if (s == BluetoothConnectionState.disconnected) {
        final current = state.connection;
        if (current != null &&
            current.device.remoteId == conn.device.remoteId) {
          AppLog.w(
              'DeviceController: GATT disconnected for ${current.device.remoteId} - refresh state on reconnect after reconnect');
          final discDeviceId = current.device.remoteId.toString();
          final hadRecording = _activeRecordingSessionId != null;
          final recentlyConnected = _lastConnectedAt != null &&
              DateTime.now().difference(_lastConnectedAt!) <
                  const Duration(seconds: 90);
          final unbinding = _unbindInProgressFor == discDeviceId;
          final willReconnect = !unbinding &&
              !upgrading &&
              (hadRecording || recentlyConnected) &&
              state.lastConnectedDeviceId != null &&
              !_disposed;
          AppLog.i(
            'DeviceController: willReconnect=$willReconnect unbinding=$unbinding '
            '(hadRecording=$hadRecording recentlyConnected=$recentlyConnected)',
          );

          // STEP 1 — Synchronous UI sync first so the dropdown / details
          // page flip to "offline" on the very next frame. Wi-Fi Fast Sync
          // cleanup below relies on `state.connection == null` being visible
          // immediately (see comment further down).
          state = state.copyWith(
            clearConnection: true,
            lastResponse: null,
            mtu: 23,
            error: null,
            errorCode: 'device_disconnected_resume',
            reconnectStatus: willReconnect ? 'reconnecting' : null,
            clearFirmwareRecState: true,
          );

          // STEP 2 — Cancel subs before DB flip so the battery handler can't
          // race-write `isOnline: true` after our `isOnline: false` (the
          // handler also has a stale-link guard but cancelling first is
          // belt-and-braces).
          await _jsonSub?.cancel();
          _jsonSub = null;
          await _batterySub?.cancel();
          _batterySub = null;
          _at = null;

          try {
            final repo = await ref.read(deviceRepositoryProvider.future);
            await repo.updateStatus(id: discDeviceId, isOnline: false);
          } catch (_) {}
          _forceBumpDeviceDbRevision();
          AppLog.i(
              'DeviceController: cleaned up after GATT disconnect for ${current.device.remoteId}');
          unawaited(SentryService.setDeviceConnected(false));
          SentryService.breadcrumb(
            'Device GATT disconnected',
            category: 'ble',
            data: {'device_id': discDeviceId, 'will_reconnect': willReconnect},
          );
          // Device-initiated DTLS uploads continue when BLE drops.
          if (willReconnect) {
            // ignore: unawaited_futures
            kickAutoReconnect();
          }
        }
      }
    });
    final isNewDevice = existing == null;
    Future.microtask(() => syncConnectedDeviceInfo(
          skipAutoResume: reuseExisting,
          isNewDevice: isNewDevice,
        ));
    unawaited(SentryService.setDeviceConnected(true));
    SentryService.breadcrumb(
      'Device connected',
      category: 'ble',
      data: {'device_id': deviceId},
    );
  }

  Future<bool> _shouldAttemptIosStaleBondRepair(
    ScanResult r,
    Object error,
  ) async {
    if (!Platform.isIOS) return false;
    if (_isIosPeerRemovedPairingInfo(error)) return false;
    final deviceId = r.device.remoteId.toString();
    if (deviceId.isEmpty) return false;
    if (!_iosStaleBondRepairTried.add(deviceId)) {
      AppLog.i(
        'DeviceController.iOS stale-bond repair: already tried for $deviceId',
      );
      return false;
    }

    final hasTombstone = await _hasRecentIosPairingResetTombstone(deviceId);
    if (hasTombstone) return true;
    return _looksLikeIosStaleBondError(error);
  }

  Future<ScanResult?> _scanForRepairTarget(ScanResult original) async {
    final targetId = original.device.remoteId.toString();

    await _stopScanInternal();
    try {
      await ref.read(bleClientProvider).stopScan();
    } catch (_) {}
    try {
      await BluetoothDevice.fromId(targetId).disconnect();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 1200));

    await startScan(timeout: const Duration(seconds: 8), forReconnect: true);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline) && !_disposed) {
      for (final r in state.results) {
        final id = r.device.remoteId.toString();
        if (id == targetId) return r;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return null;
  }

  Future<bool> _tryIosStaleBondRepairFromScan(
    ScanResult original,
    Object triggerError,
  ) async {
    if (!await _shouldAttemptIosStaleBondRepair(original, triggerError)) {
      return false;
    }

    final originalId = original.device.remoteId.toString();
    AppLog.w(
      'DeviceController.iOS stale-bond repair: starting for $originalId',
      triggerError,
      StackTrace.current,
    );

    try {
      final found = await _scanForRepairTarget(original);
      if (found == null) {
        AppLog.w(
          'DeviceController.iOS stale-bond repair: target not found for $originalId',
        );
        return false;
      }

      final client = ref.read(bleClientProvider);
      final conn = await client.connect(found);
      AppLog.i(
        'DeviceController.iOS stale-bond repair: GATT connected id=${conn.device.remoteId}',
      );
      await _applyConnection(
        conn,
        deviceNameOverride: found.device.platformName,
      );
      if (!await _verifyAtLinkReadyWithRetry(attempts: 3)) {
        AppLog.w(
          'DeviceController.iOS stale-bond repair: AT ping still failed for $originalId',
        );
        await _tearDownBleWithoutClearingLastDevice(conn);
        return false;
      }

      await _clearIosPairingResetTombstone(originalId);
      final newId = conn.device.remoteId.toString();
      if (newId != originalId) {
        await _clearIosPairingResetTombstone(newId);
      }
      AppLog.i(
        'DeviceController.iOS stale-bond repair: succeeded original=$originalId new=$newId',
      );
      return true;
    } catch (e, st) {
      AppLog.w('DeviceController.iOS stale-bond repair failed', e, st);
      return false;
    }
  }

  void _setIosPeerRemovedPairingInfoError() {
    if (ClipSimulatorBridge.installed) {
      state = state.copyWith(
        errorCode: 'mac_stale_pairing',
        error: 'Mac Bluetooth pairing expired (14)',
      );
      return;
    }
    state = state.copyWith(
      errorCode: _kIosPeerRemovedPairingInfoErrorCode,
      error: _kIosPeerRemovedPairingInfoErrorCode,
    );
  }

  void _setIosStaleBluetoothPairingError() {
    state = state.copyWith(
      errorCode: _kIosStaleBluetoothPairingErrorCode,
      error: _kIosStaleBluetoothPairingErrorCode,
    );
  }

  /// After a failed iOS connect/repair, surface the Settings → Forget guidance
  /// for bond/key mismatch. Prefer definitive signals only — do not treat
  /// generic AT timeouts as stale bonds.
  Future<bool> _trySetIosForgetDeviceError(
    String deviceId,
    Object error,
  ) async {
    if (!Platform.isIOS) return false;
    if (_isIosPeerRemovedPairingInfo(error)) {
      _setIosPeerRemovedPairingInfoError();
      return true;
    }
    if (_isIosDefiniteStaleBondError(error) ||
        await _hasRecentIosPairingResetTombstone(deviceId)) {
      _setIosStaleBluetoothPairingError();
      return true;
    }
    return false;
  }

  Future<void> connect(ScanResult r) async {
    if (upgrading) return;
    final client = ref.read(bleClientProvider);
    final newId = r.device.remoteId.toString();

    // Multi-device pool: if currently connected to a different device, demote
    // it to the background pool (keeps GATT alive so a switch-back is instant).
    // Ordinary file sync on the demoted device is paused; live record pulls keep running.
    final existing = state.connection;
    if (existing != null && existing.device.remoteId.toString() != newId) {
      AppLog.i(
          'DeviceController.connect: switching active device from ${existing.device.remoteId} to $newId, demoting current to background');
      await _demoteCurrentToBackground();
    }

    // Fast path: target lives in the background pool — reuse the warm link.
    if (_backgrounds.containsKey(newId)) {
      AppLog.i(
          'DeviceController.connect: $newId already in background pool, promoting (no fresh GATT connect)');
      final promoted = await _promoteFromBackground(newId,
          displayName: r.device.platformName);
      if (promoted) return;
      AppLog.w(
          'DeviceController.connect: promote of $newId failed AT verify, falling back to fresh connect');
    }

    state =
        state.copyWith(error: null, clearErrorCode: true, lastResponse: null);
    try {
      final conn = await client.connect(r);
      AppLog.i(
          'DeviceController.connect: GATT connected, id=${conn.device.remoteId}, name=${conn.device.platformName}');
      await _applyConnection(conn, deviceNameOverride: r.device.platformName);
      if (!await _verifyAtLinkReady()) {
        AppLog.w(
            'DeviceController.connect: AT+GSTAT ping failed after GATT connect');
        await _tearDownBleWithoutClearingLastDevice(conn);
        final atError =
            StateError('Bluetooth connected but AT+GSTAT did not respond');
        if (await _tryIosStaleBondRepairFromScan(r, atError)) {
          return;
        }
        if (await _trySetIosForgetDeviceError(newId, atError)) {
          return;
        }
        state = state.copyWith(
          error:
              'Bluetooth connected but device did not respond. Move closer and try again.',
        );
        return;
      }
      await _clearIosPairingResetTombstone(newId);
    } catch (e) {
      if (Platform.isIOS && _isIosPeerRemovedPairingInfo(e)) {
        AppLog.w(
          'DeviceController.connect: iOS peer removed pairing info for $newId',
          e,
          StackTrace.current,
        );
        _setIosPeerRemovedPairingInfoError();
        return;
      }
      if (await _tryIosStaleBondRepairFromScan(r, e)) {
        return;
      }
      if (await _trySetIosForgetDeviceError(newId, e)) {
        return;
      }
      state = state.copyWith(error: e.toString());
    }
  }

  /// Fast-switch path: connect to a previously paired device by remoteId
  /// without scanning. Used when the target's MAC is already known (e.g. user
  /// taps a saved device in [DeviceSelectorDropdown]).
  ///
  /// Returns `true` on a fully-verified link (GATT up AND AT+GSTAT replies),
  /// `false` otherwise. Callers should fall back to a scan + [connect] when
  /// this returns `false` — direct connect can fail when the device is out of
  /// range, the OS has lost the bond, or the platform requires a fresh scan.
  ///
  /// Behavior with the multi-device background pool:
  /// - If already foreground on this id and AT replies, no-op returning `true`.
  /// - If this id is in the background pool, promote it (instant — no GATT
  ///   round-trip). Any previously-active device is demoted to background.
  /// - Otherwise: demote any existing active device, then do a fresh direct
  ///   connect via [SenseCraftVoiceClient.connectByDeviceId].
  Future<bool> connectById(String deviceId, {String? displayName}) async {
    if (deviceId.isEmpty || (upgrading && deviceId != _otaDevice)) return false;
    final client = ref.read(bleClientProvider);

    final existing = state.connection;
    if (existing != null && existing.device.remoteId.toString() == deviceId) {
      if (await _verifyAtLinkReady()) {
        AppLog.i(
            'DeviceController.connectById: already connected to $deviceId and AT ok, no-op');
        return true;
      }
      AppLog.w(
          'DeviceController.connectById: existing connection to $deviceId is stale, tearing down');
      await _tearDownBleWithoutClearingLastDevice(existing);
    } else if (existing != null &&
        existing.device.remoteId.toString() != deviceId) {
      AppLog.i(
          'DeviceController.connectById: switching active device from ${existing.device.remoteId} to $deviceId, demoting current to background');
      await _demoteCurrentToBackground();
    }

    // Fast path: target is already warm in the background pool — promote it.
    if (_backgrounds.containsKey(deviceId)) {
      AppLog.i(
          'DeviceController.connectById: $deviceId in background pool, promoting (no GATT round-trip)');
      final promoted =
          await _promoteFromBackground(deviceId, displayName: displayName);
      if (promoted) return true;
      AppLog.w(
          'DeviceController.connectById: promote of $deviceId failed AT verify, falling back to fresh direct connect');
    }

    // Stopping any in-flight scan helps the OS bring up a fresh GATT link reliably.
    try {
      await client.stopScan();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 200));

    state =
        state.copyWith(error: null, clearErrorCode: true, lastResponse: null);

    AppLog.i(
        'DeviceController.connectById: attempting direct connect to $deviceId');
    SenseCraftVoiceConnection? conn;
    try {
      conn = await client.connectByDeviceId(deviceId);
    } catch (e) {
      if (Platform.isIOS && _isIosPeerRemovedPairingInfo(e)) {
        AppLog.w(
          'DeviceController.connectById: iOS peer removed pairing info for $deviceId',
          e,
          StackTrace.current,
        );
        _setIosPeerRemovedPairingInfoError();
        return false;
      }
      rethrow;
    }
    if (conn == null) {
      // Try once more after an explicit GATT teardown + back-off. The first
      // direct connect typically fails when the OS still holds a half-stale
      // GATT for the same id (e.g. just disconnected from a stale background
      // promote, or another device on the same controller is congesting
      // requestMtu). Letting the stack settle for ~800 ms and retrying once
      // recovers much faster than the upstream fall-back-to-scan path
      // (12 s scan + connect).
      AppLog.w(
          'DeviceController.connectById: first direct connect returned null for $deviceId, '
          'forcing GATT teardown + retry once before fall-back-to-scan');
      try {
        // Best-effort: kill any lingering GATT for this id so the OS rebuilds
        // the connection from scratch on retry. `BluetoothDevice.fromId` is
        // safe even when the device is fully disconnected.
        await BluetoothDevice.fromId(deviceId).disconnect();
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 800));
      try {
        conn = await client.connectByDeviceId(deviceId);
      } catch (e) {
        if (Platform.isIOS && _isIosPeerRemovedPairingInfo(e)) {
          AppLog.w(
            'DeviceController.connectById: iOS peer removed pairing info on retry for $deviceId',
            e,
            StackTrace.current,
          );
          _setIosPeerRemovedPairingInfoError();
          return false;
        }
        rethrow;
      }
      if (conn == null) {
        AppLog.w(
            'DeviceController.connectById: retry also returned null for $deviceId (will fall back to scan)');
        return false;
      }
      AppLog.i(
          'DeviceController.connectById: direct connect retry succeeded for $deviceId');
    }

    await _applyConnection(conn, deviceNameOverride: displayName);
    if (!await _verifyAtLinkReady()) {
      AppLog.w(
          'DeviceController.connectById: AT+GSTAT ping failed after direct connect to $deviceId, tearing down');
      await _tearDownBleWithoutClearingLastDevice(conn);
      final atError =
          StateError('Bluetooth connected but AT+GSTAT did not respond');
      if (await _trySetIosForgetDeviceError(deviceId, atError)) {
        return false;
      }
      state = state.copyWith(
        error:
            'Bluetooth connected but device did not respond. Move closer and try again.',
      );
      return false;
    }
    await _clearIosPairingResetTombstone(deviceId);
    AppLog.i('DeviceController.connectById: connected to $deviceId (AT ok)');
    return true;
  }

  Future<void> disconnect() async {
    final conn = state.connection;
    if (conn == null) return;
    final id = conn.device.remoteId.toString();

    AppLog.i('DeviceController.disconnect: request for id=$id');
    unawaited(SentryService.setDeviceConnected(false));
    SentryService.breadcrumb(
      'Device disconnect requested',
      category: 'ble',
      data: {'device_id': id},
    );

    // STEP 1 — UI-visible state cleared synchronously *first*. Anything that
    // depends on `state.connection` (header / dropdown / details page) sees
    // "disconnected" on the very next frame, regardless of how long the
    // async cleanup below takes. Without this the device kept showing as
    // online for several seconds after the user tapped "Disconnect" because
    // we awaited stopScan + DB + sub cancels before flipping state.
    state = state.copyWith(
      clearConnection: true,
      lastResponse: null,
      mtu: 23,
      clearLastConnectedDeviceId: true,
      clearFirmwareRecState: true,
    );

    // STEP 2 — Cancel subscriptions BEFORE flipping the DB row offline so no
    // late-arriving battery notify can race our `updateStatus(isOnline: false)`
    // (the foreground battery handler `updateStatus(isOnline: true, ...)` on
    // every notify, every few seconds). The handler itself has a stale-link
    // guard but cancelling first removes the window entirely.
    await _jsonSub?.cancel();
    _jsonSub = null;
    await _connSub?.cancel();
    _connSub = null;
    await _batterySub?.cancel();
    _batterySub = null;
    _at = null;
    _recordingStartedAt = null;
    _recordingStartOffsetSeconds = 0;
    _activeRecordingSessionId = null;

    // STEP 3 — Persist offline to DB and force-bump the device list revision
    // immediately (the debounced bump can be starved indefinitely by frequent
    // battery notifies from a *different* background device, leaving the
    // dropdown row showing online).
    try {
      final deviceRepo = await ref.read(deviceRepositoryProvider.future);
      await deviceRepo.updateStatus(id: id, isOnline: false);
    } catch (_) {}
    _forceBumpDeviceDbRevision();

    // STEP 4 — Best-effort BLE stack cleanup. These can take seconds on
    // Android; UI already reflects "disconnected" so the latency is invisible.
    try {
      await ref.read(bleClientProvider).stopScan();
    } catch (_) {}
    await ref.read(bleClientProvider).disconnect(conn);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  /// On reconnect failure, retry up to 3 times with 1.5s between attempts to improve success on brief drops.
  static const int _reconnectMaxRetries = 3;
  static const Duration _reconnectRetryDelay = Duration(milliseconds: 1500);

  /// Drives the global "reconnect" UX: flips [DeviceUiState.reconnectStatus] so the
  /// app-level snackbar shows "reconnecting → success/failed", waits [initialDelay]
  /// (use a longer value for OTA reset where the device needs to reboot first), then
  /// attempts a real reconnect. Safe to call repeatedly; concurrent attempts are
  /// guarded by [_reconnectInProgress].
  Future<bool> kickAutoReconnect({
    Duration initialDelay = const Duration(milliseconds: 800),
  }) async {
    if (_disposed || upgrading) return false;
    if (_unbindInProgressFor != null) {
      AppLog.i(
        'DeviceController.kickAutoReconnect: skipped (unbind in progress for $_unbindInProgressFor)',
      );
      return false;
    }
    if (state.lastConnectedDeviceId == null) return false;

    // Already linked — refresh status without alarming the user.
    if (state.connection != null) {
      final ok = await _verifyAtLinkReadyWithRetry();
      if (ok) {
        _markReconnectOutcome(true);
        return true;
      }
    }

    // Join an in-flight reconnect instead of racing a second attempt.
    final inflight = _ongoingReconnect;
    if (inflight != null) {
      AppLog.i(
          'DeviceController.kickAutoReconnect: awaiting in-flight reconnect');
      state = state.copyWith(reconnectStatus: 'reconnecting');
      try {
        final ok = await inflight;
        if (_disposed) return ok;
        var actuallyConnected = ok && state.connection != null;
        if (actuallyConnected) {
          actuallyConnected = await _verifyAtLinkReadyWithRetry();
        }
        _markReconnectOutcome(actuallyConnected);
        return actuallyConnected;
      } catch (e, st) {
        AppLog.w('DeviceController.kickAutoReconnect join error', e, st);
        if (!_disposed) _markReconnectOutcome(false);
        return false;
      }
    }

    state = state.copyWith(reconnectStatus: 'reconnecting');
    if (initialDelay > Duration.zero) {
      await Future<void>.delayed(initialDelay);
    }
    if (_disposed) return false;

    try {
      final ok = await reconnectToLastDevice();
      if (_disposed) return ok;
      var actuallyConnected = ok && state.connection != null;
      if (actuallyConnected) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        if (_disposed) return actuallyConnected;
        actuallyConnected = await _verifyAtLinkReadyWithRetry();
        if (!actuallyConnected && state.connection != null) {
          AppLog.w(
              'DeviceController.kickAutoReconnect: link did not stabilize after retries, tearing down stale GATT');
          final stale = state.connection;
          if (stale != null) {
            await _tearDownBleWithoutClearingLastDevice(stale);
          }
        }
      }
      _markReconnectOutcome(actuallyConnected);
      return actuallyConnected;
    } catch (e, st) {
      AppLog.w('DeviceController.kickAutoReconnect error', e, st);
      if (!_disposed) {
        _markReconnectOutcome(false);
      }
      return false;
    }
  }

  Future<bool> reconnectToLastDevice() async {
    if (upgrading) return false;
    final deviceId = state.lastConnectedDeviceId;
    if (deviceId == null || deviceId.isEmpty) return false;
    if (state.connection != null) {
      if (await _verifyAtLinkReadyWithRetry()) return true;
      final stale = state.connection;
      if (stale != null) {
        AppLog.w(
            'DeviceController.reconnectToLastDevice: stale connection in state, tearing down');
        await _tearDownBleWithoutClearingLastDevice(stale);
      }
    }

    final inflight = _ongoingReconnect;
    if (inflight != null) {
      AppLog.i(
          'DeviceController.reconnectToLastDevice: awaiting in-flight reconnect');
      return inflight;
    }

    final future = _reconnectToLastDeviceImpl();
    _ongoingReconnect = future;
    try {
      return await future;
    } finally {
      if (identical(_ongoingReconnect, future)) {
        _ongoingReconnect = null;
      }
    }
  }

  Future<bool> _reconnectToLastDeviceImpl() async {
    final deviceId = state.lastConnectedDeviceId;
    if (deviceId == null || deviceId.isEmpty) return false;
    if (_reconnectInProgress) {
      AppLog.w(
          'DeviceController._reconnectToLastDeviceImpl: unexpected nested reconnect');
      return false;
    }

    _reconnectInProgress = true;
    AppLog.i(
        'DeviceController.reconnectToLastDevice: attempting reconnect to $deviceId (max $_reconnectMaxRetries retries)');
    try {
      for (var attempt = 1;
          attempt <= _reconnectMaxRetries && !_disposed;
          attempt++) {
        if (attempt > 1) {
          AppLog.i(
              'DeviceController.reconnectToLastDevice: retry #$attempt/$_reconnectMaxRetries after $_reconnectRetryDelay');
          await Future<void>.delayed(_reconnectRetryDelay);
        }
        if (_disposed || _unbindInProgressFor != null) return false;
        if (state.connection != null &&
            await _verifyAtLinkReadyWithRetry(attempts: 2)) {
          return true;
        }

        // Fast path: try direct connect by device ID (no scan); works on Android when device was recently connected.
        if (attempt == 1) {
          try {
            await ref.read(bleClientProvider).stopScan();
          } catch (_) {}
          await Future<void>.delayed(const Duration(milliseconds: 400));
          final conn =
              await ref.read(bleClientProvider).connectByDeviceId(deviceId);
          if (conn != null && !_disposed) {
            await _applyConnection(conn);
            if (await _verifyAtLinkReadyWithRetry()) {
              AppLog.i(
                  'DeviceController.reconnectToLastDevice: reconnected via direct connect (AT ok)');
              return true;
            }
            AppLog.w(
                'DeviceController.reconnectToLastDevice: direct GATT ok but AT ping failed, tearing down');
            await _tearDownBleWithoutClearingLastDevice(conn);
          }
        }

        // Fallback: scan then connect
        try {
          await ref.read(bleClientProvider).stopScan();
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 600));

        await startScan(
            timeout: const Duration(seconds: 12), forReconnect: true);
        final deadline = DateTime.now().add(const Duration(seconds: 14));
        while (DateTime.now().isBefore(deadline) && !_disposed) {
          ScanResult? found;
          for (final r in state.results) {
            if (r.device.remoteId.toString() == deviceId) {
              found = r;
              break;
            }
          }
          if (found != null) {
            await connect(found);
            // connect() already runs AT+GSTAT before returning with a live [state.connection].
            if (state.connection != null) {
              AppLog.i(
                  'DeviceController.reconnectToLastDevice: reconnected to $deviceId (attempt $attempt)');
              return true;
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    } catch (e) {
      AppLog.w('DeviceController.reconnectToLastDevice error', e,
          StackTrace.current);
    } finally {
      _reconnectInProgress = false;
    }
    return false;
  }

  Future<Map<String, dynamic>?> sendAt(String cmd) async {
    if (upgrading) return null;
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return null;
    try {
      final resp = await _sendAtWithDisconnect(conn, at, cmd,
          timeout: const Duration(seconds: 5));
      return resp;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return null;
    }
  }

  Future<bool> confirmMaintenance(
      String deviceId, Future<String?> Function() prompt) async {
    final at = _at;
    bool sameLink() =>
        !_disposed &&
        !upgrading &&
        _at == at &&
        state.connection?.device.remoteId.toString() == deviceId;
    if (at == null || !sameLink()) return false;
    try {
      final current = _readFirmware(await at.send('AT+VERSION'));
      if (!sameLink()) return false;
      if (RegExp(r'^1\.0\.\d+$').hasMatch(current)) return true;
      final control = ClipUploadControl(at);
      while (sameLink()) {
        await control.beginOwnership();
        if (!sameLink()) return false;
        final code = await prompt();
        if (!sameLink() || code == null) return false;
        if (code == ClipUploadControl.renewCode) continue;
        await control.confirmOwnership(code);
        return sameLink();
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> purgeAllSessions(String deviceId) async {
    final conn = state.connection;
    final at = _at;
    if (conn == null ||
        at == null ||
        upgrading ||
        conn.device.remoteId.toString() != deviceId) {
      return false;
    }
    try {
      final reply = await _sendAtWithDisconnect(conn, at, 'AT+PURGE',
          timeout: const Duration(seconds: 10));
      if (reply['ok'] != true) return false;
      AppLog.i('DeviceController.purgeAllSessions: AT+PURGE done');
      await syncConnectedDeviceInfo();
      bumpRecordingsLists(ref);
      return true;
    } catch (e, st) {
      AppLog.w('DeviceController.purgeAllSessions failed', e, st);
      state = state.copyWith(error: e.toString());
      return false;
    }
  }

  /// Prevent automatic reconnection while removing an app record.
  Future<void> beginUnbind(String deviceId) async {
    if (deviceId.isEmpty) return;
    _unbindInProgressFor = deviceId;
    _ongoingReconnect = null;
    state = state.copyWith(reconnectStatus: 'idle');
  }

  /// Release GATT without clearing device storage or OS pairing.
  Future<void> teardownForUnbind(String deviceId) async {
    if (deviceId.isEmpty) return;
    _unbindInProgressFor ??= deviceId;
    try {
      await disconnectDevice(deviceId);
      if (state.lastConnectedDeviceId == deviceId) {
        state = state.copyWith(clearLastConnectedDeviceId: true);
      }
      try {
        await ref.read(bleClientProvider).stopScan();
      } catch (_) {}
      try {
        await BluetoothDevice.fromId(deviceId).disconnect();
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 300));
    } finally {
      if (_unbindInProgressFor == deviceId) {
        _unbindInProgressFor = null;
      }
      state = state.copyWith(reconnectStatus: 'idle');
    }
  }

  /// Refresh control-plane state only. Recording files stay on the Clip.
  Future<void> syncConnectedDeviceInfo({
    bool skipAutoResume = false,
    bool isNewDevice = false,
  }) async {
    if (upgrading) return;
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return;

    final deviceId = conn.device.remoteId.toString();
    final repo = await ref.read(deviceRepositoryProvider.future);

    // Align RTC on every connect / promote / first pair (non-fatal).
    final timeSynced = await syncDeviceTime(force: true);
    if (timeSynced && isNewDevice) {
      AppLog.i(
          'syncConnectedDeviceInfo: time synced for newly paired $deviceId');
    }

    // 1) VERSION
    try {
      final resp =
          await at.send('AT+VERSION', timeout: const Duration(seconds: 5));
      final ok = resp['ok'] == true;
      if (ok) {
        // Some firmwares may return fields at root, others may wrap into `data`.
        final rootFirmware = (resp['firmware'] ?? '').toString().trim();
        final data = resp['data'];
        final dataMap = data is Map
            ? Map<String, dynamic>.from(data)
            : const <String, dynamic>{};
        final dataFirmware = (dataMap['firmware'] ?? '').toString().trim();
        final firmware =
            (dataFirmware.isNotEmpty ? dataFirmware : rootFirmware);
        if (firmware.isNotEmpty) {
          await repo.updateFirmwareInfo(
              id: deviceId, firmwareVersion: firmware);
          _bumpDeviceDbRevision();
        }
      }
    } catch (e, st) {
      AppLog.w('AT+VERSION failed', e, st);
    }

    // 2) GSTAT (battery/mode/state/free space)
    try {
      final resp =
          await at.send('AT+GSTAT', timeout: const Duration(seconds: 5));
      final ok = resp['ok'] == true;
      if (ok) {
        final data = resp['data'];
        final dataMap = data is Map
            ? Map<String, dynamic>.from(data)
            : const <String, dynamic>{};

        final battery = _parseInt(dataMap['battery']);
        await repo.updateStatus(
            id: deviceId, isOnline: true, batteryPercent: battery);
        _bumpDeviceDbRevision();

        final mode = (dataMap['mode'] ?? '').toString().trim().toLowerCase();
        final rm = switch (mode) {
          'enhanced' => RecordingMode.enhanced,
          'normal' => RecordingMode.normal,
          _ => null,
        };
        if (rm != null) {
          await repo.updateRecordingMode(deviceId, rm);
          _bumpDeviceDbRevision();
        }
        _adoptForegroundRecordingFromGstatMap(dataMap);
      }
    } catch (e, st) {
      AppLog.w('AT+GSTAT failed', e, st);
    }

    // 3) NAME — flush any pending offline rename, then adopt
    // device-persisted name when present (`protocol.md` 3.3.7). Best-effort.
    await _reconcileDeviceNameAfterConnect();

    // Persist the recorder ID even if the user has not opened Uploads yet.
    // The iOS peripheral UUID must never be used as the server identity.
    if (ClipAccount.enabled && !upgrading && identical(at, _at)) {
      try {
        final current = await repo.getById(deviceId);
        if (current == null || !identical(at, _at) || upgrading) return;
        if (RegExp(r'^[0-9a-f]{16}$').hasMatch(current.sn ?? '')) return;
        final info = await uploadControl(deviceId)?.status();
        final hardwareId = info?['device'];
        if (!identical(at, _at) ||
            hardwareId is! String ||
            !RegExp(r'^[0-9a-f]{16}$').hasMatch(hardwareId)) {
          return;
        }
        final registration = ref.read(clipRegistrationProvider);
        if (registration != null) {
          await registration.observe(deviceId, hardwareId);
        } else {
          await repo.rememberRecorder(deviceId, hardwareId);
        }
        if (identical(at, _at)) _bumpDeviceDbRevision();
      } catch (_) {
        // A later status refresh can finish identification while paired.
      }
    }
  }

  Future<bool> applyRecordingMode(RecordingMode mode) async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return false;
    final deviceId = conn.device.remoteId.toString();
    final repo = await ref.read(deviceRepositoryProvider.future);

    final val = (mode == RecordingMode.enhanced) ? 'enhanced' : 'normal';
    try {
      final resp =
          await at.send('AT+MODE=$val', timeout: const Duration(seconds: 4));
      if (resp['ok'] == true) {
        await repo.updateRecordingMode(deviceId, mode);
        _bumpDeviceDbRevision();
        return true;
      }
      return false;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return false;
    }
  }

  /// Outcome of [applyDeviceName].
  ///
  /// - [ok]: name was persisted on the device (or just locally when
  ///   `requireDevice=false` and offline).
  /// - [savedOnDeviceToo]: true when an AT+NAME write actually succeeded;
  ///   false when only the local DB was updated (offline, or device write
  ///   failed and `requireDevice=false`).
  /// - [errorCode]: i18n hint when [ok] is false. One of `device_offline`,
  ///   `name_invalid`, `device_rejected`, `at_failed`.
  /// - [atErrorMessage]: best-effort error from firmware when
  ///   `errorCode == 'device_rejected'`.
  ///
  /// Per `protocol.md` 3.3.7 AT+NAME survives reboots and is independent of
  /// BLE/WiFi advertised names. The App's local DB still mirrors the value
  /// so offline screens can show it before the next reconnect.
  Future<DeviceNameApplyResult> applyDeviceName(
    String? name, {
    bool requireDevice = true,
  }) async {
    final desired = (name ?? '').trim();
    final repo = await ref.read(deviceRepositoryProvider.future);
    // Validate App-side first to keep local DB clean.
    if (desired.isNotEmpty &&
        !RecordingSession.isValidUserDeviceName(desired)) {
      return const DeviceNameApplyResult.failure(errorCode: 'name_invalid');
    }

    final conn = state.connection;
    final at = _at;
    final deviceId =
        state.lastConnectedDeviceId ?? conn?.device.remoteId.toString();

    // Offline branch: local-only update.
    if (conn == null || at == null) {
      if (requireDevice) {
        return const DeviceNameApplyResult.failure(errorCode: 'device_offline');
      }
      if (deviceId == null) {
        return const DeviceNameApplyResult.failure(errorCode: 'device_offline');
      }
      try {
        await repo.updateName(deviceId, desired);
        _bumpDeviceDbRevision();
        // Queue: next [syncConnectedDeviceInfo] will reconcile.
        _pendingDeviceNamePush = desired;
        return DeviceNameApplyResult.success(savedOnDeviceToo: false);
      } catch (e) {
        return DeviceNameApplyResult.failure(
          errorCode: 'at_failed',
          atErrorMessage: e.toString(),
        );
      }
    }

    // Online branch: device first, DB second. If the device rejects (e.g.
    // length > 32 from a multi-byte locale), we don't write the local DB so
    // user re-enters something the firmware will accept.
    try {
      final session = RecordingSession(connection: conn, at: at);
      await session.setUserDeviceName(desired.isEmpty ? null : desired);
      await repo.updateName(conn.device.remoteId.toString(), desired);
      _pendingDeviceNamePush = null;
      _bumpDeviceDbRevision();
      return DeviceNameApplyResult.success(savedOnDeviceToo: true);
    } on ArgumentError {
      return const DeviceNameApplyResult.failure(errorCode: 'name_invalid');
    } on RecordingException catch (e) {
      AppLog.w('applyDeviceName: device rejected name', e);
      return DeviceNameApplyResult.failure(
        errorCode: 'device_rejected',
        atErrorMessage: e.message,
      );
    } catch (e, st) {
      AppLog.w('applyDeviceName: AT+NAME failed', e, st);
      return DeviceNameApplyResult.failure(
        errorCode: 'at_failed',
        atErrorMessage: e.toString(),
      );
    }
  }

  /// Cached "user changed name while offline" — flushed by
  /// [_reconcileDeviceNameAfterConnect] on the next successful connect.
  String? _pendingDeviceNamePush;

  /// Reconcile App-side device name with the firmware-persisted AT+NAME.
  ///
  /// Strategy:
  /// 1. If a pending offline rename exists, push it now (`AT+NAME=`).
  ///    Device is the source of truth on success — local DB already has the
  ///    pending value.
  /// 2. Else, read `AT+NAME?` and adopt the device value when present
  ///    (firmware was renamed by another phone before this pair).
  /// 3. When the device returns an empty name and we have a non-empty
  ///    local value, push the local value up so the device persists it.
  ///
  /// Best-effort: any failure logs and returns silently — recording / sync
  /// must not be blocked on a name reconcile.
  Future<void> _reconcileDeviceNameAfterConnect() async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return;
    final deviceId = conn.device.remoteId.toString();
    final repo = await ref.read(deviceRepositoryProvider.future);
    try {
      final session = RecordingSession(connection: conn, at: at);

      final pending = _pendingDeviceNamePush;
      if (pending != null && !ClipSimulatorBridge.installed) {
        try {
          await session.setUserDeviceName(pending.isEmpty ? null : pending);
          _pendingDeviceNamePush = null;
          AppLog.i(
            'DeviceController: flushed pending offline rename '
            '"$pending" to device $deviceId',
          );
          return;
        } catch (e, st) {
          AppLog.w(
            'DeviceController: pending offline rename push failed; '
            'will retry next reconnect',
            e,
            st,
          );
          // Fall through to the read path so we at least mirror device state.
        }
      }

      final remote = (await session.getUserDeviceName()).trim();
      final dev = await repo.getById(deviceId);
      final local = (dev?.name ?? '').trim();
      if (remote.isNotEmpty && remote != local) {
        await repo.updateName(deviceId, remote);
        _bumpDeviceDbRevision();
        AppLog.i(
          'DeviceController: adopted device-persisted name '
          '"$remote" (was local "$local")',
        );
      } else if (!ClipSimulatorBridge.installed &&
          remote.isEmpty &&
          local.isNotEmpty &&
          RecordingSession.isValidUserDeviceName(local)) {
        // Device has no name but App does — push local up so it survives
        // reboot / re-pair.
        try {
          await session.setUserDeviceName(local);
          AppLog.i(
            'DeviceController: pushed local name "$local" to empty device',
          );
        } catch (e, st) {
          AppLog.w(
            'DeviceController: push local name to empty device failed '
            '(non-fatal)',
            e,
            st,
          );
        }
      }
    } catch (e, st) {
      AppLog.w(
        'DeviceController: AT+NAME reconcile failed (non-fatal)',
        e,
        st,
      );
    }
  }

  Future<bool> factoryReset(String deviceId) async {
    final conn = state.connection;
    final at = _at;
    if (conn == null ||
        at == null ||
        upgrading ||
        conn.device.remoteId.toString() != deviceId) {
      return false;
    }
    try {
      final resp = await at.send('AT+FACTORY=confirm',
          timeout: const Duration(seconds: 10));
      final ok = resp['ok'] == true;
      if (ok) {
        // Device will reboot; proactively disconnect and mark offline.
        await disconnect();
      }
      return ok;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return false;
    }
  }

  Future<void> _persistConnectedOnline() async {
    final conn = state.connection;
    if (conn == null) return;
    try {
      final repo = await ref.read(deviceRepositoryProvider.future);
      await repo.updateStatus(
        id: conn.device.remoteId.toString(),
        isOnline: true,
      );
      _bumpDeviceDbRevision();
    } catch (_) {}
  }

  Future<bool?> pollGstatAndPersist() async {
    if (upgrading) return null;
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return null;
    final deviceId = conn.device.remoteId.toString();
    final repo = await ref.read(deviceRepositoryProvider.future);

    // Keep the online flag aligned with this control link.
    try {
      await repo.updateStatus(id: deviceId, isOnline: true);
      _bumpDeviceDbRevision();
    } catch (_) {}

    try {
      final resp =
          await at.send('AT+GSTAT', timeout: const Duration(seconds: 4));
      if (resp['ok'] != true) return null;
      final data = resp['data'];
      final dataMap = data is Map
          ? Map<String, dynamic>.from(data)
          : const <String, dynamic>{};

      final battery = _parseInt(dataMap['battery']);
      await repo.updateStatus(
          id: deviceId, isOnline: true, batteryPercent: battery);
      _bumpDeviceDbRevision();

      final mode = (dataMap['mode'] ?? '').toString().trim().toLowerCase();
      final rm = switch (mode) {
        'enhanced' => RecordingMode.enhanced,
        'normal' => RecordingMode.normal,
        _ => null,
      };
      if (rm != null) {
        await repo.updateRecordingMode(deviceId, rm);
        _bumpDeviceDbRevision();
      }

      final pollDerived = _deriveRecStateFromGstatMap(dataMap);
      final isRecording = pollDerived == 'recording';

      // Best-effort duration support if firmware provides it.
      final dur = _parseInt(dataMap['duration']);
      if (isRecording) {
        if (dur != null && dur >= 0) {
          _recordingStartOffsetSeconds = dur;
          _recordingStartedAt = DateTime.now();
        } else {
          _recordingStartedAt ??= DateTime.now();
        }
      } else {
        _recordingStartedAt = null;
        _recordingStartOffsetSeconds = 0;
      }

      return isRecording;
    } catch (_) {
      return null;
    }
  }

  static DateTime? _parseSessionTimestamp(String session) {
    final s = session.trim();
    // Support YYYYMMDD_HHMMSS (with underscore) and YYYYMMDDHHMMSS (no underscore, e.g. 20260227064855)
    RegExpMatch? m =
        RegExp(r'^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})$').firstMatch(s);
    m ??= RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$').firstMatch(s);
    if (m == null) return null;
    final y = int.tryParse(m.group(1)!) ?? 0;
    final mo = int.tryParse(m.group(2)!) ?? 1;
    final d = int.tryParse(m.group(3)!) ?? 1;
    final hh = int.tryParse(m.group(4)!) ?? 0;
    final mm = int.tryParse(m.group(5)!) ?? 0;
    final ss = int.tryParse(m.group(6)!) ?? 0;
    if (y <= 0) return null;
    // Firmware session id is usually UTC; convert to local time
    return DateTime.utc(y, mo, d, hh, mm, ss).toLocal();
  }

  /// Optionally update the selected device from the current status reply.
  Future<RecStatus?> getRecordingStatusForAt(
    AtTransport at, {
    bool updateAppState = false,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    try {
      final resp = await at.send('AT+GSTAT', timeout: timeout);
      final data = resp['data'];
      final dataMap =
          data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
      const rootFallbackKeys = [
        'state',
        'recording',
        'session_id',
        'session',
        'duration',
        'duration_s',
        'battery',
        'charging',
        'free_space',
        'bitrate',
        'mode',
      ];
      for (final key in rootFallbackKeys) {
        if (!dataMap.containsKey(key) && resp.containsKey(key)) {
          dataMap[key] = resp[key];
        }
      }
      final recordingFlag = _parseTriBool(dataMap['recording']);

      final sessionId =
          (dataMap['session_id'] ?? dataMap['session'] ?? '').toString().trim();
      final sid = sessionId.isEmpty ? null : sessionId;

      RecStatus snapshot(String state, int seconds) => RecStatus(
          state: state,
          durationSeconds: seconds,
          file: null,
          sessionId: sid,
          batteryPercent: _parseInt(dataMap['battery']),
          isCharging: _parseChargingFromGstat(dataMap));

      final derived = _deriveRecStateFromGstatMap(dataMap);
      if (derived == 'recording' && _pauseCommandMatchesSession(sid)) {
        final dur = _currentRecordingClockSeconds(sessionId: sid);
        if (updateAppState) {
          _freezeRecordingClock(sessionId: sid);
          _setFirmwareRecState('paused');
        }
        return snapshot('paused', dur);
      }
      if (derived == 'paused' || derived == 'idle') {
        _clearPauseCommandInFlightIfMatched(sid);
      }

      if (derived == 'transmitting') {
        if (updateAppState) {
          _recordingStartedAt = null;
          _recordingStartOffsetSeconds = 0;
          _setFirmwareRecState('transmitting');
        }
        return snapshot('transmitting', 0);
      }

      // Trust `recording:false` only when the state did not already identify
      // RECORDING/PAUSED/TRANSMITTING. Some iOS traces show firmware briefly
      // returning state=RECORDING with recording=false immediately after START.
      if (recordingFlag == false && derived == 'idle') {
        if (updateAppState) {
          _recordingStartedAt = null;
          _recordingStartOffsetSeconds = 0;
          _setFirmwareRecState('idle');
        }
        return snapshot('idle', 0);
      }

      final st = derived;

      // When not recording, do not trust JSON `duration` (avoids stale cumulative seconds while state=IDLE misleading UI/sync).
      if (st == 'idle') {
        if (updateAppState) {
          _recordingStartedAt = null;
          _recordingStartOffsetSeconds = 0;
          _setFirmwareRecState('idle');
        }
        return snapshot('idle', 0);
      }

      final dur = _resolveActiveRecordingDurationSeconds(
        dataMap: dataMap,
        state: st,
        sessionId: sid,
        updateAppState: updateAppState,
      );

      if (updateAppState) {
        _setFirmwareRecState(st);
      }
      return snapshot(st, dur);
    } catch (e) {
      if (updateAppState) {
        state = state.copyWith(error: e.toString());
      }
      return null;
    }
  }

  int _resolveActiveRecordingDurationSeconds({
    required Map<String, dynamic> dataMap,
    required String state,
    required String? sessionId,
    required bool updateAppState,
  }) {
    final reported =
        _parseInt(dataMap['duration']) ?? _parseInt(dataMap['duration_s']);
    final now = DateTime.now();

    if (reported != null && reported > 0) {
      final seconds = reported.clamp(0, 24 * 3600).toInt();
      if (updateAppState) {
        if (state == 'recording') {
          _recordingStartOffsetSeconds = seconds;
          _recordingStartedAt = now;
        } else if (state == 'paused') {
          _recordingStartOffsetSeconds = seconds;
          _recordingStartedAt = null;
        }
      }
      return seconds;
    }

    var seconds = 0;
    if (_recordingStartedAt != null) {
      seconds = _recordingStartOffsetSeconds;
      if (state == 'recording') {
        seconds += now.difference(_recordingStartedAt!).inSeconds;
      }
    }

    if (seconds <= 0) {
      final sessionStart = _parseSessionTimestamp(sessionId ?? '');
      if (sessionStart != null) {
        final inferred = now.difference(sessionStart).inSeconds;
        if (inferred >= 0 && inferred <= 24 * 3600) {
          seconds = inferred;
        }
      }
    }

    if (updateAppState) {
      if (state == 'recording') {
        if (seconds > 0) {
          _recordingStartOffsetSeconds = seconds.clamp(0, 24 * 3600).toInt();
          _recordingStartedAt = now;
        } else {
          _recordingStartedAt ??= now;
        }
      } else if (state == 'paused') {
        _recordingStartOffsetSeconds = seconds.clamp(0, 24 * 3600).toInt();
        _recordingStartedAt = null;
      }
    }

    if (seconds > 0) return seconds.clamp(0, 24 * 3600).toInt();
    return (reported ?? 0).clamp(0, 24 * 3600).toInt();
  }

  @override
  Future<RecStatus?> getRecordingStatus({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final at = _at;
    if (at == null) return null;
    return getRecordingStatusForAt(at, updateAppState: true, timeout: timeout);
  }

  String _recordingSessionFromStartResponse(Map<String, dynamic> resp) {
    final rootSession = (resp['session'] ?? '').toString().trim();
    final data = resp['data'];
    Map<String, dynamic> dataMap = const <String, dynamic>{};
    if (data is Map) {
      dataMap = Map<String, dynamic>.from(data);
    } else if (data is List && data.isNotEmpty && data.first is Map) {
      dataMap = Map<String, dynamic>.from(data.first as Map);
    }
    final dataSession =
        (dataMap['session'] ?? dataMap['id'] ?? dataMap['session_id'] ?? '')
            .toString()
            .trim();
    return dataSession.isNotEmpty ? dataSession : rootSession;
  }

  void _handleRecordingStartSession(
    SenseCraftVoiceConnection conn,
    String session, {
    required String logPrefix,
  }) {
    final sid = session.trim();
    if (sid.isEmpty) return;
    _activeRecordingSessionId = sid;
  }

  Future<RecordingStartResult?> _adoptRecordingAfterStartIssue(
    SenseCraftVoiceConnection conn, {
    required String reason,
  }) async {
    RecordingStartResult? adoptLocal(String source) {
      final sid = (_activeRecordingSessionId ?? '').trim();
      final recState = state.firmwareRecState;
      if (sid.isEmpty || (recState != 'recording' && recState != 'paused')) {
        return null;
      }
      if (recState == 'recording') {
        _recordingStartedAt ??= DateTime.now();
      } else {
        _recordingStartedAt = null;
      }
      _setFirmwareRecState(recState);
      _adoptedRecordingDurationSecondsFromLastStart =
          activeRecordingDurationSeconds;
      _handleRecordingStartSession(
        conn,
        sid,
        logPrefix: 'startRecording',
      );
      AppLog.i(
        'startRecording: $reason, but device is already $recState '
        '(session=$sid, source=$source) - accepting',
      );
      return const RecordingStartResult.success();
    }

    final immediate = adoptLocal('cached-state');
    if (immediate != null) return immediate;

    // Give the unsolicited state event / real START ack a brief chance to
    // arrive after an iOS notification delay. This is intentionally short: the
    // UI has its own grace window, and we do not want to recreate the old
    // multi-second "tap record" stall.
    await Future<void>.delayed(const Duration(milliseconds: 650));
    final afterEvent = adoptLocal('state-event');
    if (afterEvent != null) return afterEvent;

    try {
      final st = await getRecordingStatus(
        timeout: const Duration(milliseconds: 1200),
      );
      if (st == null || (st.state != 'recording' && st.state != 'paused')) {
        return null;
      }
      final sid = (st.sessionId ?? _activeRecordingSessionId ?? '').trim();
      if (sid.isEmpty) return null;
      _activeRecordingSessionId = sid;
      final duration = st.durationSeconds;
      if (st.state == 'recording') {
        _resumeRecordingClock(
          sessionId: sid,
          reportedSeconds: duration > 0 ? duration : null,
        );
      } else {
        _freezeRecordingClock(
          sessionId: sid,
          reportedSeconds: duration > 0 ? duration : null,
        );
      }
      _setFirmwareRecState(st.state);
      _adoptedRecordingDurationSecondsFromLastStart = duration;
      _handleRecordingStartSession(
        conn,
        sid,
        logPrefix: 'startRecording',
      );
      AppLog.i(
        'startRecording: $reason, GSTAT shows ${st.state} '
        '(session=$sid, duration=${duration}s) - accepting',
      );
      return const RecordingStartResult.success();
    } catch (e, st) {
      AppLog.w(
        'startRecording: probe after START issue failed (non-fatal)',
        e,
        st,
      );
      return null;
    }
  }

  Future<RecordingStartResult> startRecording({String mode = 'normal'}) async {
    if (upgrading) return RecordingStartResult.failure();
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return RecordingStartResult.failure();
    try {
      _adoptedRecordingDurationSecondsFromLastStart = null;
      // Preserve an existing recording. On a busy link, only START may
      // request that firmware checkpoint the in-progress Wi-Fi upload.
      final pre = await getRecordingStatus(timeout: const Duration(seconds: 5));
      if (pre == null || upgrading || !identical(conn, state.connection)) {
        return RecordingStartResult.failure();
      }
      if (pre.state == 'recording') {
        final devSid = (pre.sessionId ?? '').trim();
        if (devSid.isNotEmpty) {
          final appSid = (_activeRecordingSessionId ?? '').trim();
          if (appSid.isEmpty || appSid == devSid) {
            if (appSid.isEmpty) {
              _activeRecordingSessionId = devSid;
            }
            _setFirmwareRecState('recording');
            _adoptedRecordingDurationSecondsFromLastStart = pre.durationSeconds;
            AppLog.i(
              'startRecording: session already active',
            );
            _handleRecordingStartSession(
              conn,
              devSid,
              logPrefix: 'startRecording',
            );
            return const RecordingStartResult.success();
          }
        }
      }

      if (pre.state == 'paused' || pre.state == 'recording') {
        return RecordingStartResult.failure();
      }
      // Support normal/enhanced (aligned with Python record.py --mode).
      final firmwareMode = (mode == 'enhanced') ? 'enhanced' : 'normal';
      final startTimeout = Platform.isIOS
          ? const Duration(seconds: 8)
          : const Duration(seconds: 5);
      Map<String, dynamic> resp;
      try {
        resp = await _sendAtWithDisconnect(conn, at, 'AT+START=$firmwareMode',
            timeout: startTimeout);
      } catch (e, st) {
        if (Platform.isIOS) {
          final adopted = await _adoptRecordingAfterStartIssue(
            conn,
            reason: 'AT+START did not ack cleanly (${e.toString()})',
          );
          if (adopted != null) return adopted;
          AppLog.w('startRecording: AT+START failed on iOS', e, st);
          state = state.copyWith(error: e.toString());
          return RecordingStartResult.failure(atErrorMessage: e.toString());
        }
        resp = await _sendAtWithDisconnect(conn, at, 'AT+START',
            timeout: startTimeout);
      }
      if (AtTransport.looksLikeGstatOkReply(resp)) {
        final adopted = Platform.isIOS
            ? await _adoptRecordingAfterStartIssue(
                conn,
                reason: 'AT+START matched a GSTAT-shaped reply',
              )
            : null;
        if (adopted != null) return adopted;
        AppLog.w('startRecording: START matched GSTAT-shaped reply');
        return RecordingStartResult.failure(
          atErrorMessage: 'AT+START matched an unexpected GSTAT reply',
        );
      }
      final ok = resp['ok'] == true;
      if (!ok) {
        final msg = _recordingStartErrorMessageFromResponse(
            Map<String, dynamic>.from(resp));
        if (Platform.isIOS) {
          final adopted = await _adoptRecordingAfterStartIssue(
            conn,
            reason: 'AT+START replied ${msg ?? "ok=false"}',
          );
          if (adopted != null) return adopted;
        }
        AppLog.w('startRecording: START failed ($msg)');
        return RecordingStartResult.failure(atErrorMessage: msg);
      }
      _recordingStartedAt = DateTime.now();
      _recordingStartOffsetSeconds = 0;
      // Prefer session returned by AT+START. Some firmwares return at root; some in data; some wrap into list.
      final session = _recordingSessionFromStartResponse(resp);
      _setFirmwareRecState('recording');
      _handleRecordingStartSession(
        conn,
        session,
        logPrefix: 'startRecording',
      );
      return const RecordingStartResult.success();
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return RecordingStartResult.failure(atErrorMessage: e.toString());
    }
  }

  Future<bool> pauseRecording() => _pauseRecording();

  Future<bool> _pauseRecording({
    _RecordingClockSnapshot? optimisticPauseSnapshot,
  }) async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) {
      _restoreOptimisticPauseClock(optimisticPauseSnapshot);
      return false;
    }
    final pauseSnapshot =
        optimisticPauseSnapshot ?? _beginOptimisticPauseClock();
    try {
      final pauseTimeout = Platform.isIOS
          ? const Duration(seconds: 8)
          : const Duration(seconds: 5);
      final resp = await _sendAtWithDisconnect(conn, at, 'AT+PAUSE',
          timeout: pauseTimeout);
      if (resp['ok'] == true) {
        if (AtTransport.looksLikeGstatOkReply(resp)) {
          final data = resp['data'];
          final dataMap = data is Map ? Map<String, dynamic>.from(data) : resp;
          final derived = _deriveRecStateFromGstatMap(dataMap);
          if (derived == 'paused') {
            final pauseSession =
                (dataMap['session'] ?? dataMap['session_id'] ?? '')
                    .toString()
                    .trim();
            final pauseDuration =
                _parseInt(dataMap['duration'] ?? dataMap['duration_s']);
            _freezeRecordingClock(
              sessionId: pauseSession.isNotEmpty ? pauseSession : null,
              reportedSeconds: pauseDuration,
            );
            _clearPauseCommandInFlightIfMatched(
                pauseSession.isNotEmpty ? pauseSession : null);
            _setFirmwareRecState('paused');
            return true;
          }
          AppLog.w(
            'pauseRecording: AT+PAUSE matched GSTAT-shaped notify, not pause ack '
            'keys=${resp.keys.toList()}',
          );
          state = state.copyWith(error: 'AT+PAUSE: unexpected GSTAT reply');
          _restoreOptimisticPauseClock(pauseSnapshot);
          return false;
        }
        final data = resp['data'];
        final dataMap = data is Map ? Map<String, dynamic>.from(data) : resp;
        final pauseSession = (dataMap['session'] ?? dataMap['session_id'] ?? '')
            .toString()
            .trim();
        final pauseDuration =
            _parseInt(dataMap['duration'] ?? dataMap['duration_s']);
        _freezeRecordingClock(
          sessionId: pauseSession.isNotEmpty ? pauseSession : null,
          reportedSeconds: pauseDuration,
        );
        _clearPauseCommandInFlightIfMatched(
            pauseSession.isNotEmpty ? pauseSession : null);
        _setFirmwareRecState('paused');
        return true;
      }
      state = state.copyWith(
          error: (resp['error'] ?? 'AT+PAUSE failed').toString());
      _restoreOptimisticPauseClock(pauseSnapshot);
      return false;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      _restoreOptimisticPauseClock(pauseSnapshot);
      return false;
    }
  }

  Future<bool> resumeRecording() async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return false;
    try {
      final resumeTimeout = Platform.isIOS
          ? const Duration(seconds: 8)
          : const Duration(seconds: 5);
      final resp = await _sendAtWithDisconnect(conn, at, 'AT+RESUME',
          timeout: resumeTimeout);
      if (resp['ok'] == true) {
        if (AtTransport.looksLikeGstatOkReply(resp)) {
          AppLog.w(
            'resumeRecording: AT+RESUME matched GSTAT-shaped notify, not resume ack '
            'keys=${resp.keys.toList()}',
          );
          state = state.copyWith(error: 'AT+RESUME: unexpected GSTAT reply');
          return false;
        }
        final data = resp['data'];
        final dataMap = data is Map ? Map<String, dynamic>.from(data) : resp;
        final resumeSession =
            (dataMap['session'] ?? dataMap['session_id'] ?? '')
                .toString()
                .trim();
        final resumeDuration =
            _parseInt(dataMap['duration'] ?? dataMap['duration_s']);
        _resumeRecordingClock(
          sessionId: resumeSession.isNotEmpty ? resumeSession : null,
          reportedSeconds: resumeDuration,
        );
        _setFirmwareRecState('recording');
        return true;
      }
      state = state.copyWith(
          error: (resp['error'] ?? 'AT+RESUME failed').toString());
      return false;
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return false;
    }
  }

  Future<RecStopResult?> stopRecording() async {
    final conn = state.connection;
    final at = _at;
    final fgId = conn?.device.remoteId.toString();
    final activeBefore = _activeRecordingSessionId;
    AppLog.i(
        'stopRecording: enter foreground=$fgId hasAt=${at != null} activeSess=$activeBefore');
    if (conn == null || at == null) {
      AppLog.w(
          'stopRecording: bail early — no foreground connection or transport');
      return null;
    }

    // Issue AT+STOP. Two failure modes feed into the "verify with GSTAT"
    // recovery path below:
    //   1. send threw (timeout / disconnect race / serial queue cancelled)
    //   2. firmware replied ok=false (commonly code 4005 = "Not currently
    //      recording", but we hit "stop recording failed" toasts in the wild whenever
    //      the firmware uses non-English or otherwise-worded errors that the
    //      keyword detector misses)
    // In both cases the real source of truth is the device's current state,
    // not the AT reply — so we re-probe with AT+GSTAT and treat "device is
    // already idle" as success. This eliminates spurious "stop failed" toasts
    // when the firmware actually finished the session (device-button STOP,
    // SD card / battery auto-stop, or any racy disconnect right after STOP).
    Map<String, dynamic>? resp;
    Object? sendErr;
    StackTrace? sendStack;
    try {
      final stopTimeout = Platform.isIOS
          ? const Duration(seconds: 10)
          : const Duration(seconds: 8);
      resp = await _sendAtWithDisconnect(conn, at, 'AT+STOP',
          timeout: stopTimeout);
      AppLog.i(
          'stopRecording: AT+STOP reply ok=${resp['ok']} keys=${resp.keys.toList()}');
    } catch (e, st) {
      sendErr = e;
      sendStack = st;
      AppLog.w('stopRecording: AT+STOP send failed', e, st);
    }

    final ok = resp != null && resp['ok'] == true;

    if (!ok) {
      // 2a. firmware explicitly told us "already not recording" — common error
      // shape. Treat as success.
      if (resp != null &&
          _isNoActiveSessionStopResponse(Map<String, dynamic>.from(resp))) {
        AppLog.i(
            'stopRecording: AT+STOP returned not-recording error → treating as already-stopped');
        return _finalizeStopAsAlreadyIdle(activeBefore);
      }

      // 2b. send threw OR firmware ok=false (unknown msg). Verify with one
      // GSTAT. If firmware shows idle/transmitting, the user's intent ("stop
      // this recording") is satisfied no matter what the ack said.
      try {
        final stChk = await getRecordingStatus();
        if (stChk != null &&
            (stChk.state == 'idle' || stChk.state == 'transmitting')) {
          AppLog.i(
              'stopRecording: AT+STOP failed/errored but GSTAT shows ${stChk.state} → treating as already-stopped');
          return _finalizeStopAsAlreadyIdle(activeBefore, stOverride: stChk);
        }
        AppLog.w(
            'stopRecording: AT+STOP failed and GSTAT still shows ${stChk?.state ?? "null"} → reporting failure');
      } catch (e, st) {
        AppLog.w(
            'stopRecording: verify-GSTAT after STOP failure also threw', e, st);
      }

      if (sendErr != null) {
        state = state.copyWith(error: sendErr.toString());
        AppLog.w('stopRecording: returning null after send error', sendErr,
            sendStack);
      } else {
        AppLog.w(
            'stopRecording: returning null — AT+STOP ok=false and firmware still active');
      }
      return null;
    }

    // ok=true success path
    final data = resp['data'];
    final dataMap = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final dur = _parseInt(dataMap['duration']) ?? 0;
    final size =
        _parseInt(dataMap['total_size']) ?? _parseInt(dataMap['size']) ?? 0;
    final rootSession = (resp['session'] ?? '').toString().trim();
    final dataSession = (dataMap['session'] ?? '').toString().trim();
    var session = (_activeRecordingSessionId ?? '').trim();
    if (session.isEmpty) {
      session = dataSession.isNotEmpty ? dataSession : rootSession;
    }
    _recordingStartedAt = null;
    _recordingStartOffsetSeconds = 0;
    _activeRecordingSessionId = null;
    _setFirmwareRecState('idle');

    AppLog.i(
        'stopRecording: success session=$session duration=${dur}s size=${size}B');
    return RecStopResult(
        file: session.isEmpty ? null : session,
        durationSeconds: dur,
        sizeBytes: size);
  }

  /// Shared finalizer for the two paths where AT+STOP didn't succeed cleanly
  /// but the device is already idle (so the user's "stop this recording"
  /// intent is satisfied): either firmware explicitly returned a
  /// "not recording" error, or AT+STOP itself failed but a follow-up GSTAT
  /// showed the device is no longer recording.
  Future<RecStopResult> _finalizeStopAsAlreadyIdle(
    String? activeBefore, {
    RecStatus? stOverride,
  }) async {
    _recordingStartedAt = null;
    _recordingStartOffsetSeconds = 0;
    RecStatus? st = stOverride;
    if (st == null) {
      try {
        st = await getRecordingStatus();
      } catch (_) {}
    }
    var session = (activeBefore ?? _activeRecordingSessionId ?? '').trim();
    var dur = st?.durationSeconds ?? 0;
    if (session.isEmpty) {
      final sid = (st?.sessionId ?? '').trim();
      if (sid.isNotEmpty) session = sid;
    }
    if (st == null) {
      _setFirmwareRecState('idle');
    }
    _activeRecordingSessionId = null;
    return RecStopResult(
      file: session.isEmpty ? null : session,
      durationSeconds: dur,
      sizeBytes: 0,
    );
  }

  /// Send `AT+MARK` to add a bookmark at the current recording position.
  ///
  /// Per `protocol.md` 3.3.2 / Appendix E.5, the firmware also emits an
  /// `event:"mark"` notify after the ack — the controller flags this call
  /// so the resulting [DeviceBookmarkNotice] is attributed to the App
  /// (rather than the device button) for UI purposes.
  Future<bool> markRecording({String? note}) async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return false;
    final cmd = (note != null && note.trim().isNotEmpty)
        ? 'AT+MARK=${note.trim()}'
        : 'AT+MARK';
    try {
      _appInitiatedMarkPending = true;
      final markTimeout = Platform.isIOS
          ? const Duration(seconds: 10)
          : const Duration(seconds: 3);
      final resp =
          await _sendAtWithDisconnect(conn, at, cmd, timeout: markTimeout);
      final ok = resp['ok'] == true;
      if (!ok) {
        // Notify never arrived; clear the hint so the next bookmark notify
        // (which will be device-button driven) is correctly attributed.
        _appInitiatedMarkPending = false;
      }
      return ok;
    } catch (e) {
      _appInitiatedMarkPending = false;
      state = state.copyWith(error: e.toString());
      return false;
    }
  }

  static int? _parseInt(Object? v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  /// GSTAT `recording` field: `null` if absent (legacy firmware — fall back to `state` only).
  static bool? _parseTriBool(Object? v) {
    if (v == null) return null;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = v.toString().trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
    return null;
  }

  static bool? _parseChargingFromGstat(Map<String, dynamic> dataMap) {
    final v = dataMap['charging'];
    if (v == true) return true;
    if (v == false) return false;
    if (v is num) return v != 0;
    final s = v?.toString().trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
    return null;
  }

  /// Best-effort align device RTC with the phone clock via `AT+TIME=<unix_s>`.
  ///
  /// [force] skips the 1 h idle throttle (connect, device details entry).
  /// Returns true when the command acked ok; failures are non-fatal.
  Future<bool> syncDeviceTime({bool force = false}) async {
    // The diagnostic simulator bridge is read-only unless explicitly started
    // for provisioning. A refused write would poison the AT reply stream.
    if (!ClipSimulatorBridge.allowConfiguration) return false;
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return false;

    final deviceId = conn.device.remoteId.toString();
    if (!force) {
      final last = _lastDeviceTimeSyncAt[deviceId];
      if (last != null &&
          DateTime.now().difference(last) < _kDeviceTimeSyncMinInterval) {
        AppLog.i(
          'syncDeviceTime: skip $deviceId '
          '(last ok ${DateTime.now().difference(last).inMinutes}m ago)',
        );
        return false;
      }
    }

    try {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final resp = await _sendAtWithDisconnect(conn, at, 'AT+TIME=$ts',
          timeout: const Duration(seconds: 4));
      if (resp['ok'] == true) {
        _lastDeviceTimeSyncAt[deviceId] = DateTime.now();
        AppLog.i('syncDeviceTime: ok deviceId=$deviceId ts=$ts force=$force');
        return true;
      }
      AppLog.w('syncDeviceTime: ok=false resp=$resp');
      return false;
    } catch (e, st) {
      AppLog.w('syncDeviceTime failed', e, st);
      return false;
    }
  }

  /// Record that the user opened device details (starts the 1 h idle window).
  void markDeviceDetailsVisited() {
    _lastDeviceDetailsVisitAt = DateTime.now();
  }

  /// Device details entry: sync RTC only when not recording or transferring.
  Future<void> syncDeviceTimeOnDetailsEntry() async {
    markDeviceDetailsVisited();
    if (!_isDeviceIdleForTimeSync()) {
      AppLog.i(
          'syncDeviceTimeOnDetailsEntry: skip (recording or transfer in progress)');
      return;
    }
    await syncDeviceTime(force: true);
  }

  /// True when the foreground link is not recording or syncing files.
  bool _isDeviceIdleForTimeSync() {
    if ((_activeRecordingSessionId ?? '').trim().isNotEmpty) return false;
    final fw = state.firmwareRecState;
    if (fw == 'recording' || fw == 'paused' || fw == 'transmitting') {
      return false;
    }
    if (upgrading) return false;
    return true;
  }

  /// While the user stays on other pages (not device details) for ≥1 h, and the
  /// device is idle, re-sync RTC. Eligibility re-checked every
  /// [_kIdleTimeSyncCheckInterval] from [DeviceStatusPoller].
  Future<void> maybeSyncDeviceTimeWhenIdle() async {
    if (_disposed) return;
    final now = DateTime.now();
    if (now.isBefore(_nextIdleTimeSyncCheckAt)) return;
    _nextIdleTimeSyncCheckAt = now.add(_kIdleTimeSyncCheckInterval);

    if (state.connection == null || _at == null) return;
    if (!_isDeviceIdleForTimeSync()) return;

    final deviceId = state.connection!.device.remoteId.toString();
    final lastSync = _lastDeviceTimeSyncAt[deviceId];
    if (lastSync != null &&
        now.difference(lastSync) < _kDeviceTimeSyncMinInterval) {
      return;
    }

    final lastDetails = _lastDeviceDetailsVisitAt;
    if (lastDetails != null) {
      if (now.difference(lastDetails) < _kDeviceTimeSyncMinInterval) return;
    } else {
      final connectedAt = _lastConnectedAt;
      if (connectedAt == null ||
          now.difference(connectedAt) < _kDeviceTimeSyncMinInterval) {
        return;
      }
    }

    AppLog.i(
      'maybeSyncDeviceTimeWhenIdle: syncing $deviceId '
      '(idle, >=1h since details visit or connect)',
    );
    await syncDeviceTime(force: true);
  }

  /// Run a "basic info" AT test similar to Python test_01_basic:
  /// - AT+VERSION
  /// - AT+TIME?
  /// - AT+GSTAT
  /// - AT+PAIR?
  ///
  /// Returns a [DeviceRuntimeInfo] object; null if not connected.
  Future<DeviceRuntimeInfo?> readRuntimeInfo() async {
    final conn = state.connection;
    final at = _at;
    if (conn == null || at == null) return null;

    String? firmware;
    String? deviceTime;
    String? stateStr;
    int? battery;
    String? mode;
    String? pairStatus;
    String? pairAddr;

    try {
      // 1) VERSION
      try {
        final resp =
            await at.send('AT+VERSION', timeout: const Duration(seconds: 5));
        if (resp['ok'] == true) {
          final rootFirmware = (resp['firmware'] ?? '').toString().trim();
          final data = resp['data'];
          final dataMap = data is Map
              ? Map<String, dynamic>.from(data)
              : const <String, dynamic>{};
          final dataFirmware = (dataMap['firmware'] ?? '').toString().trim();
          firmware = (dataFirmware.isNotEmpty ? dataFirmware : rootFirmware);
        }
      } catch (e, st) {
        AppLog.w('AT+VERSION failed (readRuntimeInfo)', e, st);
      }

      // 2) TIME?
      try {
        final resp =
            await at.send('AT+TIME?', timeout: const Duration(seconds: 4));
        if (resp['ok'] == true) {
          // Some firmwares may return {"time": ...}, others {"data":{"time":...}}
          final rootTime = resp['time'];
          final data = resp['data'];
          final dataMap = data is Map
              ? Map<String, dynamic>.from(data)
              : const <String, dynamic>{};
          final dataTime = dataMap['time'];
          final t = (dataTime ?? rootTime);
          if (t != null) deviceTime = formatDeviceAtTime(t);
        }
      } catch (e, st) {
        AppLog.w('AT+TIME? failed (readRuntimeInfo)', e, st);
      }

      // 3) GSTAT
      try {
        final resp =
            await at.send('AT+GSTAT', timeout: const Duration(seconds: 4));
        if (resp['ok'] == true) {
          final data = resp['data'];
          final dataMap = data is Map
              ? Map<String, dynamic>.from(data)
              : const <String, dynamic>{};
          stateStr = (dataMap['state'] ?? '').toString();
          battery = _parseInt(dataMap['battery']);
          mode = (dataMap['mode'] ?? '').toString();
        }
      } catch (e, st) {
        AppLog.w('AT+GSTAT failed (readRuntimeInfo)', e, st);
      }

      // 4) PAIR?
      try {
        final resp =
            await at.send('AT+PAIR?', timeout: const Duration(seconds: 6));
        if (resp['ok'] == true) {
          pairStatus = (resp['value'] ?? resp['status'] ?? '').toString();
          pairAddr = (resp['addr'] ?? '').toString();
        }
      } on TimeoutException catch (e) {
        // Treat missing/slow PAIR? response as non-fatal: many firmwares only
        // reply when already bonded, or may drop the link during this call.
        AppLog.i('AT+PAIR? timeout (readRuntimeInfo): $e');
      } catch (e, st) {
        AppLog.w('AT+PAIR? failed (readRuntimeInfo)', e, st);
      }

      return DeviceRuntimeInfo(
        firmware: firmware,
        deviceTime: deviceTime,
        state: stateStr,
        batteryPercent: battery,
        mode: mode,
        pairStatus: pairStatus,
        pairAddress: pairAddr,
      );
    } catch (e) {
      state = state.copyWith(error: e.toString());
      return null;
    }
  }
}

class RecStatus {
  final String state; // idle | recording | paused | transmitting | error
  final int durationSeconds;
  final String? file;

  /// session_id when device is recording (from AT+GSTAT data.session_id)
  final String? sessionId;

  /// From AT+GSTAT `charging`; null when firmware did not report it.
  final bool? isCharging;
  final int? batteryPercent;
  const RecStatus(
      {required this.state,
      required this.durationSeconds,
      required this.file,
      this.sessionId,
      this.isCharging,
      this.batteryPercent});
}

class RecStopResult {
  final String? file;
  final int durationSeconds;
  final int sizeBytes;
  const RecStopResult(
      {required this.file,
      required this.durationSeconds,
      required this.sizeBytes});
}

/// Format firmware `AT+TIME?` value (often ISO-8601 UTC) for UI display.
String? formatDeviceAtTime(Object? raw) {
  if (raw == null) return null;
  final s = raw.toString().trim();
  if (s.isEmpty) return null;
  final dt = DateTime.tryParse(s);
  if (dt == null) return s;
  final local = dt.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  final ss = local.second.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm:$ss';
}

/// Basic runtime info, mirroring Python Test 1 (VERSION/TIME/GSTAT/PAIR).
class DeviceRuntimeInfo {
  final String? firmware;
  final String? deviceTime;
  final String? state;
  final int? batteryPercent;
  final String? mode;
  final String? pairStatus;
  final String? pairAddress;

  const DeviceRuntimeInfo({
    this.firmware,
    this.deviceTime,
    this.state,
    this.batteryPercent,
    this.mode,
    this.pairStatus,
    this.pairAddress,
  });
}
