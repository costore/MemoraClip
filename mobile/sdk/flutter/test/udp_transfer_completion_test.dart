import 'package:flutter_test/flutter_test.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

void main() {
  group('UdpTransferCompletion', () {
    test('counts the files a run is sent, from the one a resume starts at', () {
      expect(
        UdpTransferCompletion.expectedFileCount(
            totalFiles: 30, startFile: null),
        30,
      );
      expect(
        UdpTransferCompletion.expectedFileCount(
          totalFiles: 30,
          startFile: '0016.opus',
        ),
        15,
      );
      expect(
        UdpTransferCompletion.expectedFileCount(totalFiles: 0, startFile: null),
        isNull,
      );
      // A resume beyond the end of the session: the device sends its last
      // file and waits. Only TRANSFER_DONE can end that run.
      expect(
        UdpTransferCompletion.expectedFileCount(
          totalFiles: 3,
          startFile: '0009.opus',
        ),
        isNull,
      );
    });

    test('is complete only after every expected file, once each', () {
      var now = DateTime(2026, 12, 10, 12);
      final c = UdpTransferCompletion(
        totalFiles: 2,
        now: () => now,
        grace: const Duration(seconds: 3),
      );
      expect(c.timeLeft(), isNull);
      expect(c.addFile('0001.opus'), isFalse);
      expect(c.addFile('0001.opus'), isFalse,
          reason: 'sent again, not a new file');
      expect(c.addFile('0002.opus'), isTrue);
      expect(c.timeLeft(), const Duration(seconds: 3));
      now = now.add(const Duration(seconds: 2));
      expect(c.isComplete, isFalse);
      now = now.add(const Duration(seconds: 2));
      expect(c.isComplete, isTrue);
    });

    test('waits for a file that is sent again during the grace', () {
      var now = DateTime(2026, 12, 10, 12);
      final c = UdpTransferCompletion(
        totalFiles: 1,
        now: () => now,
        grace: const Duration(seconds: 3),
      );
      expect(c.addFile('0001.opus'), isTrue);
      // Its ACK was lost, so the device sends it once more.
      c.fileStarted();
      expect(c.timeLeft(), isNull);
      now = now.add(const Duration(seconds: 30));
      expect(c.isComplete, isFalse);
      expect(c.addFile('0001.opus'), isTrue);
      expect(c.timeLeft(), const Duration(seconds: 3));
      now = now.add(const Duration(seconds: 4));
      expect(c.isComplete, isTrue);
    });

    test('without a file count only TRANSFER_DONE ends the run', () {
      final c = UdpTransferCompletion(totalFiles: 0);
      expect(c.addFile('0001.opus'), isFalse);
      expect(c.isComplete, isFalse);
    });
  });

  test('legacy UDP client never opens a socket or sends a heartbeat', () async {
    final client = ClipUdpSyncClient();
    await expectLater(
        client.connect('127.0.0.1', 8089), throwsUnsupportedError);
    await expectLater(client.ping(), throwsUnsupportedError);
    await expectLater(
        client.sendAtCommand('AT+VERSION'), throwsUnsupportedError);
    await expectLater(
        client.downloadSession(sessionId: '20260716022113', sessionDir: '.'),
        throwsUnsupportedError);
    expect(client.isConnected, isFalse);
    client.dispose();
  });
}
