import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_registration.dart';
import 'package:shared_preferences/shared_preferences.dart';

const a = '0123456789abcdef';
const b = '1123456789abcdef';
const c = '2123456789abcdef';

class _Server extends ClipManagement {
  _Server(String host)
      : super(ClipManagement.controllerAccount, Uri.parse(host));
  final calls = <String>[];
  final errors = <String, String>{};
  Completer<void>? delay;
  @override
  Future<void> register(String id) async {
    calls.add(id);
    await delay?.future;
    if (errors[id] case final code?) throw ManagementError(code);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
      'changing server registers every known hardware ID including offline, a BLE UUID alone waits',
      () async {
    final rows = <String, String?>{
      'ble-1': a,
      'ble-2': b,
      'ble-3': null,
      'ble-4': a
    };
    for (final host in [
      'tls://one.test:443',
      'tls://two.test:443',
      'tls://two.test:8443'
    ]) {
      final server = _Server(host);
      final sync = ClipRegistration(server, () async => rows, (ble, id) async {
        rows[ble] = id;
      });
      await sync.refresh();
      expect(server.calls, [a, b]);
      expect(sync.unknown, 1);
      await sync.observe('ble-3', c);
      expect(server.calls, [a, b, c]);
      expect(sync.unknown, 0);
      await sync.observe('ble-3', c);
      expect(server.calls, [a, b, c]);
      expect(rows['ble-3'], c);
      rows['ble-3'] = null;
      sync.dispose();
    }
  });
  test(
      'one failure does not block other devices and explicitly removed phones stay removed',
      () async {
    final server = _Server('tls://two.test:443')
      ..errors.addAll({a: 'network_failed', b: 'controller_required'});
    final rows = {'ble-1': a, 'ble-2': b, 'ble-3': c};
    ClipRegistration make() =>
        ClipRegistration(server, () async => rows, (_, __) async {});
    var sync = make();
    await sync.refresh();
    expect(server.calls, [a, b, c]);
    expect(sync.errorFor('ble-1'), 'network_failed');
    expect(sync.errorFor('ble-2'), 'controller_required');
    expect(sync.registered, 1);
    server.errors.clear();
    await sync.refresh();
    expect(sync.registered, 3);
    await sync.pause(c);
    sync.dispose();
    sync = make();
    server.calls.clear();
    await sync.refresh();
    expect(server.calls, [a, b]);
    await sync.joined(c);
    expect(sync.registered, 3);
    sync.dispose();
  });
  test('stale origin stops its queue when a new endpoint is selected',
      () async {
    final server = _Server('tls://first.test:443')..delay = Completer();
    final sync = ClipRegistration(
        server, () async => {'1': a, '2': b}, (_, __) async {});
    final work = sync.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(server.calls, [a]);
    sync.dispose();
    server.delay!.complete();
    await work;
    expect(server.calls, [a]);
  });
}
