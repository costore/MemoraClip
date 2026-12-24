import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

const _id = '36906fef-812e-44d1-a656-23621a706c55';
const _service = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const _cmd = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
const _resp = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
const _legacy = [
  '6e400004-b5a3-f393-e0a9-e50e24dcca9e',
  '6e400005-b5a3-f393-e0a9-e50e24dcca9e',
];
const _ok = {'success': 1, 'error_code': 0, 'error_string': ''};

/// Feed real FlutterBluePlus discovery, CCCD and AT code through its platform
/// boundary. A single OS peer changes its GATT table when it restarts.
final class _Radio extends FlutterBluePlusPlatform {
  final _events = StreamController<Object>.broadcast();
  Stream<T> _of<T>() => _events.stream.where((e) => e is T).cast<T>();
  final subscribed = <Guid>[];
  final commands = <String>[];
  final rx = <Guid>[];
  List<String> characteristics = [_cmd, _resp];
  int discoveries = 0;
  int disconnects = 0;
  bool connected = false;
  bool inFlight = false;
  bool overlapped = false;
  bool denyProbe = false;
  bool dropDuringWrite = false;

  void reset() {
    characteristics = [_cmd, _resp];
    commands.clear();
    subscribed.clear();
    rx.clear();
    discoveries = disconnects = 0;
    dropDuringWrite = denyProbe = inFlight = overlapped = false;
  }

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
  @override
  Stream<BmCharacteristicData> get onCharacteristicReceived =>
      _of<BmCharacteristicData>()
          .where((m) => m.characteristicUuid == Guid(_resp));
  @override
  Stream<BmCharacteristicData> get onCharacteristicWritten =>
      _of<BmCharacteristicData>()
          .where((m) => m.characteristicUuid == Guid(_cmd));
  @override
  Future<BmBluetoothAdapterState> getAdapterState(
          BmBluetoothAdapterStateRequest request) async =>
      BmBluetoothAdapterState(adapterState: BmAdapterStateEnum.on);

  void _link(bool up) {
    connected = up;
    _events.add(BmConnectionStateResponse.fromMap(
        {'remote_id': _id, 'connection_state': up ? 1 : 0}));
  }

  @override
  Future<bool> connect(BmConnectRequest request) async {
    _link(true);
    _events.add(
        BmMtuChangedResponse.fromMap({..._ok, 'remote_id': _id, 'mtu': 23}));
    return true;
  }

  @override
  Future<bool> disconnect(BmDisconnectRequest request) async {
    if (!connected) return false;
    disconnects++;
    _link(false);
    return true;
  }

  @override
  Future<bool> readRssi(BmReadRssiRequest request) async {
    _events
        .add(BmReadRssiResult.fromMap({..._ok, 'remote_id': _id, 'rssi': -45}));
    return true;
  }

  Map<String, dynamic> _char(String uuid) => {
        'remote_id': _id,
        'service_uuid': _service,
        'characteristic_uuid': uuid,
        'instance_id': 0
      };
  @override
  Future<bool> discoverServices(BmDiscoverServicesRequest request) async {
    discoveries++;
    _events.add(BmDiscoverServicesResult.fromMap({
      ..._ok,
      'remote_id': _id,
      'services': [
        {
          'remote_id': _id,
          'service_uuid': _service,
          'characteristics': [
            for (final uuid in characteristics)
              {
                ..._char(uuid),
                'descriptors': [
                  if (uuid != _cmd) {..._char(uuid), 'descriptor_uuid': '2902'}
                ],
                'properties': {
                  'broadcast': 0,
                  'read': 0,
                  'write': 0,
                  'indicate': 0,
                  'write_without_response': uuid == _cmd ? 1 : 0,
                  'notify': uuid != _cmd ? 1 : 0,
                  'authenticated_signed_writes': 0,
                  'extended_properties': 0,
                  'notify_encryption_required': 0,
                  'indicate_encryption_required': 0
                }
              }
          ]
        }
      ]
    }));
    return true;
  }

  @override
  Future<bool> setNotifyValue(BmSetNotifyValueRequest request) async {
    if (request.enable) subscribed.add(request.characteristicUuid);
    _events.add(BmDescriptorData.fromMap({
      ...request.toMap(),
      ..._ok,
      'descriptor_uuid': '2902',
      'value': Uint8List.fromList([request.enable ? 1 : 0, 0])
    }));
    return true;
  }

  @override
  Future<bool> writeCharacteristic(BmWriteCharacteristicRequest request) async {
    rx.add(request.characteristicUuid);
    final cmd = utf8.decode(request.value);
    commands.add(cmd);
    if (inFlight) overlapped = true;
    inFlight = true;
    _events.add(BmCharacteristicData.fromMap({...request.toMap(), ..._ok}));
    if (dropDuringWrite) {
      _link(false);
      inFlight = false;
      return true;
    }
    final reply = cmd == 'AT+GSTAT'
        ? '{"ok":${!denyProbe},"cmd":"GSTAT","data":{"state":"IDLE","battery":90,"recording":false}}'
        : '{"ok":true,"cmd":"VERSION","firmware":"1.1.0"}';
    Timer(const Duration(milliseconds: 5), () {
      inFlight = false;
      for (final part in [reply.substring(0, 4), reply.substring(4)]) {
        _events.add(BmCharacteristicData.fromMap({
          ..._ok,
          ..._char(_resp),
          'value': Uint8List.fromList(utf8.encode(part))
        }));
      }
    });
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final radio = _Radio();
  final sdk = SenseCraftVoiceClient();
  final scan = ScanResult(
      device: BluetoothDevice.fromId(_id),
      rssi: -45,
      timeStamp: DateTime.now(),
      advertisementData: AdvertisementData(
          advName: 'Clip',
          txPowerLevel: null,
          appearance: null,
          connectable: true,
          manufacturerData: const {},
          serviceData: const {},
          serviceUuids: const []));
  setUpAll(() {
    FlutterBluePlusPlatform.instance = radio;
  });
  setUp(radio.reset);
  tearDown(() async {
    if (radio.connected) await scan.device.disconnect();
  });
  test('Zephyr mcumgr SMP service and characteristic are paired', () {
    expect(SenseCraftVoiceBleUuids.smpService,
        Guid('8D53DC1D-1DB7-4CD3-868B-8A527460AA84'));
    expect(SenseCraftVoiceBleUuids.smpCharacteristic,
        Guid('DA2E7828-FBCE-4E01-AE9E-261174997C48'));
  });
  test('1.0 scan and control-only reconnect after OTA ignore 004 and 005',
      () async {
    radio.characteristics = [_cmd, _resp, ..._legacy];
    final first = await sdk.connectAndVerify(scan, attempts: 1);
    expect(first, isNotNull);
    final at = first!.createAtTransport();
    expect(first.createAtTransport(), same(at));
    for (final blocked in [
      'AT+DOWNLOAD',
      'AT+AP=A',
      'AT+CFG=B,P,64',
      'AT+RTC',
      'AT+VIS',
      'AT+UDP?',
      'AT+LIST'
    ]) {
      await expectLater(at.send(blocked), throwsUnsupportedError);
    }
    final staleReplies = <Map<String, dynamic>>[];
    final listener = at.jsonMessages.listen(staleReplies.add);
    await sdk.disconnect(first);
    radio.characteristics = [_cmd, _resp];
    final next = await sdk.connectByDeviceIdAndVerify(_id, attempts: 1);
    expect(next, isNotNull);
    final replies = await Future.wait([
      next!.createAtTransport().send('AT+VERSION'),
      next.createAtTransport().send('AT+GSTAT')
    ]);
    expect(replies.first['firmware'], '1.1.0');
    expect(staleReplies, isEmpty);
    await listener.cancel();
    await expectLater(at.send('AT+VERSION'), throwsStateError);
    expect(radio.connected, isTrue);
    expect(radio.overlapped, isFalse);
    expect(radio.commands, ['AT+GSTAT', 'AT+GSTAT', 'AT+VERSION', 'AT+GSTAT']);
    expect(radio.rx, everyElement(Guid(_cmd)));
    expect(radio.discoveries, 2);
    expect(radio.subscribed, [Guid(_resp), Guid(_resp)]);
    await sdk.disconnect(next);
    expect(radio.disconnects, 2);
  });
  test(
      'missing control notify on direct reconnect releases link and permits rediscovery',
      () async {
    radio.characteristics = [_cmd, ..._legacy];
    expect(await sdk.connectByDeviceId(_id), isNull);
    expect(radio.disconnects, 1);
    expect(radio.subscribed, isEmpty);
    radio.characteristics = [_cmd, _resp];
    final next = await sdk.connectByDeviceIdAndVerify(_id, attempts: 1);
    expect(next, isNotNull);
    expect(radio.discoveries, 2);
    await sdk.disconnect(next!);
  });
  test('scan discovery error also releases the failed link', () async {
    radio.characteristics = [_resp, ..._legacy];
    await expectLater(sdk.connect(scan), throwsStateError);
    expect(radio.subscribed, isEmpty);
    expect(radio.disconnects, 1);
  });
  test('an unexpected disconnect cancels outstanding and queued AT operations',
      () async {
    final conn = await sdk.connect(scan);
    final link = conn.createAtTransport();
    radio.dropDuringWrite = true;
    await Future.wait([
      expectLater(link.send('AT+VERSION'), throwsStateError),
      expectLater(link.send('AT+GSTAT'), throwsStateError),
    ]).timeout(const Duration(seconds: 2));
    expect(radio.commands, ['AT+VERSION']);
    expect(radio.connected, isFalse);
    radio.dropDuringWrite = false;
    final fresh = await sdk.connectByDeviceIdAndVerify(_id, attempts: 1);
    expect(fresh, isNotNull);
    expect(radio.commands, ['AT+VERSION', 'AT+GSTAT']);
    await sdk.disconnect(fresh!);
  });
  test('failed control probe does not retain a GATT connection', () async {
    radio.denyProbe = true;
    expect(await sdk.connectByDeviceIdAndVerify(_id, attempts: 1), isNull);
    expect(radio.disconnects, 1);
  });
}
