import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_datagram_relay.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_relay_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _device = '1122334455667788';

class _Service extends ClipManagement {
  _Service() : super('owner', Uri.parse('tls://api.example.test'));
  var destination = const ClipTarget('127.0.0.1', 4443);
  int requests = 0;
  @override
  Future<ClipTarget> target() async {
    requests++;
    return destination;
  }
}

class _Link {
  final events = StreamController<List<int>>.broadcast(sync: true);
  final writes = <List<int>>[];
  int subscriptions = 0;
  late final link = ClipRelayLink(
      identity: this,
      notifications: events.stream,
      subscribe: () async {
        subscriptions++;
      },
      write: (data) async {
        writes.add([...data]);
      },
      payloadSize: () => 20);
}

Future<void> _settle() async {
  for (int i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Service service;
  late _Link a, b;
  late ClipRelayController relay;
  String? authorized;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    authorized = _device;
    service = _Service();
    a = _Link();
    b = _Link();
    relay = ClipRelayController(service,
        authorize: (remote, api) async => authorized);
  });
  tearDown(() async {
    relay.dispose();
    await a.events.close();
    await b.events.close();
  });

  test('no packets to an unlinked recorder, even on a connected phone',
      () async {
    authorized = null;
    relay.update({'one': a.link});
    await _settle();
    expect(service.requests, 0);
    expect(a.subscriptions, 0);
    expect(a.writes, isEmpty);
    authorized = _device;
    relay.refresh();
    await _settle();
    expect(a.writes.single,
        [0xa1, 127, 0, 0, 1, 17, 91, 17, 34, 51, 68, 85, 102, 119, 136]);
    expect(relay.active('one'), isFalse);
    a.events.add([0xa3, 0, 3]);
    expect(relay.active('one'), isTrue);
    authorized = null;
    relay.refresh(revalidate: true);
    await _settle();
    expect(a.writes.last, [0xa2]);
    expect(relay.active('one'), isFalse);
    a.events.add([0xa3, 0, 4]);
    expect(relay.active('one'), isFalse);
  });

  test('locked iPhone keeps the approved relay and revalidates on unlock',
      () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() =>
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    relay.update({'one': a.link});
    await _settle();
    a.events.add([0xa3, 0, 3]);
    await _settle();
    expect(relay.active('one'), isTrue);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    authorized = null; // The device-only Keychain is locked.
    await relay.refresh(revalidate: true);
    expect(relay.active('one'), isTrue);
    expect(a.writes.map((w) => w.first), isNot(contains(0xa2)));
    expect(service.requests, 1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settle();
    expect(relay.active('one'), isFalse);
    expect(a.writes.last, [0xa2]);
  });

  test('background BLE request renews only a previously authorized path',
      () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() =>
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    relay.update({'one': a.link});
    await _settle();
    final offer = a.writes.single;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final count = a.writes.length;
    a.events.add([0xa7]);
    await _settle();
    expect(a.writes.length, greaterThan(count));
    expect(a.writes.last, offer);
    expect(service.requests, 1);
    relay.update({'one': b.link});
    await _settle();
    b.events.add([0xa7]);
    await _settle();
    expect(b.writes, isEmpty);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _settle();
    expect(b.writes.single, offer);
  });

  test('locking during a slow grant read cannot stop an existing upload',
      () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() =>
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    final pending = Completer<String?>();
    var calls = 0;
    final path = ClipRelayController(service, authorize: (_, __) async {
      if (++calls == 1) return _device;
      return pending.future;
    });
    addTearDown(path.dispose);
    path.update({'one': a.link});
    await _settle();
    a.events.add([0xa3, 0, 2]);
    final verifying = path.refresh(revalidate: true);
    await _settle();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    pending.complete(null);
    await verifying;
    expect(path.active('one'), isTrue);
    expect(await path.setEnabled('one', false), isTrue);
    await _settle();
    expect(path.active('one'), isFalse);
    expect(a.writes.last, [0xa2]);
  });

  test('verification-only offer is scoped to one link and ends before uploads',
      () async {
    authorized = null;
    relay.update({'one': a.link});
    await _settle();
    expect(a.writes, isEmpty);
    await relay.verifyLink('one', service.destination, _device, () async {
      expect(a.writes.single,
          [0xa6, 127, 0, 0, 1, 17, 91, 17, 34, 51, 68, 85, 102, 119, 136]);
      a.events.add([0xa7]);
      a.events.add([0xa3, 0, 6]);
      expect(relay.active('one'), isTrue);
      relay.refresh(revalidate: true);
      await _settle();
      expect(a.writes, hasLength(1));
    });
    expect(relay.active('one'), isFalse);
    expect(a.events.hasListener, isFalse);
    expect(a.writes.last, [0xa2]);
    relay.refresh();
    await _settle();
    expect(a.writes, hasLength(2));
    authorized = _device;
    relay.refresh(revalidate: true);
    await _settle();
    expect(a.writes.map((w) => w.first), [0xa6, 0xa2, 0xa1]);
  });

  test('verification-only relay respects opt-out, destination and disconnect',
      () async {
    authorized = null;
    relay.update({'one': a.link});
    await _settle();
    final target = service.destination;
    Future<void> unexpected() async => fail('Verification was not authorized');
    await relay.setEnabled('one', false);
    await expectLater(relay.verifyLink('one', target, _device, unexpected),
        throwsA(isA<ManagementError>()));
    await relay.setEnabled('one', true);
    service.destination = const ClipTarget('127.0.0.2', 443);
    await expectLater(relay.verifyLink('one', target, _device, unexpected),
        throwsA(isA<ManagementError>()));
    expect(a.writes, isEmpty);
    service.destination = target;
    await expectLater(
        relay.verifyLink('one', target, _device, () async {
          throw const ManagementError('link_timeout');
        }),
        throwsA(isA<ManagementError>()));
    expect(a.writes.map((w) => w.first), [0xa6, 0xa2]);
    await expectLater(
        relay.verifyLink('one', target, _device, () async {
          relay.update({});
        }),
        throwsA(isA<ManagementError>()));
    expect(relay.ready('one'), isFalse);
    expect(a.events.hasListener, isFalse);
  });

  test(
      'the fallback preference is local to each recorder and survives reconnects',
      () async {
    SharedPreferences.setMockInitialValues({'clip.phone-relay.one': false});
    relay.update({'one': a.link, 'two': b.link});
    await _settle();
    expect(a.writes, isEmpty);
    expect(relay.enabled('one'), isFalse);
    expect(relay.enabled('two'), isTrue);
    expect(b.writes.single.first, 0xa1);
    expect(await relay.setEnabled('one', true), isTrue);
    await _settle();
    expect(a.writes.single.first, 0xa1);
    expect(await relay.setEnabled('one', false), isTrue);
    await _settle();
    expect(a.writes.last, [0xa2]);
    relay.update({'two': b.link});
    relay.update({'one': a.link, 'two': b.link});
    relay.refresh();
    await _settle();
    expect(a.writes, hasLength(2));
    expect(b.subscriptions, 1);
    expect(b.writes, hasLength(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('clip.phone-relay.one'), isFalse);
  });

  test('replacement connection and new server discard the old channel',
      () async {
    relay.update({'one': a.link});
    await _settle();
    a.events.add([0xa3, 0, 1]);
    relay.update({'one': b.link});
    await _settle();
    a.events.add([0xa3, 0, 2]);
    expect(relay.active('one'), isFalse);
    b.events.add([0xa3, 0, 7]);
    expect(relay.active('one'), isTrue);
    service.destination = const ClipTarget('127.0.0.2', 443);
    relay.refresh(revalidate: true);
    await _settle();
    expect(relay.active('one'), isFalse);
    expect(b.writes.map((w) => w.first), [0xa1, 0xa2, 0xa1]);
    expect(b.writes.last.take(7), [0xa1, 127, 0, 0, 2, 1, 187]);
    relay.update({});
    expect(relay.hasPaths, isFalse);
    expect(b.events.hasListener, isFalse);
  });

  test('a slow authorization cannot reopen a disconnected link', () async {
    final pending = Completer<String?>();
    final path =
        ClipRelayController(service, authorize: (_, __) => pending.future);
    addTearDown(path.dispose);
    path.update({'one': a.link});
    await _settle();
    path.update({});
    pending.complete(_device);
    await _settle();
    expect(a.subscriptions, 0);
    expect(a.writes, isEmpty);
  });

  test('Bluetooth-only setup rechecks a grant saved during a pending read',
      () async {
    final first = Completer<String?>();
    var attempts = 0;
    final path = ClipRelayController(service, authorize: (_, __) async {
      if (++attempts == 1) return first.future;
      return _device;
    });
    addTearDown(path.dispose);
    path.update({'one': a.link});
    await _settle();
    expect(attempts, 1);
    path.refresh(revalidate: true);
    path.refresh(revalidate: true);
    first.complete(null);
    await _settle();
    expect(attempts, 2);
    expect(a.writes.single.first, 0xa1);
  });

  test('resolve on each open, keep the service ID and drop stale answers',
      () async {
    final socket =
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(socket.close);
    final requests = <Completer<InternetAddress>>[];
    final writes = <List<int>>[];
    final incoming = <Datagram>[];
    final packet = Completer<Datagram>();
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final data = socket.receive()!;
      incoming.add(data);
      if (!packet.isCompleted) packet.complete(data);
    });
    final relay = ClipDatagramRelay(
      serviceId: [0xfe, 2, 0xa1, 0x45],
      port: socket.port,
      device: _device,
      payloadSize: () => 120,
      write: (frame) async => writes.add(frame),
      resolve: () {
        final result = Completer<InternetAddress>();
        requests.add(result);
        return result.future;
      },
    );
    addTearDown(() => relay.close(notify: false));
    await relay.advertise();
    expect(writes.single.take(5), [0xa1, 0xfe, 2, 0xa1, 0x45]);
    List<int> dtls(int channel) => [
          0xa5,
          0,
          channel,
          0,
          0,
          0,
          0,
          13,
          22,
          0xfe,
          0xfd,
          ...List.filled(10, channel)
        ];
    relay.accept([0xa3, 0, 1]);
    relay.accept(dtls(1));
    relay.accept([0xa4, 0, 1]);
    relay.accept([0xa3, 0, 2]);
    relay.accept(dtls(2));
    expect(requests.length, 2);
    requests[1].complete(socket.address);
    expect(
        (await packet.future.timeout(const Duration(seconds: 2))).data.last, 2);
    requests[0].complete(socket.address);
    await _settle();
    expect(incoming.length, 1);
    relay.accept([0xa4, 0, 2]);
    relay.accept([0xa3, 0, 3]);
    requests.last.completeError(const SocketException('DNS unavailable'));
    await _settle();
    expect(relay.active, isFalse);
    expect(incoming.length, 1);
  });

  test('UDP forwarding needs an open channel and complete DTLS fragments',
      () async {
    final socket =
        await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final other = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(socket.close);
    addTearDown(other.close);
    final data = <Datagram>[];
    final first = Completer<Datagram>();
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive()!;
      data.add(packet);
      if (!first.isCompleted) first.complete(packet);
    });
    final writes = <List<int>>[];
    final ack = Completer<void>();
    final channel = ClipDatagramRelay(
        serviceId: socket.address.rawAddress,
        resolve: () async => socket.address,
        port: socket.port,
        device: _device,
        payloadSize: () => 20,
        write: (frame) async {
          writes.add(frame);
          if (writes.length == 2) ack.complete();
        });
    addTearDown(() => channel.close(notify: false));
    final message = [22, 0xfe, 0xfd, ...List.filled(14, 1)];
    List<int> fragment(int ch, int off, List<int> bytes) =>
        [0xa5, 0, ch, 44, 0, off, 0, 17, ...bytes];
    channel.accept(fragment(2, 0, message));
    channel.accept([0xa3, 0, 2]);
    channel.accept(fragment(4, 0, message));
    channel.accept(fragment(2, 0, List.filled(17, 0)));
    channel.accept(fragment(2, 0, message.sublist(0, 10)));
    channel.accept(fragment(2, 11, message.sublist(11)));
    channel.accept(fragment(2, 10, message.sublist(10)));
    final received = await first.future.timeout(const Duration(seconds: 3));
    expect(received.data, message);
    other.send(message, received.address, received.port);
    socket.send([23, 0xfe, 0xfd, ...List.filled(382, 1)], received.address,
        received.port);
    final reply = [23, ...message.skip(1)];
    socket.send(reply, received.address, received.port);
    await ack.future.timeout(const Duration(seconds: 3));
    expect(writes.map((w) => w.length), [20, 13]);
    expect(writes.expand((w) => w.skip(8)), reply);
    expect(writes.map((w) => w[5]), [0, 12]);
    expect(data, hasLength(1));
    channel.accept([0xa4, 0, 4]);
    expect(channel.active, isTrue);
    channel.accept([0xa4, 0, 2]);
    expect(channel.active, isFalse);
  });
}
