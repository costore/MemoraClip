import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart' hide Digest;

/// Trust anchor from boards/seeed/clip/sysbuild/root-rsa-2048_pub.pem.
/// The checked-in development key is for integration tests. Production
/// deployments must pin their own boot key with CLIP_OTA_RSA_PKCS1_DER.
const _anchor = String.fromEnvironment(
  'CLIP_OTA_RSA_PKCS1_DER',
  defaultValue:
      'MIIBCgKCAQEA0QYIGhhELBjo+/33DaNPH7vuXvmq0ksY01rpbRiAGfnwnDQby/O8dNtC54x/EFN+Q14NVyxE0WcIDw27XO7ss5nf4E2EC6p3QWDtFShJpwG0PBDmaYwvX6xBTZ5cFN/y+M89Hm/nW7q0qciIfkc8lMN3Z1RLqo04NcpiYX634RXbd3PUvntyIYlpJPv4ZW5kPsgO14XVXErkUw0v/7f98xM5gz+jrtIPp2qd+f64zvoqvq+44PqCN1T0PuEr0NMIWBj2XkzIiIExrV+wghfyimknI/Orhz6TGh3+6PgaJGZZ+Byr3M5oG2ZkNez6DRGdr1w6p9FnxkfvsUssYuHRyQIDAQAB',
);

class ClipImage {
  static const appLimit = 950272;
  static const radioLimit = 222 * 1024;

  final String version;
  final int build;
  final Uint8List hash;

  const ClipImage._(this.version, this.build, this.hash);

  /// Verify the two MCUboot layouts emitted by this board's sysbuild. The
  /// manifest never selects either the trusted key or signature algorithm.
  static ClipImage verify(Uint8List bytes, int image) {
    if (bytes.length < 512 + 336 ||
        bytes.length > (image == 0 ? appLimit : radioLimit) ||
        (image != 0 && image != 1)) {
      throw const FormatException('Invalid image length or target');
    }
    final header = ByteData.sublistView(bytes);
    int u16(int off) => header.getUint16(off, Endian.little);
    int u32(int off) => header.getUint32(off, Endian.little);
    final end = u16(8) + u32(12);
    if (u32(0) != 0x96f3b83d ||
        u32(4) != (image == 0 ? 0 : 0x01008800) ||
        u16(8) != 512 ||
        u16(10) != 0 ||
        u32(12) == 0 ||
        u32(16) != (image == 0 ? 0 : 0x100) ||
        end + 336 != bytes.length ||
        u16(end) != 0x6907 ||
        u16(end + 2) != 336 ||
        u16(end + 4) != 0x10 ||
        u16(end + 6) != 32 ||
        u16(end + 40) != 1 ||
        u16(end + 42) != 32 ||
        u16(end + 76) != 0x20 ||
        u16(end + 78) != 256) {
      throw const FormatException('Unexpected Clip MCUboot image layout');
    }
    final signed = Uint8List.sublistView(bytes, 0, end);
    final key = base64Decode(_anchor);
    final digest = Uint8List.sublistView(bytes, end + 8, end + 40);
    if (Digest(digest) != sha256.convert(signed) ||
        Digest(bytes.sublist(end + 44, end + 76)) != sha256.convert(key)) {
      throw const FormatException('Image digest or boot key mismatch');
    }
    final numbers = (ASN1Parser(key).nextObject() as ASN1Sequence).elements!;
    final publicKey = RSAPublicKey(
      (numbers[0] as ASN1Integer).integer!,
      (numbers[1] as ASN1Integer).integer!,
    );
    final verifier = PSSSigner(RSAEngine(), SHA256Digest(), SHA256Digest())
      ..init(
          false,
          ParametersWithSaltConfiguration(
              PublicKeyParameter<RSAPublicKey>(publicKey),
              FortunaRandom(),
              32));
    if (!verifier.verifySignature(
        signed, PSSSignature(Uint8List.sublistView(bytes, end + 80)))) {
      throw const FormatException('Invalid MCUboot signature');
    }
    return ClipImage._('${bytes[20]}.${bytes[21]}.${u16(22)}', u32(24), digest);
  }
}
