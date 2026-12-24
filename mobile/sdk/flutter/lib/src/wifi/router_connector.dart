import '../at/at_transport.dart';
import '../models/wifi_network.dart';

/// Sends one AT command and answers with its JSON reply.
typedef AtCommandSender = Future<Map<String, dynamic>> Function(
  String command, {
  Duration timeout,
});

/// Control-only scan. Passwords are staged atomically by ClipUploadControl.
/// Old entry points reject the request before constructing any BLE frame.
class RouterConnector {
  RouterConnector({required AtTransport at}) : _send = at.send;

  /// Tests and other transports provide the sender themselves.
  RouterConnector.withSender(AtCommandSender send) : _send = send;

  final AtCommandSender _send;

  /// Scanning powers the Clip radio and can take several seconds.
  static const Duration scanTimeout = Duration(seconds: 30);

  static const Duration queryTimeout = Duration(seconds: 10);

  /// The networks in range, strongest first.
  ///
  /// [rescan] false reads the list of the last scan at once. The device
  /// refuses a scan while its Wi-Fi is up, a recording runs or the battery is
  /// below the Wi-Fi floor: the [StateError] then carries the device's reason.
  Future<List<WifiNetwork>> scanNetworks({bool rescan = true}) async {
    final command = rescan ? 'AT+WSCAN' : 'AT+WSCAN?';
    final first = _data(await _send(command, timeout: scanTimeout), command);
    final networks = <WifiNetwork>[...networksOf(first)];
    final total = _integer(first['total']);
    if (total < 0 || total > 128) {
      throw const FormatException('Invalid Wi-Fi scan count');
    }
    var page = 2;
    while (networks.length < total) {
      final next = 'AT+WSCAN?$page';
      final data = _data(await _send(next, timeout: queryTimeout), next);
      final received = networksOf(data);
      if (received.isEmpty) break; // a page beyond the end
      networks.addAll(received);
      page++;
    }
    return networks;
  }

  static Never _unsupported() =>
      throw UnsupportedError('Use ClipUploadControl and a confirmed link');

  Future<RouterConnection> status() async => _unsupported();
  Future<RouterConnection> join(String ssid, {String? password}) async =>
      _unsupported();
  Future<RouterConnection> rejoin() async => _unsupported();
  Future<void> leave() async => _unsupported();

  /// The networks of one page of a scan reply.
  static List<WifiNetwork> networksOf(Map<String, dynamic> data) {
    final values = data['networks'];
    if (values is! List) {
      throw const FormatException('AT+WSCAN reply has no networks list');
    }
    return values
        .whereType<Map<String, dynamic>>()
        .map(WifiNetwork.fromJson)
        .toList(growable: false);
  }

  static Map<String, dynamic> _data(
    Map<String, dynamic> reply,
    String command,
  ) {
    if (reply['ok'] != true) {
      throw StateError('$command failed: ${failureDetail(reply)}');
    }
    final data = reply['data'];
    return data is Map<String, dynamic> ? data : const <String, dynamic>{};
  }

  /// Legacy errors can contain echoed input. Return only known scan reasons.
  static String failureDetail(Map<String, dynamic> reply) {
    const safe = {
      'WiFi is running, turn it off first',
      'Battery too low, charge first',
      'Recording active, stop first',
      'busy',
    };
    final msg = reply['msg'];
    return msg is String && safe.contains(msg) ? msg : 'scan_failed';
  }
}

int _integer(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}
