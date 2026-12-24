import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'clip_management.dart';
import 'clip_service.dart';
import 'clip_tls.dart' show ClipTlsChannel;

final clipFirmwareProvider = Provider<ClipFirmwareCatalog>((ref) {
  final service =
      ref.watch(clipServiceClientProvider(ClipManagement.controllerAccount));
  if (service == null) throw const ManagementError('missing_server');
  return ClipFirmwareCatalog(service);
});

class ClipFirmwareCatalog {
  final ClipManagement service;
  const ClipFirmwareCatalog(this.service);

  Future<ClipFirmware?> check(String current) async {
    final release =
        ClipFirmware.fromJson(await service.command('firmware_info'));
    return release.newerThan(current) ? release : null;
  }

  Future<Uint8List> fetch(ClipFirmware release,
      {required bool Function() cancelled,
      required void Function(int, int) progress}) async {
    final conn = await service.connect();
    try {
      return await release.download(conn,
          cancelled: cancelled, progress: progress);
    } finally {
      conn.close();
    }
  }
}

/// A release references a signed APP image on the same, authenticated socket
/// endpoint. The device version is used locally for comparison only.
class ClipFirmware {
  final String version, digest, channel;
  final int size;
  final bool hardwareVerified;
  const ClipFirmware._(this.version, this.digest, this.size, this.channel,
      this.hardwareVerified);

  static final _pattern = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,5})$');

  factory ClipFirmware.fromJson(Object? json) {
    if (json is! ManagementJson ||
        json['board'] != 'clip/nrf5340/cpuapp' ||
        json['version'] is! String ||
        !_pattern.hasMatch(json['version']) ||
        json['bytes'] is! int ||
        json['bytes'] <= 848 ||
        json['bytes'] > 950272 ||
        json['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(json['sha256']) ||
        !const {'test', 'stable'}.contains(json['channel']) ||
        json['hardware_verified'] is! bool) {
      throw const ManagementError('invalid_response');
    }
    return ClipFirmware._(json['version'], json['sha256'], json['bytes'],
        json['channel'], json['hardware_verified']);
  }

  bool newerThan(String current) {
    final installed = _pattern.firstMatch(
        current.trim().replaceFirst(RegExp('^[vV]'), '').split('+').first);
    final candidate = _pattern.firstMatch(version)!;
    if (installed == null) throw const ManagementError('invalid_version');
    for (var i = 1; i <= 3; i++) {
      final order =
          int.parse(candidate[i]!).compareTo(int.parse(installed[i]!));
      if (order != 0) return order > 0;
    }
    return false;
  }

  Future<Uint8List> download(ClipTlsChannel conn,
      {bool Function()? cancelled, void Function(int, int)? progress}) async {
    final bytes = Uint8List(size);
    var offset = 0;
    while (offset < size) {
      if (cancelled?.call() == true) throw const ManagementError('cancelled');
      final reply = await conn
          .call('firmware_read', {'sha256': digest, 'offset': offset});
      if (cancelled?.call() == true) throw const ManagementError('cancelled');
      if (reply is! ManagementJson ||
          reply['offset'] != offset ||
          reply['base64'] is! String) {
        throw const ManagementError('invalid_response');
      }
      final block = base64Decode(reply['base64']);
      if (block.isEmpty ||
          block.length > 49152 ||
          offset + block.length > size) {
        throw const ManagementError('invalid_response');
      }
      bytes.setRange(offset, offset + block.length, block);
      offset += block.length;
      progress?.call(offset, size);
    }
    if (sha256.convert(bytes).toString() != digest) {
      throw const ManagementError('firmware_changed');
    }
    return bytes;
  }
}
