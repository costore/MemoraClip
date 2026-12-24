// Synthetic queue integration only. stdin/stdout stand in for encrypted ATT
// notifications and writes. The production relay performs real UDP forwarding.
import 'dart:io';
import 'package:respeaker_app/src/features/device/data/clip_datagram_relay.dart';

Future<void> main(List<String> args) async {
  final peer = InternetAddress(args[0]);
  final relay = ClipDatagramRelay(
      linkCheck: args.contains('--link-check'),
      serviceId: peer.rawAddress,
      resolve: () async => peer,
      port: int.parse(args[1]),
      device: args[2],
      payloadSize: () => 70,
      write: (bytes) async {
        stdout.add([bytes.length, ...bytes]);
        await stdout.flush();
      });
  await relay.advertise();
  var buffer = <int>[];
  await for (final data in stdin) {
    buffer.addAll(data);
    while (buffer.isNotEmpty && buffer.length > buffer.first) {
      final end = buffer.first + 1;
      relay.accept(buffer.sublist(1, end));
      buffer = buffer.sublist(end);
    }
  }
  await relay.close(notify: false);
}
