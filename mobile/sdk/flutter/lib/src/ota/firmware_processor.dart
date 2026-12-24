import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show ZipDirectory, InputMemoryStream, getCrc32;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:mcumgr_flutter/mcumgr_flutter.dart' as mcumgr;

import 'mcuboot.dart';

class _BoundedSink extends ByteConversionSinkBase {
  _BoundedSink(this.limit);
  final int limit;
  final bytes = BytesBuilder();

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > limit) {
      throw const OtaFirmwareException('Expanded image exceeds manifest');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

class OtaFirmwareProcessor {
  /// In-app downgrade guard. USB maintenance remains available for recovery.
  static bool isUpgrade(String installed, String candidate) {
    final version = RegExp(r'^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,5}$');
    if (!version.hasMatch(installed) || !version.hasMatch(candidate)) {
      return false;
    }
    final from = installed.split('.').map(int.parse).toList();
    final to = candidate.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (from[i] != to[i]) return from[i] < to[i];
    }
    return false;
  }

  static const packageLimit = 2 * 1024 * 1024;

  static Future<List<mcumgr.Image>> processZip(Uint8List zipData) async {
    if (zipData.isEmpty || zipData.length > packageLimit) {
      throw const OtaFirmwareException('Invalid firmware archive length');
    }
    try {
      return _readZip(zipData);
    } on OtaFirmwareException {
      rethrow;
    } catch (_) {
      throw const OtaFirmwareException('Invalid or incompatible Clip archive');
    }
  }

  static List<mcumgr.Image> _readZip(Uint8List zipData) {
    final directory = ZipDirectory()..read(InputMemoryStream(zipData));
    const limits = {
      'manifest.json': 16384,
      'clip.signed.bin': ClipImage.appLimit,
      'ipc_radio.bin': ClipImage.radioLimit,
    };
    final contents = <String, Uint8List>{};
    if (directory.fileHeaders.length < 2 || directory.fileHeaders.length > 3) {
      throw const OtaFirmwareException('Unexpected files in Clip archive');
    }
    for (final entry in directory.fileHeaders) {
      final name = entry.filename;
      final local = entry.file;
      final limit = limits[name];
      if (local == null ||
          name != local.filename ||
          limit == null ||
          contents.containsKey(name) ||
          entry.uncompressedSize <= 0 ||
          entry.uncompressedSize > limit ||
          entry.uncompressedSize != local.uncompressedSize ||
          (entry.externalFileAttributes >> 16) & 0xf000 == 0xa000 ||
          (entry.generalPurposeBitFlag | local.flags) & 1 != 0 ||
          !const {0, 8}.contains(entry.compressionMethod)) {
        throw const OtaFirmwareException('Unsafe or unsupported ZIP entry');
      }
      final raw = local.getRawContent();
      final bounded = _BoundedSink(entry.uncompressedSize);
      if (entry.compressionMethod == 8) {
        io.ZLibDecoder(raw: true).startChunkedConversion(bounded)
          ..add(raw)
          ..close();
      } else {
        bounded.add(raw);
      }
      final data = bounded.bytes.takeBytes();
      if (data.length != entry.uncompressedSize ||
          getCrc32(data) != entry.crc32) {
        throw const OtaFirmwareException('Corrupt Clip archive');
      }
      contents[name] = data;
    }
    final json =
        jsonDecode(utf8.decode(contents.remove('manifest.json')!)) as Map;
    final files = json['files'] as List;
    if (json['format-version'] != 1 ||
        json['name'] != 'clip' ||
        files.isEmpty ||
        files.length != contents.length) {
      throw const OtaFirmwareException('Unexpected Clip manifest');
    }
    final images = <mcumgr.Image>[];
    for (final entry in files.cast<Map<String, dynamic>>()) {
      final index = int.tryParse(entry['image_index'].toString());
      final name = index == 0 ? 'clip.signed.bin' : 'ipc_radio.bin';
      final data = contents.remove(name);
      if (data == null ||
          index == null ||
          index < 0 ||
          index > 1 ||
          entry['type'] != 'application' ||
          entry['file'] != name ||
          entry['soc'] != 'nrf5340' ||
          entry['board'] != (index == 0 ? 'clip' : 'clip/nrf5340/cpunet') ||
          entry['load_address'] != (index == 0 ? 90624 : 16812032) ||
          _parseManifestInt(entry['size']) != data.length ||
          _parseManifestInt(entry['slot_index_primary']) != 1 + 2 * index ||
          _parseManifestInt(entry['slot_index_secondary']) != 2 + 2 * index) {
        throw const OtaFirmwareException('Wrong board, slot or image length');
      }
      validateManifestFileEntry(fileName: name, data: data, entry: entry);
      final image = _verify(data, index);
      if (index == 0 &&
          entry['version_MCUBOOT'] != '${image.version}+${image.build}') {
        throw const OtaFirmwareException('Manifest and signed version differ');
      }
      images.add(mcumgr.Image(image: index, data: data));
    }
    images.sort((a, b) => a.image.compareTo(b.image));
    if (images.first.image != 0) {
      throw const OtaFirmwareException('Application image missing');
    }
    return images;
  }

  static ClipImage _verify(Uint8List data, int index) {
    try {
      return ClipImage.verify(data, index);
    } catch (_) {
      throw const OtaFirmwareException(
          'Invalid Clip signature, size or image header');
    }
  }

  /// Re-check already parsed input before the native manager or debug bridge
  /// receives it. Do not trust mutable Image.hash, Image.slot or the filename.
  static String verifyImages(List<mcumgr.Image> images) {
    if (images.isEmpty || images.length > 2) {
      throw const OtaFirmwareException(
          'Expected a Clip application and optional radio');
    }
    String? version;
    for (var i = 0; i < images.length; i++) {
      final image = images[i];
      if (image.image != i || image.slot != null || image.hash != null) {
        throw const OtaFirmwareException(
            'Unexpected image index, slot or hash');
      }
      final verified = _verify(image.data, i);
      if (i == 0) version = verified.version;
    }
    return version!;
  }

  @visibleForTesting
  static void validateManifestFileEntry({
    required String fileName,
    required Uint8List data,
    required Map<String, dynamic> entry,
  }) {
    if (fileName.trim().isEmpty) {
      throw const OtaFirmwareException(
        'manifest.json entry is missing "file" name',
      );
    }

    final expectedSize = _parseManifestInt(entry['size']);
    if (expectedSize != null && data.length != expectedSize) {
      throw OtaFirmwareException(
        'Firmware binary size mismatch for $fileName: '
        'expected $expectedSize bytes, got ${data.length}',
      );
    }

    final expectedSha256 = _readManifestDigest(entry, const ['sha256', 'hash']);
    if (expectedSha256 != null) {
      final actual = sha256.convert(data).toString();
      if (actual != expectedSha256) {
        throw OtaFirmwareException(
          'Firmware binary SHA-256 mismatch for $fileName',
        );
      }
    }

    final expectedMd5 = _readManifestDigest(entry, const ['md5']);
    if (expectedMd5 != null) {
      final actual = md5.convert(data).toString();
      if (actual != expectedMd5) {
        throw OtaFirmwareException(
          'Firmware binary MD5 mismatch for $fileName',
        );
      }
    }
  }

  static int? _parseManifestInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value >= 0 ? value : null;
    return int.tryParse(value.toString());
  }

  static String? _readManifestDigest(
    Map<String, dynamic> entry,
    List<String> keys,
  ) {
    for (final key in keys) {
      final raw = entry[key];
      if (raw == null) continue;
      final normalized = raw.toString().trim().toLowerCase();
      if (normalized.isNotEmpty) return normalized;
    }
    return null;
  }

  /// Single `.bin` blob — wrapped as image index 0.
  static Future<List<mcumgr.Image>> processBin(Uint8List binData) async {
    if (binData.isEmpty) {
      throw const OtaFirmwareException('Firmware BIN is empty');
    }
    _verify(binData, 0);
    return [mcumgr.Image(image: 0, data: binData)];
  }

  /// Dispatch to [processZip] or [processBin] by file extension.
  static Future<List<mcumgr.Image>> processFile(io.File file) async {
    if (await file.length() > packageLimit) {
      throw const OtaFirmwareException('Package is too large');
    }
    final bytes = await file.readAsBytes();
    final name = file.path.split(RegExp(r'[/\\]')).last.toLowerCase();
    if (name.endsWith('.zip')) {
      return processZip(bytes);
    }
    if (name.endsWith('.bin')) {
      return processBin(bytes);
    }
    throw const OtaFirmwareException(
      'Unsupported firmware format — expected .zip or .bin',
    );
  }
}

/// Thrown when firmware parsing fails (missing manifest, empty bin, etc.).
class OtaFirmwareException implements Exception {
  final String message;
  const OtaFirmwareException(this.message);

  @override
  String toString() => 'OtaFirmwareException: $message';
}
