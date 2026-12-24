part of 'device_controller.dart';

/// Both the saved recorder and a temporary Bluetooth link use the same signed
/// image, user confirmation, live safety checks and post-boot version check.
abstract interface class FirmwareController {
  bool get upgrading;
  Future<RecStatus?> getRecordingStatus({Duration timeout});
  Future<String> beginFirmwareUpgrade(String deviceId, String target,
      {required Future<String?> Function() prompt});
  Future<String> confirmFirmwareUpgrade(String deviceId, String target);
  Future<void> endFirmwareUpgrade(String deviceId);
}

/// The factory AT server explicitly replies "Unknown command" for AT+UP?.
/// A timeout, denial or incomplete reply must never relax update approval.
Future<Map<String, dynamic>?> _uploadCapabilities(AtTransport at) async {
  final reply = await at.send('AT+UP?', timeout: const Duration(seconds: 10));
  if (ClipUploadControl.unknownCommand(reply)) return null;
  final data = reply['data'];
  if (reply['ok'] != true ||
      data is! Map ||
      data['active'] is! bool ||
      data['wifi'] is! bool) {
    throw const ClipControlException('control_failed');
  }
  return Map<String, dynamic>.from(data);
}

Future<({String current, bool authorized})> _prepareUpgrade(
    AtTransport at, String target,
    {required Future<String?> Function() prompt,
    required bool Function() stillConnected}) async {
  final current = DeviceController._readFirmware(await at.send('AT+VERSION'));
  if (current == target) throw const ClipControlException('already_installed');
  if (!OtaFirmwareProcessor.isUpgrade(current, target)) {
    throw const ClipControlException('downgrade');
  }
  final upload = await _uploadCapabilities(at);
  if (upload != null &&
      (upload['active'] != false || upload['wifi'] != false)) {
    throw const ClipControlException('wifi_busy');
  }
  final reply = await at.send('AT+GSTAT');
  final data = reply['data'];
  if (!stillConnected()) throw const ClipControlException('link_changed');
  if (reply['ok'] != true ||
      data is! Map ||
      data['recording'] != false ||
      data['state']?.toString().toLowerCase() != 'idle') {
    throw const ClipControlException('not_idle');
  }
  if (DeviceController._parseChargingFromGstat(
              Map<String, dynamic>.from(data)) !=
          true &&
      (DeviceController._parseInt(data['battery']) ?? 0) < 50) {
    throw const ClipControlException('low_battery');
  }
  final authorized = await ClipUploadControl(at).approveUpgrade(
      prompt: prompt,
      stillConnected: stillConnected,
      uploadCommandMissing: upload == null);
  return (current: current, authorized: authorized);
}

/// Owns a single unsaved Clip. It has no repository, background upload link,
/// configuration writes or access to the user's active recorder.
class ClipInitialization extends ValueNotifier<SenseCraftVoiceConnection?>
    implements FirmwareController {
  ClipInitialization._(
      this._client, this.device, SenseCraftVoiceConnection link)
      : super(link) {
    _disconnect = link.device.connectionState.listen((state) {
      if (!_closed &&
          state == BluetoothConnectionState.disconnected &&
          identical(value, link)) {
        value = null;
      }
    });
    _original = link;
  }

  final SenseCraftVoiceClient _client;
  final Device device;
  late final StreamSubscription<BluetoothConnectionState> _disconnect;
  SenseCraftVoiceConnection? _original;
  bool _closed = false;
  bool _upgrading = false;
  bool _authorized = false;
  @override
  bool get upgrading => _upgrading;

  static Future<ClipInitialization> open(
      SenseCraftVoiceClient client, ScanResult result, String name) async {
    final id = result.device.remoteId.toString();
    final link = await client.connectAndVerify(result);
    if (link == null) throw const ClipControlException('disconnected');
    try {
      if (link.device.remoteId.toString() != id) {
        throw const ClipControlException('link_changed');
      }
      final version = DeviceController._readFirmware(
          await link.createAtTransport().send('AT+VERSION'));
      return ClipInitialization._(
          client,
          Device(
              id: id,
              name: name,
              model: 'Clip',
              isOnline: true,
              batteryPercent: null,
              firmwareVersion: version),
          link);
    } catch (_) {
      await client.disconnect(link);
      rethrow;
    }
  }

  @override
  Future<RecStatus?> getRecordingStatus(
      {Duration timeout = const Duration(seconds: 3)}) async {
    final link = value;
    if (link == null || upgrading || _closed) return null;
    try {
      final reply =
          await link.createAtTransport().send('AT+GSTAT', timeout: timeout);
      final data = reply['data'];
      if (reply['ok'] != true || data is! Map || !identical(link, value)) {
        return null;
      }
      return RecStatus(
          state: data['recording'] == false
              ? data['state'].toString().toLowerCase()
              : 'recording',
          durationSeconds: 0,
          file: null,
          batteryPercent: DeviceController._parseInt(data['battery']),
          isCharging: DeviceController._parseChargingFromGstat(
              Map<String, dynamic>.from(data)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> beginFirmwareUpgrade(String deviceId, String target,
      {required Future<String?> Function() prompt}) async {
    final link = value;
    if (_closed || upgrading || deviceId != device.id || link == null) {
      throw const ClipControlException('disconnected');
    }
    _upgrading = true;
    try {
      final ready = await _prepareUpgrade(link.createAtTransport(), target,
          prompt: prompt,
          stillConnected: () => !_closed && identical(value, link));
      _authorized = ready.authorized;
      return ready.current;
    } catch (_) {
      _upgrading = false;
      rethrow;
    }
  }

  static Future<bool> _canEnroll(AtTransport at) async {
    final id = (await _uploadCapabilities(at))?['device'];
    return id is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(id);
  }

  /// A previous update may have completed while the phone was away. The
  /// version alone cannot tell us whether this Clip supports enrollment.
  Future<bool> verifyExistingInstallation() async {
    final link = value;
    if (_closed || upgrading || link == null) return false;
    final ready = await _canEnroll(link.createAtTransport());
    if (!ready || _closed || !identical(value, link)) return false;
    await _release();
    return true;
  }

  @override
  Future<String> confirmFirmwareUpgrade(String deviceId, String target) async {
    if (_closed || deviceId != device.id || !upgrading) {
      throw const ClipControlException('link_changed');
    }
    await _release();
    final clock = Stopwatch()..start();
    while (!_closed && clock.elapsed < const Duration(seconds: 120)) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (_closed || !upgrading) break;
      SenseCraftVoiceConnection? fresh;
      try {
        fresh = await _client.connectByDeviceIdAndVerify(deviceId);
        if (fresh == null ||
            _closed ||
            fresh.device.remoteId.toString() != deviceId) {
          continue;
        }
        final at = fresh.createAtTransport();
        final actual =
            DeviceController._readFirmware(await at.send('AT+VERSION'));
        if (actual != target) continue;
        if (await _canEnroll(at) && !_closed) return actual;
      } catch (_) {
        // The bootloader may still be copying, or the old GATT table may be cached.
      } finally {
        if (fresh != null) await _drop(fresh);
      }
    }
    throw const ClipControlException('version_unverified');
  }

  @override
  Future<void> endFirmwareUpgrade(String deviceId) async {
    if (!upgrading || deviceId != device.id) return;
    _upgrading = false;
    final link = value;
    if (_authorized && link != null) {
      try {
        await ClipUploadControl(link.createAtTransport()).cancelUpgrade();
      } catch (_) {
        await _release();
      }
    }
    _authorized = false;
  }

  Future<void> _drop(SenseCraftVoiceConnection link) async {
    try {
      await _client.disconnect(link);
    } catch (_) {
      // A reset may already have closed this link.
    }
  }

  Future<void> _release() async {
    final link = _original;
    _original = null;
    if (link == null) return;
    if (!_closed) value = null;
    unawaited(_disconnect.cancel());
    await _drop(link);
  }

  @override
  void dispose() {
    _closed = true;
    unawaited(_release());
    super.dispose();
  }
}
