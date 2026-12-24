import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/db/clip_account.dart';
import '../data/clip_datagram_relay.dart';
import '../data/clip_management.dart';
import '../data/clip_service.dart';
import 'device_controller.dart';
import 'wifi_transfer_controller.dart';

/// The phone offers a path. The recorder decides when Wi-Fi has failed.
/// This provider follows physical links, independent of the selected screen.
final clipRelayProvider = ChangeNotifierProvider<ClipRelayController?>((ref) {
  if (!ClipAccount.enabled) return null;
  final api =
      ref.watch(clipServiceClientProvider(ClipManagement.controllerAccount));
  if (api == null) return null;
  final devices = ref.read(deviceControllerProvider.notifier);
  final controller = ClipRelayController(api);
  ref.listen(
      deviceControllerProvider
          .select((s) => (s.connection, s.backgroundConnectedIds)), (_, __) {
    final links = devices.uploadLinks;
    controller.update({
      for (final entry in links.entries)
        if (entry.value.uploadRelay != null)
          entry.key: ClipRelayLink.fromConnection(entry.value),
    });
  }, fireImmediately: true);
  return controller;
});

class ClipRelayLink {
  const ClipRelayLink({
    required this.identity,
    required this.notifications,
    required this.subscribe,
    required this.write,
    required this.payloadSize,
  });

  factory ClipRelayLink.fromConnection(SenseCraftVoiceConnection conn) {
    final relay = conn.uploadRelay!;
    return ClipRelayLink(
      identity: conn,
      notifications: relay.onValueReceived,
      subscribe: () async {
        if (!relay.isNotifying) await relay.setNotifyValue(true);
      },
      write: (bytes) async {
        if (!conn.device.isConnected) {
          throw const ManagementError('link_changed');
        }
        await relay.write(bytes, withoutResponse: true, timeout: 4);
      },
      payloadSize: () => conn.mtu.payloadSize,
    );
  }

  final Object identity;
  final Stream<List<int>> notifications;
  final Future<void> Function() subscribe;
  final Future<void> Function(List<int>) write;
  final int Function() payloadSize;
}

class ClipRelayController extends ChangeNotifier with WidgetsBindingObserver {
  ClipRelayController(this.api,
      {this.authorize = WifiTransferController.authorizedDevice}) {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    final state = binding.lifecycleState;
    _foreground = state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.detached;
  }

  final ClipManagement api;
  final Future<String?> Function(String, ClipManagement) authorize;
  final _links = <String, ClipRelayLink>{};
  final _paths = <String, _PhonePath>{};
  final _enabled = <String, bool>{};
  final _saving = <String>{};
  final _verifying = <String>{};
  Timer? _timer;
  bool _disposed = false;
  bool _foreground = true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_disposed || foreground == _foreground) return;
    _foreground = foreground;
    // The iPhone-only Keychain is inaccessible while locked. Retain only
    // already approved routes on their original BLE connection. Incoming
    // Bluetooth notifications drive forwarding until the app resumes.
    _schedule();
    if (foreground) unawaited(refresh(revalidate: true));
  }

  bool active(String id) => _paths[id]?.relay?.active == true;
  bool enabled(String id) => _enabled[id] ?? true;
  bool ready(String id) =>
      !_disposed &&
      _links.containsKey(id) &&
      _enabled.containsKey(id) &&
      !_saving.contains(id);
  bool get hasPaths => _paths.isNotEmpty;

  void withdraw(String id) {
    unawaited(_paths.remove(id)?.close());
  }

  static String _key(String id) => 'clip.phone-relay.$id';

  void update(Map<String, ClipRelayLink> links) {
    if (_disposed) return;
    for (final entry in _links.entries.toList()) {
      if (!identical(entry.value.identity, links[entry.key]?.identity)) {
        unawaited(_paths.remove(entry.key)?.close(notify: false));
        _links.remove(entry.key);
      }
    }
    for (final entry in links.entries) {
      if (_links.containsKey(entry.key)) continue;
      _links[entry.key] = entry.value;
      unawaited(_load(entry.key, entry.value));
    }
    _schedule();
  }

  void _schedule() {
    if (!_foreground || _links.isEmpty) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(const Duration(seconds: 15), (_) => refresh());
    }
  }

  Future<void> _load(String id, ClipRelayLink link) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed || _links[id] != link || _saving.contains(id)) return;
      _enabled[id] = prefs.getBool(_key(id)) ?? true;
      unawaited(_check(id));
      notifyListeners();
    } catch (_) {
      // Fail closed if this phone's network preference cannot be read.
      if (!_disposed && _links[id] == link) {
        _enabled[id] = false;
        notifyListeners();
      }
    }
  }

  Future<bool> setEnabled(String id, bool value) async {
    if (_disposed || !_saving.add(id)) return false;
    if (!value) {
      _enabled[id] = false;
      withdraw(id);
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setBool(_key(id), value) || _disposed) return false;
      _enabled[id] = value;
      unawaited(_check(id));
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving.remove(id);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refresh({bool revalidate = false, String? remoteId}) async {
    await Future.wait([
      for (final id in _links.keys)
        if (remoteId == null || remoteId == id)
          _check(id, revalidate: revalidate),
    ]);
  }

  // A second phone cannot offer ordinary uploads before it is linked.
  // Offer only a recorder-initiated DTLS proof for this explicit challenge.
  Future<void> verifyLink(String id, ClipTarget endpoint, String device,
      Future<void> Function() challenge) async {
    final link = _links[id];
    if (!_foreground ||
        link == null ||
        !ready(id) ||
        !enabled(id) ||
        active(id) ||
        !_verifying.add(id)) {
      throw const ManagementError('relay_unavailable');
    }
    final path = _PhonePath(link, _changed);
    bool connected() => ready(id) && enabled(id) && _links[id] == link;
    try {
      await _paths.remove(id)?.close();
      if (!connected()) throw const ManagementError('link_changed');
      _paths[id] = path;
      final target = await api.target();
      if (!endpoint.sameRoute(target)) {
        throw const ManagementError('scope_changed');
      }
      await path.offer(() async => (target, device), linkCheck: true);
      if (!connected() || path.relay == null) {
        throw const ManagementError('relay_unavailable');
      }
      await challenge();
      if (!connected() || path.relay == null) {
        throw const ManagementError('link_changed');
      }
    } finally {
      if (_paths[id] == path) _paths.remove(id);
      await path.close();
      _verifying.remove(id);
    }
  }

  void _changed() {
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  Future<void> _check(String id, {bool revalidate = false}) async {
    final link = _links[id];
    if (_disposed ||
        !_foreground ||
        link == null ||
        _enabled[id] != true ||
        _verifying.contains(id)) {
      return;
    }
    final path = _paths.putIfAbsent(id, () => _PhonePath(link, _changed));
    await path.offer(() async {
      final device = await authorize(id, api);
      if (device == null) return null;
      return (await api.target(), device);
    }, revalidate: revalidate, canVerify: () => _foreground);
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    for (final path in _paths.values) {
      unawaited(path.close());
    }
    _paths.clear();
    _links.clear();
    super.dispose();
  }
}

class _PhonePath {
  _PhonePath(this.link, this.changed);
  final ClipRelayLink link;
  final VoidCallback changed;
  ClipDatagramRelay? relay;
  StreamSubscription<List<int>>? _input;
  bool _closed = false;
  Completer<void>? _checking;
  Future<void>? _closing;
  (ClipTarget, String)? _verified;
  final _age = Stopwatch();

  Future<void> offer(Future<(ClipTarget, String)?> Function() verify,
      {bool revalidate = false,
      bool linkCheck = false,
      bool Function()? canVerify}) async {
    if (_closed) return;
    final pending = _checking;
    if (pending != null) {
      // A new Keychain binding can arrive during the initial unauthenticated
      // check. Coalesce its explicit refreshes without delaying keepalives.
      if (!revalidate) return;
      await pending.future;
      if (_closed || _checking != null) return;
    }
    if (canVerify?.call() == false) return;
    final check = _checking = Completer<void>();
    try {
      // Recheck both the Keychain binding and the authenticated server.
      if (_verified == null ||
          revalidate ||
          _age.elapsed >= const Duration(minutes: 2)) {
        final binding = await verify();
        if (_closed || canVerify?.call() == false) return;
        if (binding == null) {
          await _clear();
          return;
        }
        final (target, id) = binding;
        if (_verified?.$2 != id || _verified?.$1.sameRoute(target) != true) {
          await _clear();
          if (_closed) return;
        }
        _verified = binding;
        _age
          ..reset()
          ..start();
      }
      final (target, id) = _verified!;
      if (relay == null) {
        await link.subscribe();
        if (_closed) return;
        final path = ClipDatagramRelay(
            linkCheck: linkCheck,
            serviceId: target.serviceId,
            resolve: target.resolvePeer,
            port: target.port,
            device: id,
            payloadSize: link.payloadSize,
            write: link.write,
            onActive: (_) => changed());
        relay = path;
        _input = link.notifications.listen(path.accept,
            onError: (Object _) => _clear(),
            onDone: () => _clear(notify: false));
      }
      await relay!.advertise();
    } catch (_) {
      if (canVerify?.call() != false) await _clear();
    } finally {
      _checking = null;
      check.complete();
    }
  }

  Future<void> _clear({bool notify = true}) {
    _verified = null;
    unawaited(_input?.cancel());
    _input = null;
    if (relay != null) _closing = relay!.close(notify: notify);
    relay = null;
    return _closing ?? Future.value();
  }

  Future<void> close({bool notify = true}) {
    _closed = true;
    return _clear(notify: notify);
  }
}
