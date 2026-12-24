import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

/// A recorder's factory ID survives a rename, a new server or a new BLE ID.
/// A local device without a reported serial still has its own iOS identifier.
extension ClipPhotoIdentity on Device {
  String get ownerPhotoId {
    final serial = sn?.trim().toLowerCase();
    return serial != null && RegExp(r'^[0-9a-f]{16}$').hasMatch(serial)
        ? 'clip:$serial'
        : 'ble:$id';
  }
}

final clipOwnerPhotoProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>((ref, id) => ClipOwnerPhotos.read(id));

/// Only the cropped image is kept. Never store a Photos URL or share it
/// through the recording, registration or account services.
abstract final class ClipOwnerPhotos {
  static const _channel = MethodChannel('cc.seeed.voice/settings');

  static Future<File> _file(String id) async {
    final dir = await _channel.invokeMethod<String>('clipOwnerPhotoDirectory');
    if (dir == null || !p.isAbsolute(dir)) {
      throw const FileSystemException('Photo directory unavailable');
    }
    return File(p.join(dir, '${sha256.convert(utf8.encode(id))}.png'));
  }

  static Future<Uint8List?> read(String id) async {
    final file = await _file(id);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  static Future<void> save(String id, Uint8List? png) async {
    final file = await _file(id);
    if (png == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    // A failed write must not corrupt the previous photo.
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsBytes(png, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
