import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/db/clip_account.dart';
import 'clip_management.dart';
import 'clip_service.dart';
import 'device_repository.dart';

/// Kept alive by the iOS shell, including when no recorder is connected.
/// Replacing the client disposes the old queue before dispatching the next one.
final clipRegistrationProvider =
    ChangeNotifierProvider<ClipRegistration?>((ref) {
  if (!ClipAccount.enabled) return null;
  final client =
      ref.watch(clipServiceClientProvider(ClipManagement.controllerAccount));
  final repo = ref.watch(deviceRepositoryProvider).asData?.value;
  if (client == null || repo == null) return null;
  final sync = ClipRegistration(
      client,
      () async => {for (final d in await repo.listAll()) d.id: d.sn},
      repo.rememberRecorder);
  scheduleMicrotask(sync.refresh);
  return sync;
});

/// Server registration is independent of writing a PSK over the paired BLE
/// connection. Only a hardware ID learned from the recorder is sent to TLS.
class ClipRegistration extends ChangeNotifier {
  ClipRegistration(this.api, this._load, this._remember);

  final ClipManagement api;
  final Future<Map<String, String?>> Function() _load;
  final Future<void> Function(String, String) _remember;
  static final _hardware = RegExp(r'^[0-9a-f]{16}$');
  final _known = <String, String?>{};
  final _done = <String>{};
  final _paused = <String>{};
  final _errors = <String, String>{};
  final _sending = <String, Future<void>>{};
  bool _closed = false;
  bool _refreshing = false;
  Timer? _retry;

  int get unknown =>
      _known.values.where((id) => !_hardware.hasMatch(id ?? '')).length;
  int get registered => _done.length;
  int get waiting => _errors.length;
  bool get syncing => _refreshing || _sending.isNotEmpty;
  String? hardwareId(String remote) =>
      _hardware.hasMatch(_known[remote] ?? '') ? _known[remote] : null;
  String? errorFor(String remote) => _errors[_known[remote]];
  String? get issue => _errors.values.firstOrNull;
  String _pauseKey(String id) =>
      'clip.unlinked.${sha256.convert(utf8.encode('${api.bindingOrigin}|$id'))}';

  void _changed() {
    if (!_closed) notifyListeners();
  }

  Future<void> refresh() async {
    if (_closed || _refreshing) return;
    _refreshing = true;
    _retry?.cancel();
    _retry = null;
    _changed();
    try {
      final rows = await _load();
      if (_closed) return;
      _known
        ..clear()
        ..addAll(rows);
      final ids =
          rows.values.whereType<String>().where(_hardware.hasMatch).toSet();
      _errors.removeWhere((key, _) => !ids.contains(key));
      _done.retainAll(ids);
      for (final id in ids) {
        if (_closed) return;
        await _register(id);
      }
    } catch (_) {
      if (!_closed) _errors[''] = 'storage_error';
    } finally {
      _refreshing = false;
      _scheduleRetry();
      _changed();
    }
  }

  void _scheduleRetry() {
    if (!_closed &&
        _errors.values.any((e) =>
            e != 'controller_required' &&
            e != 'phone_limit' &&
            e != 'device_limit')) {
      _retry ??= Timer(const Duration(minutes: 1), refresh);
    }
  }

  Future<void> observe(String remote, String hardwareId) async {
    if (_closed ||
        !_hardware.hasMatch(hardwareId) ||
        remote.isEmpty ||
        _known[remote] == hardwareId &&
            (_done.contains(hardwareId) ||
                _paused.contains(hardwareId) ||
                _errors.containsKey(hardwareId))) {
      return;
    }
    try {
      if (_known[remote] != hardwareId) {
        await _remember(remote, hardwareId);
        if (_closed) return;
        _known[remote] = hardwareId;
      }
      await _register(hardwareId);
    } catch (_) {
      if (!_closed) _errors[hardwareId] = 'storage_error';
      _scheduleRetry();
      _changed();
    }
  }

  Future<void> _register(String id) {
    if (_closed || _done.contains(id) || _paused.contains(id)) {
      return Future.value();
    }
    return _sending.putIfAbsent(
        id,
        () => _send(id).whenComplete(() {
              _sending.remove(id);
              _scheduleRetry();
              _changed();
            }));
  }

  Future<void> _send(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_closed || _paused.contains(id)) return;
      if (prefs.getBool(_pauseKey(id)) == true) {
        _paused.add(id);
        return;
      }
      await api.register(id);
      if (_closed || _paused.contains(id)) return;
      _errors.remove(id);
      _done.add(id);
    } catch (e) {
      if (_closed || _paused.contains(id)) return;
      _errors[id] = e is ManagementError ? e.code : 'network_failed';
    }
  }

  /// A reservation without a grant can be dropped when removing the BLE
  /// shortcut. An active grant needs the explicit unlink flow in Uploads.
  Future<bool> prepareRemoval(String remote) async {
    final id = hardwareId(remote);
    if (id == null || _paused.contains(id)) return true;
    await _sending[id];
    if (_closed) return false;
    try {
      final state = await api.status(id);
      if (_closed || state['scope_id'] != null) return false;
      await pause(id);
      if (state['reserved_until'] != null) await api.revoke(id);
    } on ManagementError catch (e) {
      if (e.code != 'controller_required') rethrow;
      await pause(id);
    }
    return !_closed;
  }

  /// Unlink is explicit. A later app launch must not claim the slot again.
  Future<void> pause(String id) async {
    _paused.add(id);
    await _sending[id];
    await (await SharedPreferences.getInstance()).setBool(_pauseKey(id), true);
    _done.remove(id);
    _errors.remove(id);
    _changed();
  }

  Future<void> joined(String id) async {
    await (await SharedPreferences.getInstance()).remove(_pauseKey(id));
    _paused.remove(id);
    _errors.remove(id);
    _done.add(id);
    _changed();
  }

  @override
  void dispose() {
    _closed = true;
    _retry?.cancel();
    super.dispose();
  }
}
