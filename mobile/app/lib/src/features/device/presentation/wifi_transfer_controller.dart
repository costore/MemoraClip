import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import '../../../core/db/account_db_key.dart';
import '../../../core/db/clip_account.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import '../../../core/platform/credential_store.dart';
import '../data/clip_management.dart';
import '../data/clip_service.dart';
import '../data/clip_registration.dart';
import 'device_controller.dart';

typedef ConfirmClip = Future<String?> Function();

/// A local dialog action. Never forwarded as a credential or command.
const requestAnotherClipCode = ClipUploadControl.renewCode;
typedef UploadInfo = Map<String, dynamic>;

/// The archive cursor counts consecutive acknowledged bytes, including reused
/// blocks. Live acknowledgements can be scattered throughout the recording.
class ClipUploadProgress {
  const ClipUploadProgress._(
      this.done, this.total, this.livePercent, this.awaitingReceipt);

  final int done;
  final int total;
  final int? livePercent;
  final bool awaitingReceipt;

  bool get showProgress =>
      !awaitingReceipt && (livePercent == null || done > 0);
  double get fraction => done / total;
  int get percent => done * 100 ~/ total;
}

final wifiTransferControllerProvider = ChangeNotifierProvider.autoDispose
    .family<WifiTransferController, String>((ref, id) {
  final account = ClipAccount.enabled
      ? ClipManagement.controllerAccount
      : ref.watch(accountDbKeyProvider);
  final device = ref.read(deviceControllerProvider.notifier);
  final model = WifiTransferController(
    id,
    getControl: () => device.uploadControl(id),
    management:
        account == null ? null : ref.watch(clipServiceClientProvider(account)),
    account: account,
    registry:
        ClipAccount.enabled ? () => ref.read(clipRegistrationProvider) : null,
  );
  ref.listen(deviceControllerProvider.select((v) => v.connection),
      (_, next) => model.connectionChanged());
  scheduleMicrotask(model.start);
  return model;
});

/// Owns no audio transport. Closing this page or losing Bluetooth only stops
/// status queries. Retry and auto-upload are explicit Clip control requests.
class WifiTransferController extends ChangeNotifier
    with WidgetsBindingObserver {
  WifiTransferController(
    this.remoteId, {
    required this.getControl,
    required this.management,
    required this.account,
    this.registry,
  }) {
    WidgetsBinding.instance.addObserver(this);
  }

  final ClipRegistration? Function()? registry;

  final String remoteId;
  final ClipUploadControl? Function() getControl;
  final ClipManagement? management;
  final String? account;
  Timer? _timer;
  bool _closed = false;
  bool _foreground = true;
  int _epoch = 0;
  bool _refreshAgain = false;
  Completer<void>? _backgroundRead;
  bool _changingLive = false;
  bool busy = false;
  bool showingProgress = false;
  bool _networkEdited = false;
  bool scanned = false;
  bool previousScan = false;
  bool unsupported = false;
  String? error;
  String? serviceError;
  bool connected = false;
  ClipTarget? target;
  UploadInfo status = const {};
  UploadInfo serverGrant = const {};
  UploadInfo live = const {};
  UploadInfo cloudLive = const {};
  String? liveError;
  List<String> profiles = const [];
  int? _openMask;
  bool get supportsOpen => canManage && _openMask != null;
  bool openNetwork(int index) =>
      supportsOpen &&
      index >= 0 &&
      index < profiles.length &&
      (_openMask! & (1 << index)) != 0;
  List<WifiNetwork> scans = const [];
  List<UploadInfo> jobs = const [];
  List<UploadInfo> history = const [];

  bool get canSeeCloud => !_closed && _canAccessCloud;
  bool get supportsCatalog => canManage && status['catalog'] == 1;
  bool get archiveCleanup => canManage && status['archive_cleanup'] == true;
  int get cleanupCount {
    final n = status['cleaning'];
    return archiveCleanup && matchesAccount && n is int && n > 0 ? n : 0;
  }

  bool get canReadCatalog =>
      supportsCatalog && !active && live['recording'] != true;
  bool catalogRead = false;
  bool moreDevice = false;
  List<UploadInfo> onDevice = const [];

  void _clearCatalog() {
    catalogRead = false;
    moreDevice = false;
    onDevice = const [];
  }

  // An explicit request only. Never turn a reconnect, background refresh or
  // a list scroll into an SD card scan. Each read covers four summaries.
  Future<bool> loadDevicePage({bool more = false}) => _run((epoch) async {
        final link = getControl();
        final id = device;
        if (link == null || id == null || !connected) {
          throw const ManagementError('link_changed');
        }
        if (!canReadCatalog || more && (!moreDevice || onDevice.isEmpty)) {
          throw const ManagementError('busy');
        }
        final before = more ? onDevice.last['session'] as String : null;
        if (!more) _clearCatalog();
        try {
          await _readClip(epoch, full: false);
          if (device != id ||
              !canReadCatalog ||
              more &&
                  (onDevice.isEmpty || onDevice.last['session'] != before)) {
            throw const ManagementError('link_changed');
          }
          final page = await link.recordingPage(before: before);
          _check(epoch);
          onDevice = [...onDevice, ...page['sessions'] as List<UploadInfo>];
          moreDevice = page['more'] == true;
          catalogRead = true;
        } catch (e) {
          _check(epoch);
          _clearCatalog();
          rethrow;
        }
      });

  static const _pageSize = 8;
  static const _historyPageSize = 20;
  bool _olderReceipts = false;
  bool get hasMoreHistory => history.isNotEmpty && _olderReceipts;
  int _offset = 0;
  String? _linkedDevice;
  String? _linkedScope;
  String? get device =>
      status['device'] as String? ??
      _linkedDevice ??
      (_closed ? null : registry?.call()?.hardwareId(remoteId));
  bool get owned => connected && status['owned'] == true;
  bool get active => connected && status['active'] == true;
  ClipUploadProgress? get uploadProgress {
    final phase = status['phase'];
    final total = status['total'];
    final done = status['done'] ?? 0;
    if (!active ||
        !matchesAccount ||
        (phase != 'sending' && phase != 'committing') ||
        total is! int ||
        total <= 0 ||
        done is! int ||
        done < 0 ||
        done > total) {
      return null;
    }
    return ClipUploadProgress._(done, total, _liveCoverage(total),
        phase == 'committing' || done == total);
  }

  // Use live coverage only while preparing the matching archive. Never add
  // it to the cursor, which already includes blocks the server could reuse.
  int? _liveCoverage(int total) {
    if (live['recording'] != false) return null;
    final session = live['session'];
    final captured = live['captured_frames'];
    final confirmed = live['confirmed_frames'];
    if (session is! String ||
        !RegExp(r'^\d{14}$').hasMatch(session) ||
        status['session'] != session ||
        captured is! int ||
        captured < 1 ||
        confirmed is! int ||
        confirmed < 1 ||
        confirmed > captured ||
        total != captured * 82) {
      return null;
    }
    return confirmed * 100 ~/ captured;
  }

  // A manual join uses the same phase as an automatic probe. Only the
  // recorder knows whether it can yield without interrupting a transfer.
  bool get probingWifi =>
      active &&
      status['wifi_probe'] == true &&
      const {'starting', 'indexing', 'joining'}.contains(status['phase']) &&
      live['recording'] != true;
  bool get canManageWifi =>
      canManage &&
      !busy &&
      status['wifi_idle'] != false &&
      live['recording'] != true &&
      (!active || probingWifi);
  // Saving credentials uses internal storage. Scans and tests need the radio.
  bool get canEditWifi =>
      canManage &&
      !busy &&
      (status.containsKey('wifi_edit')
          ? status['wifi_edit'] == true
          : canManageWifi);
  bool get loggedIn => target != null;
  bool get hasPreviousJobs => _offset > 0;
  bool get hasMoreJobs =>
      _offset + jobs.length < (status['count'] as int? ?? 0);
  bool get _linked =>
      _linkedDevice != null &&
      _linkedDevice == device &&
      _linkedScope != null &&
      _linkedScope == status['scope_id'];
  bool get matchesAccount =>
      loggedIn &&
      _linked &&
      (serverGrant['scope_id'] == _linkedScope ||
          serverGrant['pending_scope_id'] == _linkedScope);
  bool get serverMatches =>
      matchesAccount && serverGrant['scope_id'] == _linkedScope;
  bool get pendingForClip =>
      matchesAccount &&
      serverGrant['pending'] == true &&
      serverGrant['pending_scope_id'] == _linkedScope;
  bool get serverActive => serverMatches && serverGrant['active'] == true;
  bool get grantExpired =>
      matchesAccount &&
      !serverActive &&
      !pendingForClip &&
      (serverGrant['expires'] is int || serverGrant['activate_by'] is int);
  bool get needsServerCheck => serverActive && status['authorized'] != true;
  bool get canManage => connected && !unsupported && status.isNotEmpty;
  // Saving a name and password is not proof of a successful Wi-Fi join.
  // A completed test normally powers the radio down, so do not require wifi=true.
  bool get wifiReady {
    final selected = status['profile'];
    return canManage &&
        !_networkEdited &&
        profiles.isNotEmpty &&
        status['joined'] == true &&
        (selected == null ||
            selected is int && selected >= 0 && selected < profiles.length);
  }

  // A supported relay may be offered only after the first grant is installed.
  // Its existence permits setup. Only an actual DTLS check can finish setup.
  bool get supportsPhoneRelay =>
      canManage &&
      status['relay_ready'] is bool &&
      status['relay_verified'] is bool;
  bool get phoneOnly => supportsPhoneRelay && profiles.isEmpty;
  bool get needsRelayUpdate =>
      canManage &&
      profiles.isEmpty &&
      status.containsKey('relaying') &&
      !supportsPhoneRelay;
  bool get hasUploadPath => profiles.isNotEmpty || supportsPhoneRelay;
  bool get relayVerified =>
      supportsPhoneRelay &&
      status['relay_ready'] == true &&
      status['relay_verified'] == true;

  bool get setupReady =>
      (wifiReady || relayVerified) &&
      automaticEnabled &&
      canUpload &&
      serverActive &&
      !pendingForClip &&
      serviceError == null &&
      status['verified'] == true &&
      status['authorized'] == true;

  /// Re-read both ends before making a first-time setup permanent.
  Future<bool> verifySetup() async {
    if (!setupReady || busy) return false;
    final id = device;
    final scope = _linkedScope;
    final ok = await _run((epoch) async {
      await _readClip(epoch);
      await _readServer(epoch);
      _check(epoch);
      if (!setupReady || id != device || scope != _linkedScope) {
        throw const ManagementError('scope_changed');
      }
    });
    return ok &&
        !_closed &&
        setupReady &&
        id == device &&
        scope == _linkedScope;
  }

  bool get linkRequired => serverGrant['link_required'] == true;

  ClipLinkedPhones? get linkedPhones {
    final id = device;
    if (!loggedIn || id == null || linkRequired || serviceError != null) {
      return null;
    }
    return ClipLinkedPhones.fromStatus(serverGrant, id);
  }

  bool get canLink =>
      canManage &&
      !active &&
      linkRequired &&
      hasUploadPath &&
      status['provisioned'] == true &&
      target?.matches(status['server'].toString(), status['port'] as int?) ==
          true &&
      RegExp(r'^[0-9a-f]{32}$').hasMatch(status['scope_id']?.toString() ?? '');
  bool get needsServiceSync =>
      canManage &&
      status['provisioned'] == true &&
      target != null &&
      (!target!.installedOn(status) || !linkRequired && !matchesAccount);
  bool get needsDnsUpdate =>
      canManage &&
      target?.requiresNamedRoute == true &&
      status['host'] is! String;

  bool get canSyncName =>
      needsServiceSync &&
      !needsDnsUpdate &&
      status['host'] is String &&
      serverActive &&
      serverGrant['renewable'] == true &&
      target!.serviceName != null &&
      target!.serviceName == serverGrant['route_host'] &&
      target!.matches(status['server'].toString(), status['port'] as int?);

  bool get canRotate =>
      canManage &&
      matchesAccount &&
      status['provisioned'] == true &&
      target!.installedOn(status);
  bool get canRenew => canRotate && serverGrant['renewable'] == true;
  bool get canUpload =>
      canRotate &&
      (pendingForClip || serverMatches && serverGrant['active'] == true);
  bool get supportsBackfill => canManage && status['backfill'] == true;
  bool get automaticEnabled => canManage && status['auto'] == true;
  bool get supportsLive => canManage && status['live'] == true;
  bool get liveEnabled => supportsLive && live['enabled'] == true;
  bool get cloudAllowsLive => cloudLive['allowed'] == true && _canAccessCloud;
  bool get liveSwitchOn {
    if (!connected) return cloudAllowsLive;
    if (cloudAllowsLive && cloudLive['streaming'] == true) return true;
    return liveEnabled &&
        (cloudAllowsLive || !serverActive || liveError != null);
  }

  // A read can be joined. A second write or a second prompt cannot.
  bool get liveSwitchBusy => _changingLive || busy && _backgroundRead == null;
  bool get checkingLive => _changingLive && busy;
  bool get canCheckLive =>
      supportsLive &&
      automaticEnabled &&
      status['provisioned'] == true &&
      management != null &&
      !linkRequired;
  bool get _canAccessCloud =>
      loggedIn &&
      device == _linkedDevice &&
      _linkedScope != null &&
      serverGrant['scope_id'] == _linkedScope &&
      serverGrant['active'] == true &&
      (!connected || _linked);
  bool get canEnableLive =>
      supportsLive &&
      automaticEnabled &&
      serverActive &&
      canUpload &&
      !pendingForClip &&
      !active &&
      hasUploadPath &&
      live['recording'] == false &&
      cloudLive['scope_id'] == _linkedScope &&
      liveError == null;
  bool get canDisableLive =>
      cloudAllowsLive ||
      (liveEnabled &&
          hasLinkedUploader &&
          !active &&
          live['recording'] == false);
  bool get hasLinkedUploader =>
      automaticEnabled &&
      _linked &&
      status['provisioned'] == true &&
      (!loggedIn || matchesAccount);

  // A saved device in the global database alone cannot authorize a cold
  // reconnect. Require the same account, TLS target, BLE id and grant scope.
  static Future<bool> mayRestore(String remoteId, ClipManagement api) async =>
      await authorizedDevice(remoteId, api) != null;

  static Future<String?> authorizedDevice(
      String remoteId, ClipManagement api) async {
    if (remoteId.isEmpty || api.account == ClipManagement.offlineTest) {
      return null;
    }
    try {
      final saved =
          await CredentialStore.read(_bindingFor(api.account, api, remoteId));
      if (saved == null) return null;
      final item = jsonDecode(saved) as UploadInfo;
      final id = item['device'] as String;
      final scope = item['scope'] as String;
      if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id) ||
          !RegExp(r'^[0-9a-f]{32}$').hasMatch(scope)) {
        return null;
      }
      final grant = await api.status(id);
      return grant['device'] == id &&
              (grant['active'] == true && grant['scope_id'] == scope ||
                  grant['pending'] == true &&
                      grant['pending_scope_id'] == scope)
          ? id
          : null;
    } catch (_) {
      return null;
    }
  }

  String get _binding => _bindingFor(account, management, remoteId);

  static String _bindingFor(
          String? account, ClipManagement? management, String remoteId) =>
      'clip.link.${sha256.convert(utf8.encode('$account|${management?.bindingOrigin}|$remoteId'))}';

  Future<bool> hasStoredBinding() async =>
      account != null &&
      management != null &&
      await CredentialStore.read(_binding) != null;

  Future<void> start() async {
    if (_closed) return;
    if (account != null && management != null) {
      try {
        final saved = await CredentialStore.read(_binding);
        if (saved != null) {
          final item = jsonDecode(saved) as UploadInfo;
          _linkedDevice = item['device'] as String;
          _linkedScope = item['scope'] as String;
        }
      } catch (_) {
        serviceError = 'keychain_failed';
      }
    }
    await refresh();
  }

  void connectionChanged() {
    if (_closed) return;
    ++_epoch;
    _clearCatalog();
    _offset = 0;
    unsupported = false;
    connected = false;
    status = const {};
    live = const {};
    cloudLive = const {};
    liveError = null;
    scans = const [];
    _openMask = null;
    _networkEdited = false;
    scanned = false;
    previousScan = false;
    profiles = const [];
    jobs = const [];
    _refreshAgain = true;
    scheduleMicrotask(refresh);
  }

  static String failure(Object error) => switch (error) {
        ClipControlException e => e.code,
        ManagementError e => e.code,
        FormatException _ => 'invalid_parameter',
        TimeoutException _ => 'control_timeout',
        _ => 'control_failed',
      };

  void _notify() {
    if (!_closed) notifyListeners();
  }

  void _check(int epoch) {
    if (_closed || _epoch != epoch) throw const ManagementError('link_changed');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_closed || resumed == _foreground) return;
    _foreground = resumed;
    _timer?.cancel();
    // Keep BLE capacity for the relay. UI polls would also need to read the
    // phone identity from the Keychain, which is protected while locked.
    if (resumed && !busy && !_changingLive) {
      unawaited(refresh(silent: true));
    }
  }

  void _scheduleRefresh() {
    _timer?.cancel();
    if (_closed ||
        !_foreground ||
        busy ||
        _changingLive ||
        !(connected && !unsupported || cloudAllowsLive)) {
      return;
    }
    final fast = active || pendingForClip || cloudLive['streaming'] == true;
    _timer =
        Timer(Duration(seconds: fast ? 2 : 15), () => refresh(silent: true));
  }

  // Don't start a periodic BLE query while a password or permission prompt
  // is open. A real disconnect still invalidates the operation immediately.
  Future<T> networkInput<T>(Future<T> input) async {
    _timer?.cancel();
    try {
      return await input;
    } finally {
      _scheduleRefresh();
    }
  }

  Future<bool> _run(Future<void> Function(int epoch) work,
      {bool silent = false}) async {
    if (_closed || busy) return false;
    final generation = _epoch;
    _timer?.cancel();
    if (silent) _backgroundRead = Completer<void>();
    busy = true;
    showingProgress = !silent;
    if (!silent) error = null;
    _notify();
    try {
      await work(generation);
      return true;
    } catch (e) {
      if (generation == _epoch) error = failure(e);
      return false;
    } finally {
      busy = false;
      showingProgress = false;
      _backgroundRead?.complete();
      _backgroundRead = null;
      _notify();
      if (!_closed) {
        if (_refreshAgain) {
          _refreshAgain = false;
          scheduleMicrotask(refresh);
        } else {
          _scheduleRefresh();
        }
      }
    }
  }

  Future<void> _readClip(int generation, {bool full = true}) async {
    final control = getControl();
    connected = control != null;
    if (control == null) {
      _clearCatalog();
      status = const {};
      live = const {};
      jobs = const [];
      profiles = const [];
      return;
    }
    unsupported = false;
    final UploadInfo data;
    try {
      data = await control.status();
    } on ClipControlException catch (e) {
      _check(generation);
      if (e.code != 'control_failed') rethrow;
      unsupported = true;
      _clearCatalog();
      status = const {};
      live = const {};
      jobs = const [];
      profiles = const [];
      return;
    }
    _check(generation);
    final count = data['count'];
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(data['device']?.toString() ?? '') ||
        count is! int ||
        count < 0 ||
        count > 65536) {
      throw const ManagementError('invalid_device');
    }
    if (data['catalog'] != 1 ||
        data['active'] == true ||
        status['count'] != count ||
        status['device'] != data['device'] ||
        status['scope_id'] != data['scope_id'] ||
        status['cleaning'] != data['cleaning']) {
      _clearCatalog();
    }
    final changed = status['count'] != count ||
        status['cleaning'] != data['cleaning'] ||
        status['queued'] != data['queued'] ||
        status['phase'] != data['phase'] ||
        status['scope_id'] != data['scope_id'];
    if (status['device'] != data['device'] ||
        status['scope_id'] != data['scope_id']) {
      cloudLive = const {};
      liveError = null;
      jobs = const [];
      history = const [];
      _offset = 0;
    }
    status = data;
    unawaited(registry?.call()?.observe(remoteId, data['device'] as String));
    live = const {};
    if (supportsLive) {
      final current = await control.liveStatus();
      _check(generation);
      live = current;
      if (live['recording'] == true) _clearCatalog();
    }
    if (full || changed) {
      final networks = await control.networkProfiles();
      _check(generation);
      profiles = networks.names;
      _openMask = networks.openMask;
      jobs = const [];
    }
  }

  Future<void> _readJobs(int epoch) async {
    final control = getControl();
    if (control == null ||
        !matchesAccount ||
        (ClipAccount.enabled &&
            archiveCleanup &&
            status['queued'] == 0 &&
            cleanupCount == 0)) {
      jobs = const [];
      return;
    }
    final count = status['count'] as int;
    if (_offset >= count) _offset = 0;
    final result = <UploadInfo>[];
    // At most one page of small receipts per explicit request. Never request
    // audio, bookmarks, metadata or an index of historical recordings.
    for (var i = _offset; i < min(_offset + _pageSize, count); i++) {
      _check(epoch);
      final entry = await control.queueEntry(count - 1 - i);
      _check(epoch);
      if (entry['index'] != count - 1 - i ||
          !RegExp(r'^[0-9]{14}$')
              .hasMatch(entry['session']?.toString() ?? '')) {
        throw const ManagementError('invalid_device');
      }
      result.add(entry);
    }
    jobs = result;
  }

  Future<void> _readLiveServer(int epoch) async {
    final api = management;
    final id = _linkedDevice;
    final scope = _linkedScope;
    liveError = null;
    if (api == null ||
        id == null ||
        scope == null ||
        !_canAccessCloud ||
        serverGrant['live_supported'] != true) {
      cloudLive = const {};
      return;
    }
    try {
      final value = await api.liveStatus(id, scope);
      _check(epoch);
      if (value['scope_id'] != scope || !_canAccessCloud) {
        throw const ManagementError('scope_changed');
      }
      cloudLive = value;
    } catch (e) {
      _check(epoch);
      cloudLive = const {};
      liveError = failure(e);
      if (const {
        'login_required',
        'controller_required',
        'controller_denied',
        'access_denied'
      }.contains(liveError)) {
        _forgetSession();
      }
    }
  }

  /// Let the tap survive a background poll, but never carry consent over to
  /// another BLE connection, device or upload grant. Do not queue a write for
  /// later if the recorder is actually recording or transferring.
  Future<bool> requestLiveSwitch(bool enable, ConfirmClip prompt,
      Future<bool> Function(ClipTarget target) consent) async {
    if (_closed || liveSwitchBusy) return false;
    final epoch = _epoch;
    final id = device;
    final scope = _linkedScope;
    bool current() =>
        !_closed && epoch == _epoch && id == device && scope == _linkedScope;
    _changingLive = true;
    _timer?.cancel();
    _notify();
    try {
      final read = _backgroundRead;
      if (read != null) await read.future;
      if (!current()) return false;
      if (enable == liveSwitchOn) return true;
      if (!enable) return await disableLive(prompt);
      // Status can still say "joining" after the Wi-Fi probe has finished.
      // Recheck on demand instead of waiting for the next periodic refresh.
      if (!canEnableLive) {
        await refresh();
        if (!current() || error != null) return false;
        if (liveSwitchOn) return true;
      }
      if (!canEnableLive || !await consent(target!) || !current()) return false;
      return await enableLive(prompt);
    } finally {
      _changingLive = false;
      _notify();
      _scheduleRefresh();
    }
  }

  Future<bool> enableLive(ConfirmClip prompt) => _run((epoch) async {
        final api = management;
        final link = getControl();
        final id = device;
        final scope = _linkedScope;
        if (api == null ||
            link == null ||
            id == null ||
            scope == null ||
            !canEnableLive) {
          throw const ManagementError('scope_changed');
        }
        await _confirm(link, epoch, prompt, fresh: true);
        await _readClip(epoch);
        await _readServer(epoch);
        if (!canEnableLive || id != device || scope != _linkedScope) {
          throw const ManagementError('scope_changed');
        }
        // A response may be lost after either end has committed. Block the
        // stream at the receiver in that case, even after a BLE disconnect.
        try {
          await api.allowLive(id, scope, true);
          _check(epoch);
          await link.setLive(true);
          _check(epoch);
          await _readClip(epoch, full: false);
          await _readLiveServer(epoch);
          if (!liveEnabled || !cloudAllowsLive || !serverActive) {
            throw const ManagementError('live_unconfirmed');
          }
        } catch (_) {
          try {
            await api.allowLive(id, scope, false);
            if (!_closed && epoch == _epoch && scope == _linkedScope) {
              _receiverStopped(scope);
            }
          } catch (_) {
            throw const ManagementError('live_unconfirmed');
          }
          rethrow;
        }
      });

  void _receiverStopped(String scope) {
    cloudLive = {'scope_id': scope, 'allowed': false, 'streaming': false};
    liveError = null;
  }

  Future<bool> disableLive(ConfirmClip prompt) => _run((epoch) async {
        final api = management;
        final id = device;
        final scope = _linkedScope;
        if (api == null || id == null || scope == null || !canDisableLive) {
          throw const ManagementError('scope_changed');
        }
        Object? cloudFailure;
        if (cloudAllowsLive) {
          // Stop accepting frames even if the phone has left BLE range or
          // the Clip is busy recording and cannot answer an ownership prompt.
          try {
            await api.allowLive(id, scope, false);
            _check(epoch);
            _receiverStopped(scope);
          } catch (e) {
            _check(epoch);
            cloudFailure = e;
          }
        }
        final link = getControl();
        if (link != null &&
            liveEnabled &&
            hasLinkedUploader &&
            !active &&
            live['recording'] == false) {
          await _confirm(link, epoch, prompt, fresh: true);
          await _readClip(epoch, full: false);
          if (!hasLinkedUploader || id != device || scope != _linkedScope) {
            throw const ManagementError('scope_changed');
          }
          await link.setLive(false);
          _check(epoch);
          await _readClip(epoch, full: false);
          if (liveEnabled) throw const ManagementError('live_unconfirmed');
        }
        if (cloudFailure != null) throw cloudFailure;
      });

  Future<({List<UploadInfo> rows, bool more})> _readHistory(
      ClipManagement api, String id, bool sameScope) async {
    final previous = history;
    final more = _olderReceipts;
    final reports = await api.history(id);
    final full =
        reports.where((r) => r['live'] != true).length == _historyPageSize;
    if (!sameScope || !full) return (rows: reports, more: full);

    // Only saved sessions count towards the page cursor. A backfill may
    // predate everything on page one, and can finish while we scroll.
    final last = reports.last['session'] as String;
    final overlap =
        previous.indexWhere((r) => r['live'] != true && r['session'] == last);
    if (overlap < 0) return (rows: reports, more: true);
    final merged = [...reports, ...previous.skip(overlap + 1)];
    for (final preview in previous.takeWhile((r) => r['live'] == true)) {
      final sid = preview['session'] as String;
      if (sid.compareTo(last) >= 0 || merged.any((r) => r['session'] == sid)) {
        continue;
      }
      final prior = merged.lastIndexWhere((r) =>
          r['live'] != true && (r['session'] as String).compareTo(sid) > 0);
      if (prior == merged.length - 1 && more) continue;
      // Recheck just the affected range before adding a receipt. Revocation
      // or expiry can remove a preview without the recording being saved.
      final page =
          await api.history(id, before: merged[prior]['session'] as String);
      for (final entry in page) {
        if (entry['session'] == sid) {
          merged.insert(prior + 1, entry);
          break;
        }
      }
    }
    return (rows: merged, more: more);
  }

  bool _pollingHistory = false;

  // Regular uploads can start on an empty library with live capture off.
  // Poll only while the library is visible, without touching the BLE queue.
  Future<void> refreshLiveHistory() async {
    final api = management;
    final id = device;
    if (!_foreground ||
        _pollingHistory ||
        showingProgress ||
        api == null ||
        id == null ||
        !canSeeCloud) {
      return;
    }
    final epoch = _epoch;
    final scope = _linkedScope;
    final previous = history;
    bool current() =>
        epoch == _epoch &&
        !showingProgress &&
        canSeeCloud &&
        device == id &&
        scope == _linkedScope &&
        identical(previous, history);
    _pollingHistory = true;
    try {
      final page = await _readHistory(api, id, true);
      if (current()) {
        history = page.rows;
        _olderReceipts = page.more;
        _notify();
      }
    } on ManagementError catch (e) {
      if (current() &&
          const {
            'login_required',
            'controller_required',
            'controller_denied',
            'access_denied',
            'scope_changed',
            'unauthorized',
            'denied'
          }.contains(e.code)) {
        _forgetSession();
        serviceError = e.code;
        _notify();
      }
    } catch (_) {
      // A transient network failure does not invalidate the last cloud page.
    } finally {
      _pollingHistory = false;
    }
  }

  Future<void> _readServer(int epoch, {bool silent = false}) async {
    final api = management;
    if (api == null || _closed) return;
    try {
      final destination = await api.target();
      _check(epoch);
      final id = device;
      UploadInfo grant = const {};
      if (id != null) {
        try {
          grant = await api.status(id);
        } on ManagementError catch (error) {
          if (error.code != 'controller_required') rethrow;
          // A second phone can verify a paired recorder. Do not try to
          // overwrite a grant that this phone cannot use.
          grant = const {'link_required': true};
        }
      }
      _check(epoch);
      if (grant['device'] != null && grant['device'] != id) {
        throw const ManagementError('scope_changed');
      }
      final scope = status['scope_id'];
      if (id != null &&
          connected &&
          !_linked &&
          grant['device'] == id &&
          (grant['phone_count'] as int? ?? 0) > 0 &&
          status['provisioned'] == true &&
          scope is String &&
          RegExp(r'^[0-9a-f]{32}$').hasMatch(scope) &&
          destination.matches(
              status['server'].toString(), status['port'] as int?) &&
          (grant['active'] == true && grant['scope_id'] == scope ||
              grant['pending'] == true && grant['pending_scope_id'] == scope)) {
        await _saveBinding(id, scope, epoch);
      }
      final reports = id != null &&
              _linkedDevice == id &&
              _linkedScope != null &&
              grant['scope_id'] == _linkedScope &&
              grant['active'] == true &&
              (!connected || _linked)
          ? await _readHistory(
              api, id, grant['scope_id'] == serverGrant['scope_id'])
          : (rows: const <UploadInfo>[], more: false);
      _check(epoch);
      history = reports.rows;
      _olderReceipts = reports.more;
      target = destination;
      serverGrant = grant;
      await _readLiveServer(epoch);
      if (!matchesAccount) jobs = const [];
      serviceError = null;
    } catch (e) {
      _check(epoch);
      _forgetSession();
      final code = failure(e);
      serviceError = code == 'login_required' && silent ? null : code;
    }
  }

  void _forgetSession() {
    _clearCatalog();
    target = null;
    serverGrant = const {};
    cloudLive = const {};
    liveError = null;
    history = const [];
    jobs = const [];
    _offset = 0;
    serviceError = null;
  }

  Future<void> _syncName(int epoch) async {
    if (!canSyncName ||
        active ||
        live['recording'] == true ||
        !_foreground ||
        !ClipSimulatorBridge.allowConfiguration) {
      return;
    }
    final clip = getControl();
    if (clip == null) return;
    final id = device!;
    final scope = _linkedScope!;
    final endpoint = target!;
    final name = endpoint.serviceName!;
    final nonce = await clip.routeNonce();
    _check(epoch);
    final proof = await management!.routeProof(id, scope, name, nonce);
    _check(epoch);
    if (!_foreground) return;
    await clip.applyRoute(name, proof);
    _check(epoch);
    await _readClip(epoch, full: false);
    if (device != id ||
        status['scope_id'] != scope ||
        !endpoint.installedOn(status)) {
      throw const ManagementError('scope_changed');
    }
  }

  Future<void> refresh({bool silent = false}) async {
    await _run((epoch) async {
      _refreshAgain = false;
      final wasActive = active;
      try {
        await _readClip(epoch, full: !silent);
      } finally {
        _check(epoch);
        if (!silent || wasActive && !active || loggedIn && !active) {
          await _readServer(epoch, silent: true);
        } else if (loggedIn && supportsLive) {
          await _readLiveServer(epoch);
        }
      }
      await _syncName(epoch);
      if (jobs.isEmpty && matchesAccount) {
        await _readJobs(epoch);
      }
    }, silent: silent);
  }

  Future<ClipUploadMetrics?> readMetrics() async {
    ClipUploadMetrics? result;
    if (!canManage || active || !matchesAccount) return null;
    final ok = await _run((epoch) async {
      final link = getControl();
      if (link == null) throw const ManagementError('link_changed');
      await _readClip(epoch, full: false);
      if (!matchesAccount || active) throw const ManagementError('busy');
      // The metrics reply has no operation ID. A physical button press,
      // autonomous retry or grant change can race the control request.
      final before = status;
      final counters = await link.metrics();
      _check(epoch);
      await _readClip(epoch, full: false);
      const fields = [
        'device',
        'scope_id',
        'active',
        'phase',
        'reason',
        'joined',
        'verified',
        'authorized',
        'session',
        'total',
        'done',
        'persisted',
        'count',
        'queued',
        'profile',
      ];
      if (!matchesAccount ||
          active ||
          fields.any((key) => before[key] != status[key])) {
        throw const ManagementError('busy');
      }
      result = counters;
    });
    return ok ? result : null;
  }

  Future<void> moreJobs({bool previous = false}) async {
    if (busy || (previous ? !hasPreviousJobs : !hasMoreJobs)) return;
    _offset += previous ? -_pageSize : _pageSize;
    await refresh();
  }

  Future<void> moreHistory() async {
    final id = device;
    final api = management;
    if (id == null || !canSeeCloud || !hasMoreHistory || api == null) return;
    await _run((epoch) async {
      final cursor = history.last['session'] as String;
      try {
        final list = await api.history(id, before: cursor);
        _check(epoch);
        var previous = cursor;
        for (final entry in list) {
          final sid = entry['session'];
          if (sid is! String ||
              !RegExp(r'^[0-9]{14}$').hasMatch(sid) ||
              sid.compareTo(previous) >= 0) {
            throw const ManagementError('invalid_session');
          }
          previous = sid;
        }
        // An older preview can have been saved since the last poll.
        final saved = list.map((r) => r['session']).toSet();
        history = [
          ...history.where((r) => !saved.contains(r['session'])),
          ...list,
        ];
        _olderReceipts = list.length == _historyPageSize;
      } on ManagementError catch (e) {
        _check(epoch);
        if (const {
          'login_required',
          'controller_required',
          'controller_denied',
          'access_denied'
        }.contains(e.code)) {
          _forgetSession();
        }
        rethrow;
      }
    });
  }

  Future<void> logout() async {
    await _run((_) async {
      _forgetSession();
    });
  }

  Future<void> _confirm(
      ClipUploadControl control, int epoch, ConfirmClip prompt,
      {bool fresh = false}) async {
    if (!fresh && owned) return;
    while (true) {
      await control.beginOwnership();
      _check(epoch);
      final code = await prompt();
      _check(epoch);
      if (code == null) throw const ManagementError('cancelled');
      if (code == requestAnotherClipCode) continue;
      await control.confirmOwnership(code);
      _check(epoch);
      return;
    }
  }

  Future<bool> profileCommand(
          Future<void> Function(ClipUploadControl) operation) =>
      _command(null, operation, requiresGrant: false);

  Future<bool> saveNetwork(String name, String password, {bool test = false}) =>
      profileCommand((control) async {
        if (password.isEmpty && !supportsOpen) {
          throw const ManagementError('open_unsupported');
        }
        final epoch = _epoch;
        await control.putProfile(name, password);
        _check(epoch);
        _networkEdited = true;
        if (!test) return;
        // The save already succeeded. Keep that result even if a recording
        // or background upload starts before the separate join command.
        final saved = await control.networkProfiles();
        _check(epoch);
        profiles = saved.names;
        _openMask = saved.openMask;
        final index = profiles.indexOf(name);
        if (index < 0 || getControl() == null) {
          throw const ManagementError('link_changed');
        }
        await control.connect(index);
        _check(epoch);
        _networkEdited = false;
      });

  Future<bool> testNetwork(int index) => profileCommand((control) async {
        await control.connect(index);
        _networkEdited = false;
      });

  Future<bool> changeNetworkOrder(int from, int? to) =>
      profileCommand((control) async {
        if (to == null) {
          await control.remove(from);
        } else {
          await control.move(from, to);
        }
        _networkEdited = true;
      });

  Future<bool> verifyConnection() => _command(null, (control) async {
        await control.test();
        _networkEdited = false;
      }, requiresGrant: true);

  Future<bool> command(ConfirmClip prompt,
          Future<void> Function(ClipUploadControl) operation) =>
      _command(prompt, operation, requiresGrant: true);

  Future<bool> _command(
      ConfirmClip? prompt, Future<void> Function(ClipUploadControl) operation,
      {required bool requiresGrant}) {
    return _run((epoch) async {
      final control = getControl();
      if (control == null) throw const ManagementError('link_changed');
      if (requiresGrant && !canUpload) {
        throw const ManagementError('scope_changed');
      }
      final scope = _linkedScope;
      final id = device;
      if (prompt != null) await _confirm(control, epoch, prompt);
      // A dialog or a backgrounded App may outlive the current credential.
      // A queued index on a different Clip or for a new account is unrelated.
      if (requiresGrant) {
        await _readClip(epoch, full: false);
        await _readServer(epoch);
        _check(epoch);
        if (!canUpload || id != device || scope != _linkedScope) {
          throw ManagementError(serviceError ?? 'scope_changed');
        }
      }
      await operation(control);
      _check(epoch);
      await _readClip(epoch);
      await _readJobs(epoch);
    });
  }

  Future<bool> scan({bool previous = false}) => _run((epoch) async {
        final control = getControl();
        if (control == null) throw const ManagementError('link_changed');
        final result = await control.scan(rescan: !previous);
        _check(epoch);
        scans = result;
        scanned = true;
        previousScan = previous;
      });

  Future<void> _saveBinding(String id, String scope, int epoch) async {
    _check(epoch);
    await CredentialStore.write(
        _binding, jsonEncode({'device': id, 'scope': scope}));
    _check(epoch);
    _linkedDevice = id;
    _linkedScope = scope;
    history = const [];
    await registry?.call()?.joined(id);
    _check(epoch);
  }

  Future<bool> linkPhone(ConfirmClip prompt,
          {Future<void> Function(ClipTarget, String, Future<void> Function())?
              viaPhone}) =>
      _run((epoch) async {
        final api = management;
        final link = getControl();
        final id = device;
        final endpoint = target;
        final scope = status['scope_id'];
        if (!canLink ||
            api == null ||
            link == null ||
            id == null ||
            endpoint == null ||
            scope is! String) {
          throw const ManagementError('link_changed');
        }
        if (phoneOnly && viaPhone == null) {
          throw const ManagementError('relay_unavailable');
        }
        await _confirm(link, epoch, prompt, fresh: true);
        Future<void> checkRecorder() async {
          final current = await link.status();
          _check(epoch);
          if (current['device'] != id ||
              current['scope_id'] != scope ||
              current['provisioned'] != true ||
              !endpoint.matches(
                  current['server'].toString(), current['port'] as int?)) {
            throw const ManagementError('scope_changed');
          }
        }

        await checkRecorder();
        final ticket = await api.beginLink(id, scope);
        _check(epoch);
        if (ticket != null) {
          Future<void> challenge() async {
            _check(epoch);
            await link.test();
            _check(epoch);
            final elapsed = Stopwatch()..start();
            while (true) {
              final linked = await api.finishLink(id, ticket);
              _check(epoch);
              if (linked) return;
              if (elapsed.elapsed >= const Duration(seconds: 60)) {
                throw const ManagementError('link_timeout');
              }
              await Future<void>.delayed(const Duration(seconds: 1));
              _check(epoch);
              if (getControl() == null) {
                throw const ManagementError('link_changed');
              }
            }
          }

          if (supportsPhoneRelay && !wifiReady && viaPhone != null) {
            await viaPhone(endpoint, id, challenge);
          } else {
            await challenge();
          }
          _check(epoch);
        }
        final verified = await api.status(id);
        _check(epoch);
        if (verified['device'] != id ||
            verified['scope_id'] != scope ||
            verified['active'] != true) {
          throw const ManagementError('scope_changed');
        }
        await checkRecorder();
        await _saveBinding(id, scope, epoch);
        await _readClip(epoch);
        await _readServer(epoch);
        await _readJobs(epoch);
      });

  Future<bool> bind(String ip, int port, ConfirmClip prompt,
      {required bool rotate}) {
    return _run((epoch) async {
      final api = management;
      final link = getControl();
      final id = device;
      final endpoint = target;
      if (api == null ||
          link == null ||
          id == null ||
          endpoint == null ||
          linkRequired ||
          !endpoint.matches(ip, port) ||
          (rotate && !canRotate)) {
        throw const ManagementError('untrusted_target');
      }
      if (needsDnsUpdate) throw const ManagementError('dns_update_required');
      final silentRenewal = rotate && canRenew;
      if (!silentRenewal) {
        await _confirm(link, epoch, prompt, fresh: true);
      } else {
        final installed = await link.status();
        _check(epoch);
        if (installed['device'] != id ||
            installed['scope_id'] != _linkedScope ||
            !endpoint.installedOn(installed)) {
          throw const ManagementError('scope_changed');
        }
      }
      final grant =
          await api.issue(id, endpoint, rotate: rotate ? _linkedScope : null);
      try {
        _check(epoch);
        if ((rotate && grant.scope != _linkedScope) ||
            (silentRenewal && !grant.secret.isRenewal)) {
          throw const ManagementError('scope_changed');
        }
        await link.provision(grant.secret,
            serviceName: status['host'] is String ? endpoint.serviceName : null,
            customService: endpoint.serviceName == null);
        _check(epoch);
        final verified = await link.status();
        _check(epoch);
        if (verified['scope_id'] != grant.scope ||
            verified['device'] != id ||
            !endpoint.installedOn(verified)) {
          throw const ManagementError('scope_changed');
        }
        await _saveBinding(id, grant.scope, epoch);
        await _readClip(epoch);
        await _readServer(epoch);
        await _readJobs(epoch);
      } finally {
        grant.secret.clear();
      }
    });
  }

  Future<bool> revoke(ConfirmClip prompt) {
    return _run((epoch) async {
      final id = device;
      if (id == null || management == null || !loggedIn) {
        throw const ManagementError('login_required');
      }
      final remove = matchesAccount;
      final sync = registry?.call();
      await sync?.pause(id);
      _check(epoch);
      final released = await management!.revoke(id);
      _check(epoch);
      serverGrant = const {};
      cloudLive = const {};
      history = const [];
      jobs = const [];
      await CredentialStore.write(_binding, null);
      _check(epoch);
      _linkedDevice = _linkedScope = null;
      if (released && remove && getControl() != null) {
        await _removeLocal(epoch, prompt);
      } else if (!released) {
        serverGrant = const {'link_required': true};
      }
    });
  }

  Future<bool> removeLocal(ConfirmClip prompt) => _run((epoch) async {
        if (linkRequired || (serverGrant['phone_count'] as int? ?? 0) > 1) {
          throw const ManagementError('shared_credential');
        }
        await _removeLocal(epoch, prompt);
      });

  Future<void> _removeLocal(int epoch, ConfirmClip prompt) async {
    final link = getControl();
    if (link == null) throw const ManagementError('link_changed');
    await _confirm(link, epoch, prompt);
    await link.forgetGrant();
    _check(epoch);
    await CredentialStore.write(_binding, null);
    _linkedDevice = _linkedScope = null;
    cloudLive = const {};
    history = const [];
    jobs = const [];
    await _readClip(epoch);
  }

  @override
  void dispose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    ++_epoch;
    _timer?.cancel();
    super.dispose();
  }
}
