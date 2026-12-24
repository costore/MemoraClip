import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Transports DTLS datagrams without terminating the recorder's session.
/// The only destination comes from the authenticated Clip control service.
/// The peripheral can open or close a channel but cannot supply an address.
class ClipDatagramRelay {
  ClipDatagramRelay({
    required List<int> serviceId,
    required this.port,
    required String device,
    required this.payloadSize,
    required this.write,
    required this.resolve,
    this.onActive,
    this.linkCheck = false,
  })  : _device = _parseDevice(device),
        _serviceId = List.unmodifiable(serviceId) {
    if (serviceId.length != 4 ||
        serviceId.any((v) => v < 0 || v > 255) ||
        serviceId.every((v) => v == 0) ||
        port < 1 ||
        port > 65535) {
      throw ArgumentError('Invalid Clip endpoint');
    }
  }

  static List<int> _parseDevice(String value) {
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(value)) {
      throw ArgumentError('Invalid Clip ID');
    }
    return [
      for (var i = 0; i < 16; i += 2)
        int.parse(value.substring(i, i + 2), radix: 16)
    ];
  }

  static const _offer = 0xa1,
      _stop = 0xa2,
      _open = 0xa3,
      _close = 0xa4,
      _data = 0xa5,
      _linkOffer = 0xa6,
      _requestOffer = 0xa7;
  static const _header = 8;
  final List<int> _serviceId;
  final Future<InternetAddress> Function() resolve;
  InternetAddress? _peer;
  final int port;
  final List<int> _device;
  final int Function() payloadSize;
  final Future<void> Function(List<int>) write;
  final void Function(bool)? onActive;
  final bool linkCheck;
  final _lastOffer = Stopwatch();
  bool _renewing = false;

  bool _disposed = false;
  int? _channel;
  int _generation = 0;
  int _tx = 0, _rx = 0, _offset = 0, _outstanding = 0;
  Future<void> _writer = Future<void>.value();
  Uint8List? _packet;
  RawDatagramSocket? _socket;
  final _waiting = <Uint8List>[];
  Timer? _idle;

  bool get active => !_disposed && _channel != null;

  Future<void> advertise() {
    if (_disposed) return Future.value();
    return _enqueue(() async {
      if (_disposed) return;
      await write([
        linkCheck ? _linkOffer : _offer,
        ..._serviceId,
        port >> 8,
        port & 255,
        ..._device
      ]);
      _lastOffer
        ..reset()
        ..start();
    });
  }

  // iOS may deliver Core Bluetooth notifications while periodic Dart
  // timers are suspended. Never promote a phone-link proof to an upload.
  void _renew({bool requested = false}) {
    if (_disposed ||
        linkCheck ||
        !_lastOffer.isRunning ||
        _renewing ||
        (!requested && _lastOffer.elapsed < const Duration(seconds: 15))) {
      return;
    }
    _renewing = true;
    unawaited(advertise().catchError((Object _) {}).whenComplete(() {
      _renewing = false;
    }));
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _writer.then((_) => operation());
    _writer = next.catchError((Object _) {});
    return next;
  }

  void _reset() {
    _generation++;
    _socket?.close();
    _socket = null;
    _peer = null;
    _waiting.clear();
    _packet = null;
    _offset = 0;
    _idle?.cancel();
    if (_channel != null) {
      _channel = null;
      onActive?.call(false);
    }
  }

  void _touch() {
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 35), _reset);
  }

  Future<void> close({bool notify = true}) {
    if (_disposed) return _writer;
    _disposed = true;
    _reset();
    if (!notify) return _writer;
    return _enqueue(() => write(const [_stop])).catchError((Object _) {});
  }

  static int _u16(List<int> b, int i) => (b[i] << 8) | b[i + 1];

  // Every notification is a complete fragment. Incomplete or reordered
  // datagrams are dropped. Reliability and authentication stay with DTLS.
  void accept(List<int> frame) {
    if (frame.length == 1 && frame.first == _requestOffer) {
      _renew(requested: true);
      return;
    }
    if (_disposed || frame.length < 3 || frame.length > 180) return;
    final id = _u16(frame, 1);
    if (frame[0] == _open && frame.length == 3) {
      _reset();
      _channel = id;
      onActive?.call(true);
      _touch();
      unawaited(_bind(_generation));
      return;
    }
    if (_channel != id) return;
    if (frame[0] == _close && frame.length == 3) {
      _reset();
      return;
    }
    if (frame[0] != _data || frame.length <= _header) return;
    final off = _u16(frame, 4);
    final total = _u16(frame, 6);
    final end = off + frame.length - _header;
    if (total > 1200 || total < 13 || end > total) return;
    if (off == 0) {
      _rx = frame[3];
      _offset = 0;
      _packet = Uint8List(total);
    }
    final current = _packet;
    if (current == null ||
        _rx != frame[3] ||
        current.length != total ||
        _offset != off) {
      return;
    }
    current.setRange(off, end, frame, _header);
    _offset = end;
    if (end != total) return;
    _packet = null;
    if (!_dtls(current)) return;
    _touch();
    _renew();
    if (_socket == null) {
      // A ClientHello can arrive while iOS is opening the UDP socket.
      if (_waiting.length < 4) _waiting.add(current);
    } else {
      _send(current);
    }
  }

  static bool _dtls(Uint8List bytes) =>
      bytes.length >= 13 &&
      bytes[0] >= 20 &&
      bytes[0] <= 23 &&
      bytes[1] == 0xfe &&
      (bytes[2] == 0xfd || bytes[2] == 0xff);

  void _send(Uint8List bytes) {
    try {
      _socket?.send(bytes, _peer!, port);
    } on SocketException {
      _reset();
    }
  }

  Future<void> _bind(int generation) async {
    try {
      // The service ID in the BLE offer stays fixed. A DNS result only
      // applies to this channel and must never reactivate a closed one.
      final peer = await resolve().timeout(const Duration(seconds: 3));
      if (_generation != generation || !active) return;
      // A new ephemeral port separates late replies from earlier sessions.
      final socket = await RawDatagramSocket.bind(
          peer.type == InternetAddressType.IPv6
              ? InternetAddress.anyIPv6
              : InternetAddress.anyIPv4,
          0);
      if (_generation != generation || !active) {
        socket.close();
        return;
      }
      _peer = peer;
      _socket = socket;
      socket.writeEventsEnabled = false;
      socket.listen((event) {
        if (generation != _generation || event != RawSocketEvent.read) return;
        final packet = socket.receive();
        if (packet == null ||
            packet.address != peer ||
            packet.port != port ||
            packet.data.length > 384 ||
            !_dtls(packet.data) ||
            _outstanding >= 4) {
          return;
        }
        _outstanding++;
        unawaited(_enqueue(() => _returnPacket(packet.data, generation))
            .catchError((Object _) {
          if (generation == _generation) _reset();
        }).whenComplete(() => _outstanding--));
      }, onError: (Object _) {
        if (generation == _generation) _reset();
      });
      for (final packet in _waiting.toList()) {
        _send(packet);
      }
      _waiting.clear();
    } on TimeoutException {
      if (generation == _generation) _reset();
    } on SocketException {
      if (generation == _generation) _reset();
    }
  }

  Future<void> _returnPacket(Uint8List bytes, int generation) async {
    final payload = math.min(payloadSize(), 180) - _header;
    if (payload < 1) return;
    final seq = _tx++ & 255;
    for (var i = 0; i < bytes.length; i += payload) {
      final id = _channel;
      if (_disposed || generation != _generation || id == null) return;
      await write([
        _data,
        id >> 8,
        id & 255,
        seq,
        i >> 8,
        i & 255,
        bytes.length >> 8,
        bytes.length & 255,
        ...bytes.sublist(i, math.min(i + payload, bytes.length))
      ]);
    }
  }
}
