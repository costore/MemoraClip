import 'udp_transfer_completion.dart';

/// The old plaintext transport cannot open a socket, including on 1.0.
class ClipUdpSyncClient {
  ClipUdpSyncClient({
    this.receiveTimeout = const Duration(seconds: 5),
    this.transferDoneGrace = UdpTransferCompletion.defaultGrace,
  });

  final Duration receiveTimeout;

  /// How long the final `TRANSFER_DONE` may take after the last expected
  /// file arrived before the download is taken as complete without it.
  final Duration transferDoneGrace;

  bool get isConnected => false;
  bool get lastFailureUnreachable => false;
  Never _disabled() => throw UnsupportedError('Plain UDP is disabled');
  Future<void> connect(String host, int port) async => _disabled();
  void dispose() {}
  Future<bool> ping() async => _disabled();
  Future<Map<String, dynamic>> sendAtCommand(
    String command, {
    Duration? timeout,
    int maxSkips = 64,
  }) async {
    _disabled();
  }

  Future<int> downloadSession({
    required String sessionId,
    required String sessionDir,
    String? startFile,
    bool Function()? shouldCancel,
    void Function(String currentFile, int filesDone, int totalFiles,
            int receivedBytes, int? totalBytes)?
        onProgress,
  }) async {
    _disabled();
  }
}
