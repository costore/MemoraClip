import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart'
    show SenseCraftVoiceClient, SenseCraftVoiceConnection;

/// A debug-only FlutterBluePlus backend. All discovery, writes and notifications
/// are backed by CoreBluetooth on the host. No generated AT replies.
final class ClipSimulatorBridge extends FlutterBluePlusPlatform {
  ClipSimulatorBridge._(this._socket) {
    _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_receive, onDone: _closed, onError: (_) => _closed());
  }

  static final diagnostic = ValueNotifier<String>('');
  static bool get installed =>
      kDebugMode &&
      const bool.fromEnvironment('CLIP_SIM_BRIDGE') &&
      FlutterBluePlusPlatform.instance is ClipSimulatorBridge;

  static bool _testing = false;
  static String? _verifiedRemote;

  /// One opportunity per explicit debug probe. Never retry an intentional
  /// disconnect, switch a live link or scan for a different device.
  static String? takeVerifiedRemote() {
    if (!installed || _testing) return null;
    final id = _verifiedRemote;
    _verifiedRemote = null;
    return id;
  }

  static bool _provision = false;
  static bool _record = false;
  static bool get allowRecording => !installed || _record;
  static Map<String, bool> _packages = const {};
  static Map<String, bool> get packages => installed ? _packages : const {};
  static bool approved(String path) => !installed || _packages[path] == true;
  static bool get allowConfiguration => !installed || _provision;
  void Function(int, int)? _progress;

  static Future<void> upgrade(
      String id, List<String> hashes, void Function(int, int) progress) async {
    if (!installed) throw StateError('Simulator bridge unavailable');
    final bridge = FlutterBluePlusPlatform.instance as ClipSimulatorBridge;
    if (bridge._connected != id || bridge._progress != null) {
      throw StateError('Expected a single connected Clip');
    }
    bridge._progress = progress;
    try {
      await bridge._call('ota', {'id': id, 'hashes': hashes});
    } finally {
      bridge._progress = null;
    }
  }

  /// An opt-in, read-only smoke test in the existing Runner. No account,
  /// SD access, pairing reset, network credentials or audio data are needed.
  static Future<void> probe() async {
    if (!installed || _testing) return;
    _testing = true;
    _verifiedRemote = null;
    final client = SenseCraftVoiceClient();
    SenseCraftVoiceConnection? conn;
    var phase = 'scan';
    void status(String value) {
      diagnostic.value = value;
      stderr.writeln('Clip Simulator: $value');
    }

    try {
      status('Scanning via Mac Bluetooth…');
      await client.startScan();
      final result = (await client.scanResults
              .where((devices) => devices.isNotEmpty)
              .first
              .timeout(const Duration(seconds: 15)))
          .first;
      await client.stopScan();
      phase = 'connect';
      status('Clip detected · ${result.rssi} dBm · Connecting…');
      conn = await client.connect(result);
      phase = 'version';
      final reply = await conn.createAtTransport().send('AT+VERSION');
      final nested = reply['data'];
      final version =
          reply['firmware'] ?? (nested is Map ? nested['firmware'] : null);
      if (reply['ok'] != true ||
          version is! String ||
          !RegExp(r'^[a-zA-Z0-9.+_-]{1,32}$').hasMatch(version)) {
        throw const FormatException('Bad version');
      }
      _verifiedRemote = conn.device.remoteId.str;
      status('Clip · v$version · MTU ${conn.mtu.mtu} · Verified');
    } catch (e) {
      if (e.toString().contains('Stale Mac pairing')) {
        status('Clip detected · Mac pairing expired (14)');
      } else {
        status('Clip $phase failed · ${e.runtimeType}');
      }
    } finally {
      try {
        await client.stopScan();
        if (conn != null) await client.disconnect(conn);
      } catch (_) {}
      _testing = false;
    }
  }

  static Future<void> installIfRequested() async {
    if (!kDebugMode ||
        !const bool.fromEnvironment('CLIP_SIM_BRIDGE') ||
        !Platform.isIOS) {
      return;
    }
    // dart:io on iOS omits simulator environment variables. Check the
    // simulator sandbox, then require the per-install trust file.
    final cache = await getTemporaryDirectory();
    if (!cache.path.contains('/CoreSimulator/Devices/')) return;
    final file = File.fromUri(cache.uri.resolve('clip-bridge.json'));
    if (!await file.exists()) {
      stderr.writeln('Clip Simulator bridge has no rendezvous file');
      return;
    }
    var step = 'read';
    try {
      final config = jsonDecode(await file.readAsString()) as Map;
      step = 'trust';
      final context = SecurityContext(withTrustedRoots: false);
      final anchor = config['cert'] as String;
      try {
        context.setTrustedCertificatesBytes(base64Decode(anchor));
      } on TlsException {
        // Some Simulator engine versions expect PEM, others a single DER.
        // Both paths install the exact same private CA, no platform roots.
        context.setTrustedCertificatesBytes(ascii.encode(
            '-----BEGIN CERTIFICATE-----\n$anchor\n-----END CERTIFICATE-----\n'));
      }
      step = 'handshake';
      final socket = await SecureSocket.connect(
        '127.0.0.1',
        config['port'] as int,
        context: context,
        timeout: const Duration(seconds: 4),
      );
      socket.writeln(config['token']);
      final packages = <String, bool>{};
      for (final package in config['packages'] as List? ?? const []) {
        final relative = package['file'] as String;
        if (!RegExp(
                r'^clip-ota-[A-Za-z0-9_-]+/clip-\d+\.\d+\.\d+-\d+\.(bin|zip)$')
            .hasMatch(relative)) {
          throw const FormatException('Invalid firmware path');
        }
        packages[File.fromUri(cache.uri.resolve(relative)).path] =
            package['enabled'] == true;
      }
      _packages = Map.unmodifiable(packages);
      _provision = config['provision'] == true;
      _record = config['record'] == true;
      FlutterBluePlusPlatform.instance = ClipSimulatorBridge._(socket);
      stderr.writeln('Clip Simulator using Mac Bluetooth');
      diagnostic.value = 'Test Clip via Mac Bluetooth';
      if (config['probe'] == true) {
        unawaited(probe());
      }
    } catch (e) {
      stderr
          .writeln('Clip Simulator bridge failed at $step (${e.runtimeType})');
    }
  }

  static const _service = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const _cmd = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const _resp = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  final SecureSocket _socket;
  final _events = StreamController<Object>.broadcast();
  final _pending = <int, Completer<dynamic>>{};
  int _sequence = 0;
  String? _connected;
  bool _alive = true;

  Stream<T> _of<T>() => _events.stream.where((e) => e is T).cast<T>();

  @override
  Stream<BmBluetoothAdapterState> get onAdapterStateChanged => _of();
  @override
  Stream<BmScanResponse> get onScanResponse => _of();
  @override
  Stream<BmConnectionStateResponse> get onConnectionStateChanged => _of();
  @override
  Stream<BmDiscoverServicesResult> get onDiscoveredServices => _of();
  @override
  Stream<BmMtuChangedResponse> get onMtuChanged => _of();
  @override
  Stream<BmReadRssiResult> get onReadRssi => _of();
  @override
  Stream<BmDescriptorData> get onDescriptorWritten => _of();

  // Distinct streams: writes must never satisfy an AT response waiter.
  @override
  Stream<BmCharacteristicData> get onCharacteristicReceived =>
      _of<BmCharacteristicData>()
          .where((e) => e.characteristicUuid == Guid(_resp));
  @override
  Stream<BmCharacteristicData> get onCharacteristicWritten =>
      _of<BmCharacteristicData>()
          .where((e) => e.characteristicUuid == Guid(_cmd));

  void _closed() {
    if (!_alive) return;
    _alive = false;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('Mac bridge closed'));
    }
    _pending.clear();
    if (_connected != null) _connection(_connected!, false);
    _events.add(BmBluetoothAdapterState(adapterState: BmAdapterStateEnum.off));
  }

  Future<dynamic> _call(String op, [Map<dynamic, dynamic>? data]) async {
    if (!_alive) throw StateError('Mac bridge closed');
    final seq = ++_sequence;
    final c = Completer<dynamic>();
    _pending[seq] = c;
    try {
      _socket.writeln(jsonEncode({'op': op, 'seq': seq, ...?data}));
      return await c.future.timeout(op == 'ota'
          ? const Duration(minutes: 20)
          : const Duration(seconds: 27));
    } finally {
      _pending.remove(seq);
    }
  }

  static const _ok = {'success': 1, 'error_code': 0, 'error_string': ''};
  Map<String, dynamic> _characteristic(String id, String uuid) => {
        'remote_id': id,
        'service_uuid': _service,
        'characteristic_uuid': uuid,
        'instance_id': 0,
      };

  void _connection(String id, bool up) {
    _connected = up ? id : null;
    _events.add(BmConnectionStateResponse.fromMap({
      'remote_id': id,
      'connection_state': up ? 1 : 0,
    }));
  }

  void _receive(String line) {
    final m = jsonDecode(line) as Map;
    final seq = m['seq'];
    if (seq != null) {
      final c = _pending.remove(seq);
      if (m['error'] != null) {
        c?.completeError(StateError(m['error'] as String));
      } else {
        c?.complete(m['data']);
      }
      return;
    }
    final id = m['id'] as String;
    switch (m['event']) {
      case 'ota':
        if (id == _connected) {
          _progress?.call(m['sent'] as int, m['total'] as int);
        }
      case 'scan':
        _events.add(BmScanResponse.fromMap({
          'advertisements': [
            {
              'remote_id': id,
              'adv_name': m['name'],
              'platform_name': m['name'],
              'connectable': 1,
              'rssi': m['rssi'],
              'service_uuids': m['uuids'],
            }
          ]
        }));
      case 'notify':
        if (_connected != id) return;
        _events.add(BmCharacteristicData.fromMap({
          ..._characteristic(id, _resp),
          ..._ok,
          'value': Uint8List.fromList((m['value'] as List).cast<int>()),
        }));
      case 'disconnected':
        if (id == _connected) _connection(id, false);
    }
  }

  @override
  Future<BmBluetoothAdapterState> getAdapterState(
          BmBluetoothAdapterStateRequest request) async =>
      BmBluetoothAdapterState(
          adapterState:
              _alive ? BmAdapterStateEnum.on : BmAdapterStateEnum.off);

  @override
  Future<bool> isSupported(BmIsSupportedRequest request) async => _alive;

  @override
  Future<bool> startScan(BmScanSettings request) async =>
      await _call('scan') == true;
  @override
  Future<bool> stopScan(BmStopScanRequest request) async =>
      await _call('stop') == true;

  @override
  Future<bool> connect(BmConnectRequest request) async {
    final id = request.remoteId.str;
    if (id == _connected) return false;
    final mtu = await _call('connect', {'id': id});
    _connection(id, true);
    _events.add(BmMtuChangedResponse.fromMap({
      ..._ok,
      'remote_id': id,
      'mtu': mtu,
    }));
    return true;
  }

  @override
  Future<bool> disconnect(BmDisconnectRequest request) async {
    if (_connected != request.remoteId.str) return false;
    await _call('disconnect');
    if (_connected != null) _connection(request.remoteId.str, false);
    return true;
  }

  @override
  Future<bool> discoverServices(BmDiscoverServicesRequest request) async {
    final id = request.remoteId.str;
    final uuids = await _call('discover', {'id': id}) as List;
    _events.add(BmDiscoverServicesResult.fromMap({
      ..._ok,
      'remote_id': id,
      'services': [
        {
          'remote_id': id,
          'service_uuid': _service,
          'characteristics': [
            for (final uuid in uuids.cast<String>())
              {
                ..._characteristic(id, uuid),
                'descriptors': [
                  if (uuid == _resp)
                    {..._characteristic(id, uuid), 'descriptor_uuid': '2902'}
                ],
                'properties': {
                  'broadcast': 0,
                  'read': 0,
                  'write': 0,
                  'indicate': 0,
                  'write_without_response': uuid == _cmd ? 1 : 0,
                  'notify': uuid == _resp ? 1 : 0,
                  'authenticated_signed_writes': 0,
                  'extended_properties': 0,
                  'notify_encryption_required': 0,
                  'indicate_encryption_required': 0,
                }
              }
          ],
        }
      ]
    }));
    return true;
  }

  @override
  Future<bool> setNotifyValue(BmSetNotifyValueRequest request) async {
    if (request.characteristicUuid != Guid(_resp)) {
      throw UnsupportedError('Only control responses may be subscribed');
    }
    await _call(
        'notify', {'id': request.remoteId.str, 'enable': request.enable});
    _events.add(BmDescriptorData.fromMap({
      ...request.toMap(),
      ..._ok,
      'descriptor_uuid': '2902',
      'value': Uint8List.fromList([request.enable ? 1 : 0, 0]),
    }));
    return true;
  }

  @override
  Future<bool> writeCharacteristic(BmWriteCharacteristicRequest request) async {
    if (request.characteristicUuid != Guid(_cmd)) {
      throw UnsupportedError('Control only');
    }
    await _call('write', {'id': request.remoteId.str, 'value': request.value});
    _events.add(BmCharacteristicData.fromMap({...request.toMap(), ..._ok}));
    return true;
  }

  @override
  Future<bool> readRssi(BmReadRssiRequest request) async {
    final id = request.remoteId.str;
    final rssi = await _call('rssi', {'id': id});
    _events
        .add(BmReadRssiResult.fromMap({..._ok, 'remote_id': id, 'rssi': rssi}));
    return true;
  }
}
