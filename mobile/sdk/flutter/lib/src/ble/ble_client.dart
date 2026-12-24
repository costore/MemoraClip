import 'dart:async';
import 'dart:io';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../at/at_transport.dart';
import '../utils/sdk_log.dart';
import 'ble_permissions.dart';
import 'ble_uuids.dart';
import 'mtu_manager.dart';

/// The optional upload relay is independent of the AT command queue.
/// Missing relay support must never prevent control or OTA.
class SenseCraftVoiceConnection {
  final BluetoothDevice device;
  final BluetoothCharacteristic commandRx;
  final BluetoothCharacteristic responseTx;
  final BluetoothCharacteristic? uploadRelay;
  final MtuManager mtu;

  /// BLE Battery Level (0x2A19) subscription stream when supported by the
  /// device. Values are clamped to `0..100`.
  final Stream<int>? batteryLevelStream;

  final BluetoothCharacteristic? _batteryCharacteristic;

  SenseCraftVoiceConnection({
    required this.device,
    required this.commandRx,
    required this.responseTx,
    this.uploadRelay,
    required this.mtu,
    this.batteryLevelStream,
    BluetoothCharacteristic? batteryCharacteristic,
  })  : _batteryCharacteristic = batteryCharacteristic,
        _control =
            AtTransport(commandRx: commandRx, responseTx: responseTx, mtu: mtu);

  // One queue from the initial probe until this physical link disconnects.
  final AtTransport _control;
  AtTransport createAtTransport() => _control;
}

/// Top-level entry point of the SDK.
///
/// Wraps `flutter_blue_plus` to scan for, connect to and disconnect from
/// SenseCraft Voice Clip devices. Use [SenseCraftVoiceConnection] with
/// [AtTransport] to send AT commands and receive status replies.
class SenseCraftVoiceClient {
  /// Live BLE scan results from the underlying stack.
  Stream<List<ScanResult>> get scanResults => FlutterBluePlus.scanResults;

  /// Whether the stack is currently scanning.
  Stream<bool> get isScanning => FlutterBluePlus.isScanning;

  /// Phone Bluetooth adapter state (on / off / turningOn / …).
  Stream<BluetoothAdapterState> get adapterState =>
      FlutterBluePlus.adapterState;

  /// Android only: show the system dialog to turn Bluetooth on.
  Future<void> turnOnAdapter() => FlutterBluePlus.turnOn();

  /// Latest adapter state (waits briefly if the stack still reports [BluetoothAdapterState.unknown]).
  Future<BluetoothAdapterState> getCurrentAdapterState() async {
    try {
      return await adapterState.first.timeout(const Duration(seconds: 2));
    } catch (_) {
      return BluetoothAdapterState.unknown;
    }
  }

  /// Start a BLE scan.
  ///
  /// By default the scan matches the `"Clip"` device-name keyword because
  /// some firmware does not advertise the custom AT service UUID. Set
  /// [filterByService] to `true` only when the target firmware is known to
  /// advertise that service.
  Future<void> startScan({
    Duration timeout = const Duration(seconds: 12),
    bool filterByService = false,
  }) async {
    final ok = await SenseCraftVoiceBlePermissions.ensureGranted();
    if (!ok) {
      throw StateError('Bluetooth permissions not granted');
    }

    // iOS: adapterState often starts "unknown"; wait for "on" before scan.
    if (Platform.isIOS) {
      try {
        final state = await FlutterBluePlus.adapterState
            .where((s) =>
                s == BluetoothAdapterState.on ||
                s == BluetoothAdapterState.unauthorized)
            .first
            .timeout(const Duration(seconds: 15));
        if (state == BluetoothAdapterState.unauthorized) {
          throw StateError('Bluetooth permission denied');
        }
        SdkLog.i('SenseCraftVoiceClient: iOS adapter ready (on)');
      } on TimeoutException {
        SdkLog.w(
          'SenseCraftVoiceClient: iOS adapter state timeout; '
          'attempting scan anyway',
        );
      }
    }

    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
    // Short settle time for the Android BLE stack.
    await Future<void>.delayed(const Duration(milliseconds: 200));

    if (filterByService) {
      await FlutterBluePlus.startScan(
        withServices: [SenseCraftVoiceBleUuids.clipAtService],
        androidScanMode: AndroidScanMode.lowLatency,
        timeout: timeout,
      );
      return;
    }

    await FlutterBluePlus.startScan(
      // Fallback: match by name keyword. Note: flutter_blue_plus on Android
      // restricts combining `withKeywords` with other filters.
      withKeywords: const ['Clip'],
      androidScanMode: AndroidScanMode.lowLatency,
      timeout: timeout,
    );
  }

  Future<void> stopScan() async {
    await FlutterBluePlus.stopScan();
  }

  /// Connect by device ID without scanning (fast path for reconnect).
  ///
  /// Returns `null` if direct connect fails (e.g. device out of range, or
  /// the platform requires a fresh scan first).
  Future<SenseCraftVoiceConnection?> connectByDeviceId(String deviceId) async {
    try {
      return await _connectDevice(BluetoothDevice.fromId(deviceId));
    } catch (e, st) {
      SdkLog.w('BLE direct connection failed', e.runtimeType, st);
      return null;
    }
  }

  /// Connect by device ID and verify the AT channel with `AT+GSTAT`.
  ///
  /// Returns `null` when the GATT link or AT probe fails.
  Future<SenseCraftVoiceConnection?> connectByDeviceIdAndVerify(
    String deviceId, {
    int attempts = 3,
    Duration retryGap = const Duration(milliseconds: 450),
    Duration verifyTimeout = const Duration(seconds: 4),
  }) async {
    final conn = await connectByDeviceId(deviceId);
    if (conn == null) return null;
    if (await verifyAtLinkReadyWithRetry(
      conn,
      attempts: attempts,
      gap: retryGap,
      timeout: verifyTimeout,
    )) {
      return conn;
    }
    await disconnect(conn);
    return null;
  }

  /// Connect to a previously-discovered scan result.
  Future<SenseCraftVoiceConnection> connect(ScanResult result) =>
      _connectDevice(result.device);

  // Discovery belongs to the connection attempt. A failed CCCD write or an
  // incomplete table just after reboot must release the GATT link as well.
  Future<SenseCraftVoiceConnection> _connectDevice(
      BluetoothDevice device) async {
    final manager = MtuManager(device);
    try {
      // Some Android devices prompt twice if MTU negotiation precedes bonding.
      await device.connect(mtu: Platform.isAndroid ? null : 512);
      await device.connectionState
          .firstWhere((s) => s == BluetoothConnectionState.connected)
          .timeout(const Duration(seconds: 8));
      await _ensureAndroidBonded(device);
      await manager.startListening();
      return await _buildConnection(device, manager);
    } catch (_) {
      try {
        await manager.dispose();
      } catch (_) {}
      try {
        await device.disconnect();
      } catch (_) {}
      rethrow;
    }
  }

  /// Connect to a scan result and verify the AT channel with `AT+GSTAT`.
  Future<SenseCraftVoiceConnection?> connectAndVerify(
    ScanResult result, {
    int attempts = 3,
    Duration retryGap = const Duration(milliseconds: 450),
    Duration verifyTimeout = const Duration(seconds: 4),
  }) async {
    final conn = await connect(result);
    if (await verifyAtLinkReadyWithRetry(
      conn,
      attempts: attempts,
      gap: retryGap,
      timeout: verifyTimeout,
    )) {
      return conn;
    }
    await disconnect(conn);
    return null;
  }

  /// Confirm that `AT+GSTAT` replies on the live link before handing control
  /// to higher-level session code.
  Future<bool> verifyAtLinkReady(
    SenseCraftVoiceConnection conn, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    try {
      final resp = await conn.createAtTransport().send(
            'AT+GSTAT',
            timeout: timeout,
          );
      final ok = resp['ok'] == true;
      if (!ok) {
        SdkLog.w('SenseCraftVoiceClient.verifyAtLinkReady: AT+GSTAT ok=false');
      }
      return ok;
    } catch (e, st) {
      SdkLog.w('SenseCraftVoiceClient.verifyAtLinkReady: ping failed', e, st);
      return false;
    }
  }

  /// Retry [verifyAtLinkReady] briefly before declaring a freshly connected
  /// link unusable.
  Future<bool> verifyAtLinkReadyWithRetry(
    SenseCraftVoiceConnection conn, {
    int attempts = 3,
    Duration gap = const Duration(milliseconds: 450),
    Duration timeout = const Duration(seconds: 4),
  }) async {
    for (var i = 0; i < attempts; i++) {
      if (await verifyAtLinkReady(conn, timeout: timeout)) return true;
      if (i < attempts - 1) {
        await Future<void>.delayed(gap);
      }
    }
    return false;
  }

  Future<SenseCraftVoiceConnection> _buildConnection(
    BluetoothDevice device,
    MtuManager mtuManager,
  ) async {
    // Conservative MTU: very large MTU causes link drops on some firmwares.
    await mtuManager.requestHighMtu();

    final services = await device.discoverServices();
    BluetoothCharacteristic? cmd;
    BluetoothCharacteristic? resp;
    BluetoothCharacteristic? relay;

    for (final s in services) {
      if (s.uuid == SenseCraftVoiceBleUuids.clipAtService) {
        for (final c in s.characteristics) {
          if (c.uuid == SenseCraftVoiceBleUuids.commandRxCharacteristic) {
            cmd = c;
          }
          if (c.uuid == SenseCraftVoiceBleUuids.uploadRelayCharacteristic &&
              c.properties.notify && c.properties.writeWithoutResponse) {
            relay = c;
          }
          if (c.uuid == SenseCraftVoiceBleUuids.responseTxCharacteristic) {
            resp = c;
          }
        }
      }
    }

    if (cmd == null || resp == null) {
      throw StateError('Clip AT characteristics not found on device');
    }

    // Some Android stacks (incl. Huawei) return GATT 133 on the first CCCD write;
    // retry after a short settle before tearing down the link.
    if (Platform.isAndroid) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    await _setNotifyWithRetry(resp, true, label: 'responseTx');
    await _requestAndroidHighConnectionPriority(device);

    Stream<int>? batteryStream;
    BluetoothCharacteristic? batteryChar;
    for (final s in services) {
      if (s.uuid == SenseCraftVoiceBleUuids.batteryService) {
        for (final c in s.characteristics) {
          if (c.uuid == SenseCraftVoiceBleUuids.batteryLevelCharacteristic) {
            batteryChar = c;
            break;
          }
        }
        break;
      }
    }
    if (batteryChar != null) {
      try {
        await batteryChar.setNotifyValue(true);
        batteryStream = batteryChar.lastValueStream
            .where((v) => v.isNotEmpty)
            .map((v) => v[0].clamp(0, 100));
        await batteryChar.read();
        SdkLog.i('BLE battery service subscribed');
      } catch (e) {
        SdkLog.w('BLE battery subscribe failed', e, StackTrace.current);
        batteryChar = null;
      }
    }

    _logLinkSnapshot(
      device: device,
      mtu: mtuManager,
      cmd: cmd,
      resp: resp,
      discoveredServicesCount: services.length,
    );
    _logRssiAfterConnect(device);

    return SenseCraftVoiceConnection(
      device: device,
      commandRx: cmd,
      responseTx: resp,
      uploadRelay: relay,
      mtu: mtuManager,
      batteryLevelStream: batteryStream,
      batteryCharacteristic: batteryChar,
    );
  }

  Future<void> disconnect(SenseCraftVoiceConnection conn) async {
    try {
      await conn.mtu.dispose();
      await conn.responseTx.setNotifyValue(false);
      final bc = conn._batteryCharacteristic;
      if (bc != null) {
        try {
          await bc.setNotifyValue(false);
        } catch (_) {}
      }
    } catch (_) {}
    await conn.device.disconnect();
  }
}

/// Android requires a bond for encrypted GATT operations. A failure here
/// must never silently forget the existing pairing after an update.
///
/// Clip firmware sends an SMP Security Request after connect, which already
/// shows the system pairing-code dialog. Calling [BluetoothDevice.createBond]
/// in that window produces a *second* pairing-code dialog — especially on OEMs
/// that keep [BluetoothBondState] at `none` until the user confirms.
///
/// Strategy: wait for peripheral-initiated bonding to finish first; only if it
/// never completes do we call createBond once (MIUI / stacks that never auto-pair).
Future<void> _ensureAndroidBonded(BluetoothDevice device) async {
  if (!Platform.isAndroid) return;

  var current = await _readAndroidBondState(device);

  if (current == BluetoothBondState.bonded) {
    SdkLog.i('BLE bond: already bonded remoteId=${device.remoteId}');
    await _reconnectAndroidGattIfNeeded(device);
    return;
  }

  SdkLog.i(
    'BLE bond: waiting for peripheral-initiated pairing (no createBond yet) '
    'remoteId=${device.remoteId}',
  );
  final autoBonded = await _waitForAndroidBondedPreferAuto(device);
  if (autoBonded) {
    SdkLog.i(
      'BLE bond: bonded without createBond remoteId=${device.remoteId}',
    );
    await _reconnectAndroidGattIfNeeded(device);
    return;
  }

  current = await _readAndroidBondState(device);
  if (current == BluetoothBondState.bonded) {
    await _reconnectAndroidGattIfNeeded(device);
    return;
  }
  if (current == BluetoothBondState.bonding) {
    await _awaitAndroidBondedLogged(device);
    await _reconnectAndroidGattIfNeeded(device);
    return;
  }

  // Still none: stack never completed auto-pair. One explicit attempt only.
  if (device.isDisconnected) {
    SdkLog.w(
      'BLE bond: link down before createBond; reconnecting '
      'remoteId=${device.remoteId}',
    );
    try {
      await _waitAndroidConnected(device);
    } catch (e, st) {
      SdkLog.w('BLE bond: reconnect before createBond failed', e, st);
      return;
    }
    current = await _readAndroidBondState(device);
    if (current == BluetoothBondState.bonded) {
      return;
    }
    if (current == BluetoothBondState.bonding) {
      await _awaitAndroidBondedLogged(device);
      await _reconnectAndroidGattIfNeeded(device);
      return;
    }
  }

  SdkLog.i(
    'BLE bond: createBond once (auto-pair did not complete) '
    'remoteId=${device.remoteId}',
  );
  await device.createBond(timeout: 90);
  SdkLog.i('BLE bond: createBond ok remoteId=${device.remoteId}');
  await _reconnectAndroidGattIfNeeded(device);
}

/// Waits for [BluetoothBondState.bonded] from peripheral/stack-initiated SMP.
///
/// Many OEMs show the pairing-code UI while state remains [BluetoothBondState.none]
/// until confirm — so we must wait for `bonded`, not only for `bonding`.
/// Returns `false` when auto-pair did not finish in time (caller may createBond).
Future<bool> _waitForAndroidBondedPreferAuto(BluetoothDevice device) async {
  if (await _readAndroidBondState(device) == BluetoothBondState.bonded) {
    return true;
  }

  final bonded = Completer<void>();
  var sawBonding = false;
  var transitions = 0;
  var last = DateTime.now();
  final startedAt = last;
  BluetoothBondState? lastState;

  final sub = device.bondState.listen((s) {
    final now = DateTime.now();
    final deltaMs = now.difference(last).inMilliseconds;
    last = now;
    transitions++;
    lastState = s;
    SdkLog.i(
      'BLE bond transition #$transitions: $s (+${deltaMs}ms) '
      'remoteId=${device.remoteId}',
    );
    if (s == BluetoothBondState.bonding) {
      sawBonding = true;
    }
    if (s == BluetoothBondState.bonded && !bonded.isCompleted) {
      bonded.complete();
    }
  });

  var ok = false;
  try {
    // Phase 1: cover "dialog visible, state still none until user confirms".
    try {
      await bonded.future.timeout(const Duration(seconds: 20));
      ok = true;
      return true;
    } on TimeoutException {
      if (!sawBonding) {
        SdkLog.i(
          'BLE bond: no bonded within 20s and never saw bonding — '
          'auto-pair likely absent remoteId=${device.remoteId}',
        );
        return false;
      }
      SdkLog.i(
        'BLE bond: saw bonding but not bonded yet; extending wait '
        'remoteId=${device.remoteId}',
      );
    }

    // Phase 2: user still confirming after bonding state appeared.
    try {
      await bonded.future.timeout(const Duration(seconds: 70));
      ok = true;
      return true;
    } on TimeoutException {
      SdkLog.w(
        'BLE bond: timed out waiting for bonded after bonding '
        'remoteId=${device.remoteId}',
      );
      return false;
    }
  } finally {
    await sub.cancel();
    final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
    SdkLog.i(
      'BLE bond wait summary: ok=$ok createBond=false '
      'transitions=$transitions sawBonding=$sawBonding '
      'lastState=${lastState ?? 'n/a'} elapsedMs=$elapsedMs '
      'remoteId=${device.remoteId}',
    );
  }
}

/// Waits for [device] to reach [BluetoothBondState.bonded] while logging every
/// intermediate transition with the elapsed time between them. The transition
/// trace is the evidence we hand to firmware when the user reports "two system
/// pairing dialogs": a single clean pairing is `bonding -> bonded`, whereas a
/// firmware that re-issues SMP shows `bonding -> none -> bonding -> bonded`
/// (each `none -> bonding` flip is a fresh system dialog).
Future<void> _awaitAndroidBondedLogged(
  BluetoothDevice device, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final completer = Completer<void>();
  var last = DateTime.now();
  var transitions = 0;
  late final StreamSubscription<BluetoothBondState> sub;
  sub = device.bondState.listen((s) {
    final now = DateTime.now();
    final deltaMs = now.difference(last).inMilliseconds;
    last = now;
    transitions++;
    SdkLog.i(
      'BLE bond transition #$transitions: $s (+${deltaMs}ms) '
      'remoteId=${device.remoteId}',
    );
    if (s == BluetoothBondState.bonded && !completer.isCompleted) {
      completer.complete();
    }
  });
  try {
    await completer.future.timeout(timeout);
    if (transitions > 2) {
      SdkLog.w(
        'BLE bond: completed but observed $transitions state transitions — '
        'peripheral likely re-ran SMP (extra system pairing dialog). This is a '
        'firmware-side issue, not the app. remoteId=${device.remoteId}',
      );
    } else {
      SdkLog.i('BLE bond: pairing completed remoteId=${device.remoteId}');
    }
  } catch (e, st) {
    SdkLog.w('BLE bond: wait for bonding failed', e, st);
  } finally {
    await sub.cancel();
  }
}

Future<void> _waitAndroidConnected(
  BluetoothDevice device, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  if (!device.isDisconnected) return;
  await device.connect(timeout: timeout);
  await device.connectionState
      .where((s) => s == BluetoothConnectionState.connected)
      .first
      .timeout(timeout);
  if (Platform.isAndroid) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

Future<void> _reconnectAndroidGattIfNeeded(BluetoothDevice device) async {
  if (!Platform.isAndroid) return;
  if (!device.isDisconnected) return;
  SdkLog.i(
    'BLE bond: reconnecting GATT after bond transition remoteId=${device.remoteId}',
  );
  await _waitAndroidConnected(device);
}

Future<BluetoothBondState> _readAndroidBondState(BluetoothDevice device) async {
  try {
    return await device.bondState.first.timeout(const Duration(seconds: 3));
  } catch (_) {
    return BluetoothBondState.none;
  }
}

/// Retry transient CCCD errors without touching the OS pairing.
Future<void> _setNotifyWithRetry(
  BluetoothCharacteristic characteristic,
  bool enable, {
  required String label,
  int maxAttempts = 3,
}) async {
  Object? lastError;
  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      await characteristic.setNotifyValue(enable);
      if (attempt > 1) {
        SdkLog.i(
          'BLE setNotifyValue($enable) $label succeeded on attempt $attempt',
        );
      }
      return;
    } catch (e, st) {
      lastError = e;
      if (attempt >= maxAttempts) break;
      SdkLog.w(
        'BLE setNotifyValue($enable) $label attempt $attempt/$maxAttempts failed',
        e,
        st,
      );
      await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
    }
  }
  Error.throwWithStackTrace(
    lastError ?? StateError('setNotifyValue failed for $label'),
    StackTrace.current,
  );
}

Future<void> _requestAndroidHighConnectionPriority(
  BluetoothDevice device,
) async {
  if (!Platform.isAndroid) return;
  try {
    await device.requestConnectionPriority(
      connectionPriorityRequest: ConnectionPriority.high,
    );
    SdkLog.i(
      'BLE: requestConnectionPriority(high) sent (Android) — '
      'stack may use shorter conn interval; peripheral can reject',
    );
  } catch (e, st) {
    SdkLog.w('BLE: requestConnectionPriority(high) failed', e, st);
  }
}

void _logLinkSnapshot({
  required BluetoothDevice device,
  required MtuManager mtu,
  required BluetoothCharacteristic cmd,
  required BluetoothCharacteristic resp,
  required int discoveredServicesCount,
}) {
  final os = Platform.isIOS
      ? 'iOS'
      : Platform.isAndroid
          ? 'Android'
          : Platform.operatingSystem;
  final pc = cmd.properties;
  final pr = resp.properties;
  SdkLog.i(
    'BLE Clip link: os=$os remoteId=${device.remoteId} '
    'name="${device.platformName}" connected=${device.isConnected} '
    'mtuManager=${mtu.mtu} mtuFbpNow=${device.mtuNow} '
    'attPayload~${mtu.payloadSize}B gattServices=$discoveredServicesCount | '
    'commandRx write=${pc.write} writeWithoutResp=${pc.writeWithoutResponse} '
    'read=${pc.read} | responseTx notify=${pr.notify} indicate=${pr.indicate}',
  );
}

void _logRssiAfterConnect(BluetoothDevice device) {
  Future<void>(() async {
    try {
      final rssi = await device.readRssi(timeout: 8);
      SdkLog.i(
        'BLE link RSSI: $rssi dBm remoteId=${device.remoteId} '
        '(mtuFbpNow=${device.mtuNow} for cross-check)',
      );
    } catch (e, st) {
      SdkLog.w('BLE link RSSI: read failed', e, st);
    }
  });
}
