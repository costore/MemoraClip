import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcumgr_flutter/proto/flutter_mcu.pb.dart';

// Use the SDK's actual OtaSession and mcumgr_flutter protobuf serialization.
// These mocks sit at Flutter's platform boundary. No BLE radio is involved.
class NativeUpgrade {
  late MockStreamHandlerEventSink states;
  late MockStreamHandlerEventSink progress;
  final calls = <String>[];
  ProtoUpdateWithImageCallArguments? update;
  Completer<void>? delayedUpdate;

  final String _id;
  NativeUpgrade(this._id) {
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(
        const MethodChannel('mcumgr_flutter/method_channel'), (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'initializeUpdateManager':
        case 'kill':
          expect(call.arguments, _id);
        case 'update':
          update = ProtoUpdateWithImageCallArguments.fromBuffer(
              call.arguments as Uint8List);
          await delayedUpdate?.future;
        default:
          fail('Unexpected native operation');
      }
      return null;
    });
    void events(String name, MockStreamHandlerOnListenCallback onListen) {
      bus.setMockStreamHandler(EventChannel('mcumgr_flutter/$name'),
          MockStreamHandler.inline(onListen: onListen));
    }

    events('update_state_event_channel', (_, sink) {
      states = sink;
    });
    events('update_progress_event_channel', (_, sink) {
      progress = sink;
    });
    events('log_event_channel', (_, sink) {});
  }

  void state(ProtoUpdateStateChanges_FirmwareUpgradeState phase, {String? id}) {
    states.success(ProtoUpdateStateChangesStreamArg(
            uuid: id ?? _id,
            updateStateChanges: ProtoUpdateStateChanges(newState: phase))
        .writeToBuffer());
  }

  void sent(int size, int count) {
    final p = ProtoProgressUpdate()
      ..mergeFromProto3Json({
        'imageSize': size.toString(),
        'bytesSent': count.toString(),
      });
    progress.success(ProtoProgressUpdateStreamArg(uuid: _id, progressUpdate: p)
        .writeToBuffer());
  }

  void done() => states.success(
      ProtoUpdateStateChangesStreamArg(uuid: _id, done: true).writeToBuffer());
}
