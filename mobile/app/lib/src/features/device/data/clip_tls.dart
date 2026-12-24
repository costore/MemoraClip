import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' show Ed25519;

typedef ManagementJson = Map<String, dynamic>;

class ManagementError implements Exception {
  final String code;
  const ManagementError(this.code);
  @override
  String toString() => code;
}

/// A single TLS socket with one request in flight at a time. Audio and OTA
/// reuse it across consecutive ranges, without retrying mutations on failure.
class ClipTlsChannel {
  static const protocol = 'clip-control/1';
  static const _deadline = Duration(seconds: 15);
  final SecureSocket _socket;
  final StreamIterator<ManagementJson> _frames;
  bool _busy = false;
  bool _closed = false;

  ClipTlsChannel._(this._socket) : _frames = StreamIterator(decode(_socket));

  /// Import the configured root as PEM on every platform. The iOS Flutter
  /// runtime can treat raw DER as PKCS#12 and fail before opening a socket.
  static SecurityContext? trustedContext(String encoded) {
    if (encoded.isEmpty) return null;
    SecurityContext load(List<int> bytes) =>
        SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(bytes);
    try {
      final der = base64Decode(encoded);
      if (der.isEmpty) throw const ManagementError('tls_failed');
      return load(ascii.encode(
          '-----BEGIN CERTIFICATE-----\n${base64Encode(der)}\n-----END CERTIFICATE-----\n'));
    } on FormatException {
      throw const ManagementError('tls_failed');
    } on TlsException {
      throw const ManagementError('tls_failed');
    }
  }

  static Future<ClipTlsChannel> open(Uri api, String token,
      {SecurityContext? context}) async {
    try {
      final socket = await SecureSocket.connect(
        api.host,
        api.hasPort ? api.port : 443,
        supportedProtocols: const [protocol],
        context: context,
        timeout: _deadline,
      );
      if (socket.selectedProtocol != protocol) {
        socket.destroy();
        throw const ManagementError('invalid_response');
      }
      final channel = ClipTlsChannel._(socket);
      try {
        await channel._authenticate(token);
        return channel;
      } catch (_) {
        channel.close();
        rethrow;
      }
    } on TlsException {
      throw const ManagementError('tls_failed');
    } on ManagementError {
      rethrow;
    } catch (_) {
      throw const ManagementError('network_failed');
    }
  }

  static List<int> _seed(String value) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
      throw const ManagementError('keychain_failed');
    }
    return List.generate(
        32, (i) => int.parse(value.substring(2 * i, 2 * i + 2), radix: 16));
  }

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static Future<String> phoneId(String seed) async {
    final key = await Ed25519().newKeyPairFromSeed(_seed(seed));
    return _hex((await key.extractPublicKey()).bytes);
  }

  Future<void> _authenticate(String seed) async {
    final certificate = _socket.peerCertificate;
    if (certificate == null) throw const ManagementError('tls_failed');
    final reply = await call('challenge');
    final nonce = reply is ManagementJson ? reply['nonce'] : null;
    if (nonce is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(nonce)) {
      throw const ManagementError('invalid_response');
    }
    final digest = sha256.convert(certificate.der);
    final signing = Ed25519();
    final key = await signing.newKeyPairFromSeed(_seed(seed));
    final signature = await signing
        .sign(ascii.encode('$protocol phone $nonce $digest'), keyPair: key);
    final publicBytes = (await key.extractPublicKey()).bytes;
    final proof = await call('authenticate', {
      'public_key': base64Encode(publicBytes),
      'signature': base64Encode(signature.bytes),
    });
    if (proof is! ManagementJson || proof['phone_id'] != _hex(publicBytes)) {
      throw const ManagementError('invalid_response');
    }
  }

  static Uint8List encode(ManagementJson request) {
    final data = utf8.encode(jsonEncode(request));
    if (data.length > 16384) throw const ManagementError('invalid_request');
    final frame = Uint8List(4 + data.length);
    ByteData.sublistView(frame).setUint32(0, data.length);
    frame.setRange(4, frame.length, data);
    return frame;
  }

  static Stream<ManagementJson> decode(Stream<Uint8List> chunks) async* {
    Uint8List buffer = Uint8List(4);
    int used = 0;
    bool header = true;
    await for (final chunk in chunks) {
      var pos = 0;
      while (pos < chunk.length) {
        final n = (chunk.length - pos).clamp(0, buffer.length - used);
        buffer.setRange(used, used + n, chunk, pos);
        used += n;
        pos += n;
        if (used != buffer.length) continue;
        used = 0;
        if (header) {
          final size = ByteData.sublistView(buffer).getUint32(0);
          if (size == 0 || size > 256 * 1024) {
            throw const ManagementError('invalid_response');
          }
          buffer = Uint8List(size);
          header = false;
        } else {
          try {
            final result = jsonDecode(utf8.decode(buffer));
            if (result is! ManagementJson ||
                result['v'] != 1 ||
                result['ok'] is! bool) {
              throw const ManagementError('invalid_response');
            }
            yield result;
          } on FormatException {
            throw const ManagementError('invalid_response');
          }
          buffer = Uint8List(4);
          header = true;
        }
      }
    }
    if (!header || used != 0) throw const ManagementError('invalid_response');
  }

  Future<dynamic> call(String cmd,
      [ManagementJson arguments = const {}]) async {
    if (_busy || _closed) throw const ManagementError('network_failed');
    _busy = true;
    try {
      _socket.add(encode({...arguments, 'cmd': cmd, 'v': 1}));
      await _socket.flush().timeout(_deadline);
      if (!await _frames.moveNext().timeout(_deadline)) {
        throw const ManagementError('network_failed');
      }
      final reply = _frames.current;
      if (reply['ok'] == true && reply.containsKey('data')) {
        return reply['data'];
      }
      final code = reply['error'];
      // Never propagate arbitrary peer data into logs or UI messages.
      throw ManagementError(switch (code) {
        'unauthorized' => 'controller_required',
        'denied' => 'controller_denied',
        'phone_limit' ||
        'expired_request' ||
        'mcp_disabled' ||
        'no_recorders' ||
        'verification_pending' ||
        'device_limit' ||
        'scope_changed' ||
        'audio_unavailable' ||
        'firmware_changed' ||
        'firmware_unavailable' ||
        'busy' =>
          code as String,
        _ => 'invalid_response'
      });
    } on ManagementError {
      rethrow;
    } catch (_) {
      close();
      throw const ManagementError('network_failed');
    } finally {
      _busy = false;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
    unawaited(_frames.cancel().catchError((Object _) {}));
  }
}
