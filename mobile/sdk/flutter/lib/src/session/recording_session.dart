import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../at/at_transport.dart';
import '../ble/ble_client.dart';
import '../models/device.dart';
import '../models/device_bookmark.dart';
import '../models/device_file_meta.dart';
import '../utils/sdk_log.dart';
import 'device_event.dart';
import 'device_runtime_info.dart';
import 'device_status.dart';

/// Result of [RecordingSession.start]: the session ID assigned by firmware
/// and the raw JSON in case the caller wants extra fields.
class RecordingStartInfo {
  /// Session ID returned by firmware for the device upload queue.
  final String sessionId;

  /// Recording mode echoed back by firmware (when reported).
  final RecordingMode? mode;

  /// Original reply, in case the caller wants vendor-specific extra fields.
  final Map<String, dynamic> raw;

  const RecordingStartInfo({
    required this.sessionId,
    required this.mode,
    required this.raw,
  });
}

/// Result of [RecordingSession.stop]: best-effort summary of the just-stopped
/// session.
class RecordingStopInfo {
  /// Session that was stopped. Some firmwares return it on STOP; otherwise we
  /// echo the [RecordingSession.activeSessionId] cached locally.
  final String? sessionId;

  /// Reported duration in seconds, when available.
  final int? durationSeconds;

  /// Reported total file count for the session, when available.
  final int? fileCount;

  /// Original reply.
  final Map<String, dynamic> raw;

  const RecordingStopInfo({
    required this.sessionId,
    required this.durationSeconds,
    required this.fileCount,
    required this.raw,
  });
}

/// Result of a recording control command such as `AT+PAUSE` / `AT+RESUME`.
class RecordingControlInfo {
  /// Session affected by the control command, when reported.
  final String? sessionId;

  /// Duration in seconds reported by firmware, when available.
  final int? durationSeconds;

  /// Original reply.
  final Map<String, dynamic> raw;

  const RecordingControlInfo({
    required this.sessionId,
    required this.durationSeconds,
    required this.raw,
  });

  /// Best-effort parser for pause/resume replies.
  factory RecordingControlInfo.fromAtReply(Map<String, dynamic> resp) {
    final data = resp['data'];
    final dataMap =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final sessionId = RecordingSession._firstString(
      dataMap,
      resp,
      const ['session', 'session_id'],
    );
    return RecordingControlInfo(
      sessionId: sessionId,
      durationSeconds: RecordingSession._asInt(
        dataMap['duration'] ??
            dataMap['duration_s'] ??
            resp['duration'] ??
            resp['duration_s'],
      ),
      raw: resp,
    );
  }
}

/// One event during an `AT+DOWNLOAD` flow.
sealed class DownloadEvent {
  const DownloadEvent();
}

/// `AT+DOWNLOAD` was acknowledged by firmware; bytes are about to flow.
final class DownloadStarted extends DownloadEvent {
  final String sessionId;
  final int? totalFiles;
  final int? totalBytes;
  const DownloadStarted({
    required this.sessionId,
    required this.totalFiles,
    required this.totalBytes,
  });
}

/// A FILE_START frame: a new file is beginning in this transfer.
final class DownloadFileStarted extends DownloadEvent {
  final String filename;
  final int fileSize;
  const DownloadFileStarted({
    required this.filename,
    required this.fileSize,
  });
}

/// Progress update for the current file. [received] is bytes received for the
/// current file so far; [total] is the expected size (or `-1` if unknown).
final class DownloadFileProgress extends DownloadEvent {
  final String filename;
  final int received;
  final int total;
  const DownloadFileProgress({
    required this.filename,
    required this.received,
    required this.total,
  });
}

/// A complete file has been received.
final class DownloadFileCompleted extends DownloadEvent {
  final String filename;
  final Uint8List bytes;
  final int crc32;
  const DownloadFileCompleted({
    required this.filename,
    required this.bytes,
    required this.crc32,
  });
}

/// The whole transfer is complete (`TRANSFER_DONE` frame).
final class DownloadTransferDone extends DownloadEvent {
  final String sessionId;
  final int fileCount;
  const DownloadTransferDone({
    required this.sessionId,
    required this.fileCount,
  });
}

enum DownloadStartFailureKind {
  sessionNotFound,
  transferBusy,
  other,
}

extension DownloadStartFailureKindX on DownloadStartFailureKind {
  static DownloadStartFailureKind fromAtReply(Map<String, dynamic> resp) {
    final detail = RecordingSession._errorDetail(resp).toLowerCase();
    if (detail.contains('session not found') ||
        detail.contains('file not found') ||
        detail.contains('not found')) {
      return DownloadStartFailureKind.sessionNotFound;
    }
    if (detail.contains('transfer already in progress') ||
        detail.contains('already in progress') ||
        detail.contains('busy')) {
      return DownloadStartFailureKind.transferBusy;
    }
    return DownloadStartFailureKind.other;
  }
}

/// Retry behavior for the `AT+DOWNLOAD` command before file bytes start.
class DownloadStartRetryPolicy {
  /// Number of `AT+DOWNLOAD` attempts. Must be >= 1.
  final int maxAttempts;

  /// Delay between retry attempts.
  final Duration retryDelay;

  /// Retry transient "session/file not found" responses.
  final bool retrySessionNotFound;

  /// Send `AT+CANCEL` before retrying when firmware reports an active transfer.
  final bool cancelBusyTransfer;

  /// Avoid `AT+CANCEL` when `AT+GSTAT` says the device is recording/paused.
  final bool skipCancelWhenDeviceRecording;

  /// Timeout for the best-effort `AT+CANCEL`.
  final Duration cancelTimeout;

  /// Settle time after `AT+CANCEL` before retrying `AT+DOWNLOAD`.
  final Duration cancelSettleDelay;

  /// Timeout for the optional `AT+GSTAT` recording-state check.
  final Duration statusTimeout;

  const DownloadStartRetryPolicy({
    this.maxAttempts = 1,
    this.retryDelay = const Duration(milliseconds: 800),
    this.retrySessionNotFound = true,
    this.cancelBusyTransfer = false,
    this.skipCancelWhenDeviceRecording = true,
    this.cancelTimeout = const Duration(seconds: 5),
    this.cancelSettleDelay = const Duration(milliseconds: 1200),
    this.statusTimeout = const Duration(seconds: 4),
  });

  const DownloadStartRetryPolicy.resilient({
    this.maxAttempts = 4,
    this.retryDelay = const Duration(milliseconds: 800),
    this.retrySessionNotFound = true,
    this.cancelBusyTransfer = true,
    this.skipCancelWhenDeviceRecording = true,
    this.cancelTimeout = const Duration(seconds: 5),
    this.cancelSettleDelay = const Duration(milliseconds: 1200),
    this.statusTimeout = const Duration(seconds: 4),
  });

  bool shouldRetry(DownloadStartFailureKind kind) {
    return switch (kind) {
      DownloadStartFailureKind.sessionNotFound => retrySessionNotFound,
      DownloadStartFailureKind.transferBusy => cancelBusyTransfer,
      DownloadStartFailureKind.other => false,
    };
  }
}

/// A single file downloaded from the device.
class DownloadedFileArtifact {
  final String filename;
  final String path;
  final int sizeBytes;
  final int crc32;

  const DownloadedFileArtifact({
    required this.filename,
    required this.path,
    required this.sizeBytes,
    required this.crc32,
  });
}

/// Result of [RecordingSession.downloadToDirectory].
class DownloadSessionResult {
  final String sessionId;
  final String directory;
  final int? totalFiles;
  final int? totalBytes;
  final int completedFiles;
  final int completedBytes;
  final DownloadTransferDone? transferDone;
  final List<DownloadedFileArtifact> files;

  const DownloadSessionResult({
    required this.sessionId,
    required this.directory,
    required this.totalFiles,
    required this.totalBytes,
    required this.completedFiles,
    required this.completedBytes,
    required this.transferDone,
    required this.files,
  });

  bool get isComplete =>
      transferDone != null &&
      (totalFiles == null || completedFiles >= totalFiles!);
}

/// Result of downloading and merging a session into a single file.
class DownloadMergeResult {
  final DownloadSessionResult download;
  final String mergedPath;
  final int mergedBytes;
  final bool deletedRemoteSession;
  final bool deletedLocalParts;

  const DownloadMergeResult({
    required this.download,
    required this.mergedPath,
    required this.mergedBytes,
    required this.deletedRemoteSession,
    required this.deletedLocalParts,
  });
}

/// Result of merging a session and collecting bookmarks.
class DownloadFinalizeResult {
  final DownloadMergeResult merge;
  final List<DeviceBookmark> bookmarks;
  final String? bookmarksPath;
  final bool bookmarksSaved;

  const DownloadFinalizeResult({
    required this.merge,
    required this.bookmarks,
    required this.bookmarksPath,
    required this.bookmarksSaved,
  });

  String get mergedPath => merge.mergedPath;
  int get mergedBytes => merge.mergedBytes;
  bool get deletedRemoteSession => merge.deletedRemoteSession;
  bool get deletedLocalParts => merge.deletedLocalParts;
}

/// Recording controls for one BLE connection, reusable across multiple sessions.
/// On Clip 1.1 [stop] closes the SD session. Use ClipUploadControl for direct
/// Wi-Fi DTLS upload. The phone never pulls audio through these controls.
class RecordingSession {
  final SenseCraftVoiceConnection connection;
  final AtTransport at;

  RecordingSession({required this.connection, required this.at});

  /// Session ID currently in progress on the device (between
  /// [start] and [stop]). `null` when idle.
  String? get activeSessionId => _activeSessionId;
  String? _activeSessionId;

  /// Broadcast stream of typed unsolicited events from the device, parsed
  /// from `at.jsonMessages`.
  ///
  /// Use this to react to the firmware's button-driven actions described in
  /// `py_test/docs/protocol.md` Appendix E:
  /// - Long-press start/stop emits a [DeviceRecordingStateEvent] with
  ///   `state: RECORDING` or `state: IDLE`.
  /// - Short-press during recording adds a bookmark and emits a
  ///   [DeviceBookmarkEvent].
  ///
  /// AT command responses **without** an `event` field are filtered out.
  /// The stream is broadcast — multiple listeners are supported and
  /// late-attached listeners only see events from the moment they subscribe.
  Stream<DeviceEvent> get deviceEvents => at.jsonMessages
      .map(parseDeviceEvent)
      .where((e) => e != null)
      .cast<DeviceEvent>();

  /// Start a new recording.
  Future<RecordingStartInfo> start({
    RecordingMode mode = RecordingMode.normal,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final cmd =
        mode == RecordingMode.enhanced ? 'AT+START=enhanced' : 'AT+START';
    final resp = await at.send(cmd, timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+START failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
    final sid = _extractSession(resp);
    if (sid == null || sid.isEmpty) {
      throw RecordingException('AT+START did not return a session', raw: resp);
    }
    _activeSessionId = sid;
    final reportedMode = _extractRecordingMode(resp);
    SdkLog.i('RecordingSession started: session=$sid mode=$mode');
    return RecordingStartInfo(
      sessionId: sid,
      mode: reportedMode ?? mode,
      raw: resp,
    );
  }

  /// Stop the active recording.
  Future<RecordingStopInfo> stop({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final resp = await at.send('AT+STOP', timeout: timeout);
    final sid = _extractSession(resp) ?? _activeSessionId;
    final data = resp['data'];
    final m =
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
    final dur = _asInt(m['duration']);
    final fileCount = _asInt(m['file_count']);
    _activeSessionId = null;
    SdkLog.i(
      'RecordingSession stopped: session=$sid duration=${dur}s files=$fileCount',
    );
    return RecordingStopInfo(
      sessionId: sid,
      durationSeconds: dur,
      fileCount: fileCount,
      raw: resp,
    );
  }

  /// Pause the active recording (`AT+PAUSE`).
  Future<RecordingControlInfo> pause({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final resp = await at.send('AT+PAUSE', timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+PAUSE failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
    return RecordingControlInfo.fromAtReply(resp);
  }

  /// Resume a paused recording (`AT+RESUME`).
  Future<RecordingControlInfo> resume({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final resp = await at.send('AT+RESUME', timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+RESUME failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
    final info = RecordingControlInfo.fromAtReply(resp);
    if (info.sessionId != null && info.sessionId!.isNotEmpty) {
      _activeSessionId = info.sessionId;
    }
    return info;
  }

  /// Cancel any in-flight recording **or** transfer. Best-effort — failures
  /// are logged and ignored.
  Future<void> cancel() async {
    try {
      await at.send('AT+CANCEL', timeout: const Duration(seconds: 4));
    } catch (e, st) {
      SdkLog.w('RecordingSession.cancel: AT+CANCEL failed', e, st);
    }
    _activeSessionId = null;
  }

  /// Query the device's global status (`AT+GSTAT`).
  Future<DeviceStatus> getStatus({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final resp = await at.send('AT+GSTAT', timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+GSTAT failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
    return DeviceStatus.fromAtReply(resp);
  }

  /// Read common runtime information from the connected device.
  ///
  /// This is intentionally best-effort: a timeout or unsupported command fills
  /// only the fields that could be read instead of failing the whole snapshot.
  Future<DeviceRuntimeInfo> readRuntimeInfo({
    Duration versionTimeout = const Duration(seconds: 5),
    Duration timeTimeout = const Duration(seconds: 4),
    Duration statusTimeout = const Duration(seconds: 4),
    Duration pairTimeout = const Duration(seconds: 6),
  }) async {
    Map<String, dynamic>? versionReply;
    Map<String, dynamic>? timeReply;
    Map<String, dynamic>? statusReply;
    Map<String, dynamic>? pairReply;

    String? firmware;
    Object? rawDeviceTime;
    DeviceStatus? status;
    String? pairStatus;
    String? pairAddress;

    try {
      versionReply = await at.send('AT+VERSION', timeout: versionTimeout);
      if (versionReply['ok'] == true) {
        firmware = _extractRootOrDataString(
          versionReply,
          const ['firmware', 'firmware_version', 'version'],
        );
      }
    } catch (e, st) {
      SdkLog.w('RecordingSession.readRuntimeInfo: AT+VERSION failed', e, st);
    }

    try {
      timeReply = await at.send('AT+TIME?', timeout: timeTimeout);
      if (timeReply['ok'] == true) {
        rawDeviceTime = _extractRootOrDataValue(
          timeReply,
          const ['time', 'timestamp', 'ts'],
        );
      }
    } catch (e, st) {
      SdkLog.w('RecordingSession.readRuntimeInfo: AT+TIME? failed', e, st);
    }

    try {
      statusReply = await at.send('AT+GSTAT', timeout: statusTimeout);
      if (statusReply['ok'] == true) {
        status = DeviceStatus.fromAtReply(statusReply);
        firmware ??= status.firmwareVersion;
      }
    } catch (e, st) {
      SdkLog.w('RecordingSession.readRuntimeInfo: AT+GSTAT failed', e, st);
    }

    try {
      pairReply = await at.send('AT+PAIR?', timeout: pairTimeout);
      if (pairReply['ok'] == true) {
        pairStatus = _extractRootOrDataString(
          pairReply,
          const ['value', 'status', 'pair_status', 'state'],
        );
        pairAddress = _extractRootOrDataString(
          pairReply,
          const ['addr', 'address', 'peer', 'peer_addr'],
        );
      }
    } on TimeoutException catch (e) {
      SdkLog.i('RecordingSession.readRuntimeInfo: AT+PAIR? timeout: $e');
    } catch (e, st) {
      SdkLog.w('RecordingSession.readRuntimeInfo: AT+PAIR? failed', e, st);
    }

    return DeviceRuntimeInfo(
      firmwareVersion: firmware,
      rawDeviceTime: rawDeviceTime,
      deviceTime: parseDeviceAtTime(rawDeviceTime),
      status: status,
      pairStatus: pairStatus,
      pairAddress: pairAddress,
      versionReply: versionReply,
      timeReply: timeReply,
      statusReply: statusReply,
      pairReply: pairReply,
    );
  }

  DateTime? _lastDeviceTimeSyncAt;

  /// Align the device RTC to [time] using `AT+TIME=<unix_seconds>`.
  ///
  /// Returns `true` only when firmware acknowledges the command. Set
  /// [minInterval] to throttle repeated syncs in SDK clients; pass
  /// [force] to skip that throttle.
  Future<bool> syncDeviceTime({
    DateTime? time,
    Duration timeout = const Duration(seconds: 4),
    Duration minInterval = Duration.zero,
    bool force = false,
  }) async {
    if (!force &&
        minInterval > Duration.zero &&
        _lastDeviceTimeSyncAt != null &&
        DateTime.now().difference(_lastDeviceTimeSyncAt!) < minInterval) {
      return false;
    }

    final ts = (time ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    try {
      final resp = await at.send('AT+TIME=$ts', timeout: timeout);
      final ok = resp['ok'] == true;
      if (ok) _lastDeviceTimeSyncAt = DateTime.now();
      return ok;
    } catch (e, st) {
      SdkLog.w('RecordingSession.syncDeviceTime failed', e, st);
      return false;
    }
  }

  /// Reset device-side pairing information (`AT+PAIR=reset`).
  ///
  /// Apps should still clear the phone-side bond / system Bluetooth pairing
  /// when their platform allows it.
  Future<bool> resetPairing({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final resp = await at.send('AT+PAIR=reset', timeout: timeout);
    return resp['ok'] == true;
  }

  /// Maximum byte length the firmware accepts for `AT+NAME=<value>` payload.
  /// Aligned with `py_test/docs/protocol.md` 3.3.7 AT+NAME validation rules
  /// (1–32 characters, printable UTF-8). Apps should validate user input
  /// before calling [setUserDeviceName] to surface rejections inline.
  static const int userDeviceNameMaxBytes = 32;

  /// Sentinel value defined by the protocol to clear the user-defined name.
  /// `AT+NAME=CLEAR` resets the persisted name on the device to empty.
  static const String userDeviceNameClearToken = 'CLEAR';

  /// Returns `true` when [name] is acceptable to send via [setUserDeviceName]
  /// without using the [userDeviceNameClearToken] escape.
  ///
  /// Per `protocol.md` 3.3.7:
  /// - 1–32 UTF-8 bytes (CJK counts as 3 bytes each)
  /// - No control characters (0x00–0x1F)
  /// - Empty string is rejected — use `setUserDeviceName(null)` to clear
  static bool isValidUserDeviceName(String name) {
    if (name.isEmpty) return false;
    final bytes = name.codeUnits;
    if (bytes.length > userDeviceNameMaxBytes) return false;
    for (final c in name.runes) {
      if (c < 0x20) return false;
    }
    return true;
  }

  /// Read the user-defined device name persisted on the device
  /// (`AT+NAME?`).
  ///
  /// Returns an empty string when no name is set. Throws
  /// [RecordingException] when the firmware reports `ok:false`.
  Future<String> getUserDeviceName({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final resp = await at.send('AT+NAME?', timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+NAME? failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
    final data = resp['data'];
    if (data is Map) {
      final m = Map<String, dynamic>.from(data);
      final n = m['name'];
      if (n is String) return n;
      if (n != null) return n.toString();
    }
    // Some firmwares return the value at the root.
    final root = resp['name'] ?? resp['value'];
    if (root is String) return root;
    if (root != null) return root.toString();
    return '';
  }

  /// Persist a user-defined name on the device (`AT+NAME=<value>` /
  /// `AT+NAME=CLEAR`). Survives reboots and does not affect BLE / WiFi
  /// advertising names.
  ///
  /// Pass `null` (or empty string) to clear the stored name. Validates
  /// against the protocol rules first; throws [ArgumentError] for inputs
  /// that the firmware would reject. Throws [RecordingException] when the
  /// firmware itself returns `ok:false`.
  Future<void> setUserDeviceName(
    String? name, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final String cmd;
    if (name == null || name.isEmpty) {
      cmd = 'AT+NAME=$userDeviceNameClearToken';
    } else {
      if (!isValidUserDeviceName(name)) {
        throw ArgumentError.value(
          name,
          'name',
          'AT+NAME requires 1-32 UTF-8 chars, no control characters '
              '(use null or "" to clear).',
        );
      }
      cmd = 'AT+NAME=$name';
    }
    final resp = await at.send(cmd, timeout: timeout);
    if (resp['ok'] != true) {
      throw RecordingException(
        'AT+NAME failed: ${_errorDetail(resp)}',
        raw: resp,
      );
    }
  }

  /// Add a bookmark at the current recording position (`AT+MARK`).
  ///
  /// The device may also emit a [DeviceBookmarkEvent] on [deviceEvents].
  Future<DeviceBookmarkMarkResult> mark({
    String? note,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final trimmedNote = note?.trim();
    final cmd = trimmedNote != null && trimmedNote.isNotEmpty
        ? 'AT+MARK=$trimmedNote'
        : 'AT+MARK';
    final resp = await at.send(cmd, timeout: timeout);
    final dataMap = _dataMap(resp);
    return DeviceBookmarkMarkResult(
      ok: resp['ok'] == true,
      sessionId: _firstString(dataMap, resp, const ['session', 'session_id']),
      markCount: _asInt(dataMap['mark_count'] ??
          resp['mark_count'] ??
          dataMap['count'] ??
          resp['count']),
      offsetSeconds: _asInt(dataMap['offset'] ?? resp['offset']),
      raw: resp,
    );
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<List<DeviceFileMeta>> listFiles({
    String? sessionId,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<List<DeviceFileMeta>> listAllFiles({
    int perPage = 10,
    int maxPages = 100,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<List<DeviceBookmark>> listBookmarks({
    required String sessionId,
    int perPage = 10,
    int maxPages = 100,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  ///
  /// Call this only after the host has durably stored or uploaded the recording.
  Future<bool> deleteSession({
    required String sessionId,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final resp = await at.send('AT+DELETE=$sessionId', timeout: timeout);
    return resp['ok'] == true;
  }

  /// Canonicalise expected session size by preferring device-reported totals
  /// when the DB snapshot looks stale.
  static int? canonicalTransferExpectedBytes({
    int? dbExpected,
    required int transferredTotal,
  }) {
    if (transferredTotal <= 0) return dbExpected;
    if (dbExpected == null || dbExpected <= 0) return transferredTotal;
    if (dbExpected > (transferredTotal * 1.05).round()) {
      return transferredTotal;
    }
    return dbExpected;
  }

  /// True when a merged file is complete enough to let the SDK erase the
  /// source session on firmware.
  static bool localMergedFileCompleteForDelete({
    required int actualSize,
    int? expectedBytes,
    int? verifiedBytes,
    double minCompletionRatio = 0.95,
  }) {
    if (actualSize <= 0) return false;
    if (minCompletionRatio <= 0 || minCompletionRatio > 1) {
      throw ArgumentError.value(
        minCompletionRatio,
        'minCompletionRatio',
        'Must be between 0 and 1.',
      );
    }
    final exp = expectedBytes ?? 0;
    if (exp > 0) {
      return actualSize >= (exp * minCompletionRatio).round();
    }
    final verified = verifiedBytes ?? 0;
    if (verified > 0) {
      return actualSize >= (verified * minCompletionRatio).round();
    }
    return false;
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<bool> deleteSessionAfterLocalVerification({
    required String sessionId,
    required String mergedPath,
    int? expectedBytes,
    int? verifiedBytes,
    Duration timeout = const Duration(seconds: 8),
    Duration statusTimeout = const Duration(seconds: 5),
    double minCompletionRatio = 0.95,
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Stream<DownloadEvent> download({
    required String sessionId,
    String? startFile,
    Duration timeout = const Duration(minutes: 10),
    Duration startCommandTimeout = const Duration(seconds: 10),
    DownloadStartRetryPolicy retryPolicy = const DownloadStartRetryPolicy(),
  }) {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<DownloadSessionResult> downloadToDirectory({
    required String sessionId,
    required String directory,
    String? startFile,
    Duration timeout = const Duration(minutes: 10),
    Duration startCommandTimeout = const Duration(seconds: 10),
    DownloadStartRetryPolicy retryPolicy =
        const DownloadStartRetryPolicy.resilient(),
    bool createDirectory = true,
    bool verifyCrc = true,
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<DownloadSessionResult> downloadToDirectoryWithResume({
    required String sessionId,
    required String directory,
    String? startFile,
    int dbReceivedBytes = 0,
    int maxAttempts = 3,
    Duration timeout = const Duration(minutes: 10),
    Duration startCommandTimeout = const Duration(seconds: 10),
    DownloadStartRetryPolicy retryPolicy =
        const DownloadStartRetryPolicy.resilient(),
    bool createDirectory = true,
    bool verifyCrc = true,
    Duration retryDelay = const Duration(milliseconds: 600),
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<DownloadMergeResult> downloadMergeAndMaybeDeleteSession({
    required String sessionId,
    required String directory,
    String? startFile,
    int dbReceivedBytes = 0,
    int maxAttempts = 3,
    Duration timeout = const Duration(minutes: 10),
    Duration startCommandTimeout = const Duration(seconds: 10),
    DownloadStartRetryPolicy retryPolicy =
        const DownloadStartRetryPolicy.resilient(),
    bool createDirectory = true,
    bool verifyCrc = true,
    Duration retryDelay = const Duration(milliseconds: 600),
    String? mergedPath,
    bool deleteRemoteSessionAfterMerge = false,
    bool deleteLocalPartsAfterMerge = false,
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  /// Legacy API. The Clip uploads directly over Wi-Fi DTLS.
  Future<DownloadFinalizeResult>
      downloadMergeFetchBookmarksAndMaybeDeleteSession({
    required String sessionId,
    required String directory,
    String? startFile,
    int dbReceivedBytes = 0,
    int maxAttempts = 3,
    Duration timeout = const Duration(minutes: 10),
    Duration startCommandTimeout = const Duration(seconds: 10),
    DownloadStartRetryPolicy retryPolicy =
        const DownloadStartRetryPolicy.resilient(),
    bool createDirectory = true,
    bool verifyCrc = true,
    Duration retryDelay = const Duration(milliseconds: 600),
    String? mergedPath,
    bool deleteRemoteSessionAfterMerge = false,
    bool deleteLocalPartsAfterMerge = false,
    bool saveBookmarksJson = true,
    String? bookmarksPath,
    int bookmarksPerPage = 10,
    int bookmarksMaxPages = 100,
    Duration bookmarksTimeout = const Duration(seconds: 6),
  }) async {
    throw UnsupportedError('BLE recording transfer is disabled');
  }

  static String _errorDetail(Map<String, dynamic> resp) {
    final msg = resp['error'] ?? resp['msg'] ?? resp['message'];
    if (msg != null && '$msg'.isNotEmpty) return msg.toString();
    final data = resp['data'];
    if (data is Map && data['msg'] != null) return data['msg'].toString();
    return resp.toString();
  }

  static String? _extractSession(Map<String, dynamic> resp) {
    final root = (resp['session'] ?? '').toString().trim();
    if (root.isNotEmpty) return root;
    final data = resp['data'];
    if (data is Map) {
      final inner = (data['session'] ?? '').toString().trim();
      if (inner.isNotEmpty) return inner;
    }
    return null;
  }

  static RecordingMode? _extractRecordingMode(Map<String, dynamic> resp) {
    final data = resp['data'];
    if (data is Map) {
      final s = (data['mode'] ?? '').toString().trim().toLowerCase();
      if (s.isEmpty) return null;
      if (s == 'enhanced' || s == '1') return RecordingMode.enhanced;
      return RecordingMode.normal;
    }
    return null;
  }

  static int? _asInt(Object? v) {
    if (v is int) return v;
    if (v is double) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  static String bookmarksSidecarPathForMergedFile(String mergedPath) {
    final dir = p.dirname(mergedPath);
    final base = p.basenameWithoutExtension(mergedPath);
    return p.join(dir, '${base}_bookmarks.json');
  }

  static Future<String> writeBookmarksJsonSidecar({
    required String path,
    required List<DeviceBookmark> bookmarks,
  }) async {
    final file = File(path);
    final payload = jsonEncode(bookmarks.map((b) => b.toJson()).toList());
    await file.writeAsString(payload, flush: true);
    return file.path;
  }

  static Map<String, dynamic> _dataMap(Map<String, dynamic> resp) {
    final data = resp['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  static Object? _extractRootOrDataValue(
    Map<String, dynamic> resp,
    List<String> keys,
  ) {
    final dataMap = _dataMap(resp);
    for (final key in keys) {
      final v = dataMap[key] ?? resp[key];
      if (v != null && v.toString().trim().isNotEmpty) return v;
    }
    return null;
  }

  static String? _extractRootOrDataString(
    Map<String, dynamic> resp,
    List<String> keys,
  ) {
    final v = _extractRootOrDataValue(resp, keys);
    final s = v?.toString().trim();
    return s == null || s.isEmpty ? null : s;
  }

  static String? _firstString(
    Map<String, dynamic> dataMap,
    Map<String, dynamic> resp,
    List<String> keys,
  ) {
    for (final key in keys) {
      final s = (dataMap[key] ?? resp[key])?.toString().trim();
      if (s != null && s.isNotEmpty) return s;
    }
    return null;
  }
}

/// Generic error thrown by [RecordingSession] when the firmware reply is
/// `ok:false` or otherwise unusable.
class RecordingException implements Exception {
  final String message;
  final Map<String, dynamic>? raw;
  final String? code;

  const RecordingException(this.message, {this.raw, this.code});

  @override
  String toString() => code == null
      ? 'RecordingException: $message'
      : 'RecordingException[$code]: $message';
}
