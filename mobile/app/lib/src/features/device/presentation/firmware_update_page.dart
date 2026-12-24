import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:dio/dio.dart' show CancelToken;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_radii.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/log/app_log.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import '../../../core/observability/sentry_service.dart';
import '../../../core/server/sensecraft_paas/firmware_api.dart';
import '../../../core/server/sensecraft_paas/sensecraft_paas_providers.dart';
import '../../../core/server/server_exception.dart';
import '../../../core/widgets/app_pill_button.dart';
import '../data/clip_management.dart';
import '../data/clip_service.dart';
import '../data/clip_firmware.dart';
import '../data/device_repository.dart';
import 'device_controller.dart';
import 'upload_widgets.dart' show UploadCopy, confirmClip;

// In iOS releases only the configured Clip TLS service can supply an image.
bool get _iosCloudOnly =>
    Platform.isIOS ||
    (kDebugMode && defaultTargetPlatform == TargetPlatform.iOS);

final _deviceByIdProvider =
    FutureProvider.family<Device?, String>((ref, id) async {
  // Re-fetch when device info is persisted (battery/firmware/mode/online).
  // The cloud-update check below depends on a non-empty `firmwareVersion`
  // populated by `syncConnectedDeviceInfo` after BLE link-up, so we must
  // rebuild when that revision bumps.
  ref.watch(deviceDbRevisionProvider);
  final repo = await ref.watch(deviceRepositoryProvider.future);
  return repo.getById(id);
});

/// OTA firmware update page. Protocol: SMP 8D53DC1D-1DB7-4CD3-868B-8A527460AA84,
/// characteristic DA2E7828-FBCE-4E01-AE9E-261174997C48, aligned with noaflutterdemo and SenseCraft Voice Clip AT protocol doc.
class FirmwareUpdatePage extends ConsumerWidget {
  final String deviceId;

  final ClipInitialization? initialization;

  const FirmwareUpdatePage({super.key, required this.deviceId})
      : initialization = null;

  FirmwareUpdatePage.initialize(ClipInitialization session, {super.key})
      : initialization = session,
        deviceId = session.device.id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final origin = ref.watch(clipServiceProvider);
    return _FirmwareScreen(
        key: ValueKey((deviceId, origin)),
        deviceId: deviceId,
        initialization: initialization,
        dedicated: initialization != null || _iosCloudOnly || origin != null);
  }
}

class _FirmwareScreen extends ConsumerStatefulWidget {
  const _FirmwareScreen(
      {super.key,
      required this.deviceId,
      required this.dedicated,
      required this.initialization});
  final ClipInitialization? initialization;
  final String deviceId;
  final bool dedicated;
  @override
  ConsumerState<_FirmwareScreen> createState() => _FirmwareUpdatePageState();
}

enum _FwUiStep { ready, uploading, success, failure }

enum _CloudCheckPhase {
  idle,
  checking,
  noUpdate,
  hasUpdate,
  downloading,
  downloaded,
  error
}

bool _powerReady(Device device, RecStatus? status) =>
    status?.isCharging == true ||
    (status?.batteryPercent ?? device.batteryPercent ?? 0) >= 50;

class _FirmwareUpdatePageState extends ConsumerState<_FirmwareScreen>
    with WidgetsBindingObserver {
  bool get _cloudFirmwareCatalog => widget.dedicated || _stockFirmwareCatalog;
  bool get _stockFirmwareCatalog =>
      !widget.dedicated && !ClipSimulatorBridge.installed;
  bool get _packageApproved =>
      _target != null &&
      (!_iosCloudOnly ||
          (_selectedFromCloud &&
              _cloudPhase == _CloudCheckPhase.downloaded &&
              _dedicated?.version == _target)) &&
      ClipSimulatorBridge.approved(_selectedFilePath);
  _FwUiStep _step = _FwUiStep.ready;
  String _selectedFilePath = '';
  String _selectedFileName = '';
  String? _target;
  List<String> _digests = const [];
  int _selectedFileSize = 0;

  /// True when [_selectedFilePath] was populated by the cloud download flow.
  /// Used to label the UI ("From cloud" vs. "Local file") and to clean up the
  /// temp file after a successful OTA.
  bool _selectedFromCloud = false;

  /// Raw OTA byte progress; UI smooths display in [_ProgressView].
  final ValueNotifier<double> _otaProgressTarget = ValueNotifier<double>(0);
  StreamSubscription<OtaProgress>? _otaProgressSub;
  OtaSession? _otaSession;
  String _statusText = '';
  String? _errorMessage;
  RecStatus? _recStatus;
  bool _statusStarted = false;
  int _statusGeneration = 0;
  Timer? _statusRetry;

  // -- Cloud firmware check / download state ----------------------------
  _CloudCheckPhase _cloudPhase = _CloudCheckPhase.idle;
  FirmwareUpdateInfo? _cloudInfo;
  ClipFirmware? _dedicated;
  String? _cloudError;
  double _downloadProgress = 0;
  int _downloadBytesTotal = 0;
  CancelToken? _downloadCancel;
  bool _cloudCheckTriggered = false;

  void _cancelOtaStreams() {
    _otaProgressSub?.cancel();
    _otaProgressSub = null;
    unawaited(_otaSession?.cancel());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.initialization?.addListener(_onInitializationLinkChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_step == _FwUiStep.ready) setState(_resetDeviceCheck);
  }

  @override
  void dispose() {
    widget.initialization?.removeListener(_onInitializationLinkChanged);
    WidgetsBinding.instance.removeObserver(this);
    _resetDeviceCheck();
    _cancelOtaStreams();
    unawaited(_otaSession?.dispose());
    _downloadCancel?.cancel('FirmwareUpdatePage disposed');
    unawaited(_cleanupCloudFirmwareFile());
    _otaProgressTarget.dispose();
    super.dispose();
  }

  void _onInitializationLinkChanged() {
    if (mounted) setState(_resetDeviceCheck);
  }

  FirmwareController get _controller =>
      widget.initialization ?? ref.read(deviceControllerProvider.notifier);

  SenseCraftVoiceConnection? get _link => widget.initialization == null
      ? ref.read(deviceControllerProvider).connection
      : widget.initialization!.value;

  bool get _isConnected => _link?.device.remoteId.toString() == widget.deviceId;

  void _resetDeviceCheck() {
    _statusRetry?.cancel();
    _statusGeneration++;
    _statusStarted = false;
    _recStatus = null;
  }

  void _ensureRecStatusLoaded(Device device) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (_statusStarted ||
        !_isConnected ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    _statusStarted = true;
    final generation = _statusGeneration;
    final link = _link;
    bool current() =>
        mounted &&
        generation == _statusGeneration &&
        _step == _FwUiStep.ready &&
        identical(link, _link);

    Future<void> readStatus() async {
      if (!current()) return;
      final status = await _controller.getRecordingStatus();
      if (!current()) return;
      setState(() => _recStatus = status);
      // A failed Wi-Fi join can return to idle without a BLE state event.
      // Only recheck a blocked, verified package. Never start OTA on a timer.
      if (_packageApproved &&
          (status?.state != 'idle' || !_powerReady(device, status))) {
        _statusRetry = Timer(const Duration(seconds: 3), readStatus);
      }
    }

    WidgetsBinding.instance
        .addPostFrameCallback((_) => unawaited(readStatus()));
  }

  void _clearSelection() {
    _resetDeviceCheck();
    _selectedFilePath = '';
    _selectedFileName = '';
    _selectedFileSize = 0;
    _target = null;
    _digests = const [];
    _selectedFromCloud = false;
  }

  Future<void> _selectFirmwareFile() async {
    if (_iosCloudOnly) return;
    try {
      final packages = ClipSimulatorBridge.packages;
      final String? path;
      if (packages.isNotEmpty) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        path = await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(zh ? 'Mac 提供的签名包' : 'Signed packages from Mac'),
            children: [
              for (final entry in packages.entries)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, entry.key),
                  child: ListTile(
                    leading: Icon(entry.value
                        ? Icons.verified_outlined
                        : Icons.visibility_outlined),
                    title: Text(p.basename(entry.key)),
                    subtitle: Text(entry.value
                        ? (zh ? '可安装，需再次确认' : 'Confirmation required')
                        : (zh ? '仅校验，禁止写入' : 'Verify only')),
                  ),
                ),
            ],
          ),
        );
      } else {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['zip', 'bin'],
        );
        path = result?.files.single.path;
      }
      if (path == null) return;
      final file = File(path);
      final size = await file.length();
      final images = await OtaFirmwareProcessor.processFile(file);
      final target = OtaFirmwareProcessor.verifyImages(images);
      final digests =
          images.map((i) => sha256.convert(i.data).toString()).toList();
      if (!mounted) return;
      setState(() {
        _resetDeviceCheck();
        _selectedFilePath = file.path;
        _target = target;
        _digests = digests;
        _selectedFileName = 'v$target · ${p.basename(file.path)}';
        _selectedFileSize = size;
        _selectedFromCloud = false;
        _errorMessage = ClipSimulatorBridge.approved(file.path)
            ? null
            : Localizations.localeOf(context).languageCode == 'zh'
                ? '签名已验证。Mac 仅允许预览，不能写入。'
                : 'Signature verified. Mac allows inspection only.';
      });
    } catch (e) {
      AppLog.w('FirmwareUpdatePage: select file failed', e.runtimeType);
      if (mounted) {
        setState(() {
          _clearSelection();
          _errorMessage = e is OtaFirmwareException
              ? e.message
              : 'Could not read signed firmware';
        });
      }
    }
  }

  /// Triggers a cloud firmware check the first time the [_ReadyView] is built
  /// after the on-device firmware version is known. Subsequent rebuilds become
  /// no-ops; the user can manually retry via the "Check again" affordance.
  void _ensureCloudCheckTriggered(Device device) {
    if (_cloudCheckTriggered || !_cloudFirmwareCatalog) return;
    final version = (device.firmwareVersion ?? '').trim();
    if (version.isEmpty) return;
    _cloudCheckTriggered = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_runCloudCheck(version));
    });
  }

  Future<void> _runCloudCheck(String currentVersion) async {
    if (!mounted || !_cloudFirmwareCatalog) return;
    setState(() {
      _cloudPhase = _CloudCheckPhase.checking;
      _cloudError = null;
      _cloudInfo = null;
    });
    try {
      FirmwareUpdateInfo? info;
      if (widget.dedicated) {
        if (ref.read(clipServiceProvider) == null) {
          throw const ManagementError('missing_server');
        }
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        final release =
            await ref.read(clipFirmwareProvider).check(currentVersion);
        if (!mounted) return;
        _dedicated = release;
        final initialization = widget.initialization;
        if (release == null && initialization != null) {
          if (!await initialization.verifyExistingInstallation()) {
            throw const ManagementError('initialization_unavailable');
          }
          if (mounted) setState(() => _step = _FwUiStep.success);
          return;
        }
        if (release != null) {
          final desc = [
            if (release.channel == 'test') zh ? '测试版本' : 'Test release',
            if (!release.hardwareVerified)
              zh ? '尚未在真机验证' : 'Pending hardware verification',
          ];
          info = FirmwareUpdateInfo(
              currentVer: currentVersion,
              resourceVer: release.version,
              resourceName: 'Memora Clip',
              resourceUrl: '',
              resourceDesc: desc.join(' · '),
              mustUpdate: false);
        }
      } else {
        info = await ref
            .read(firmwareApiProvider)
            .checkUpdate(currentVersion: currentVersion);
      }
      if (!mounted) return;
      setState(() {
        _cloudInfo = info;
        _cloudPhase = info == null
            ? _CloudCheckPhase.noUpdate
            : _CloudCheckPhase.hasUpdate;
      });
    } catch (e, st) {
      AppLog.w('FirmwareUpdatePage: cloud check failed', e.runtimeType, st);
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _cloudPhase = _CloudCheckPhase.error;
        _cloudError =
            e is OtaFirmwareException ? e.message : _cloudErrorText(e, l10n);
      });
    }
  }

  Future<void> _recheckCloud() async {
    final device = widget.initialization?.device ??
        await ref.read(_deviceByIdProvider(widget.deviceId).future);
    final version = (device?.firmwareVersion ?? '').trim();
    if (version.isEmpty) return;
    await _runCloudCheck(version);
  }

  Future<void> _downloadCloudFirmware() async {
    if (!_cloudFirmwareCatalog) return;
    final info = _cloudInfo;
    if (info == null) return;
    setState(() {
      _cloudPhase = _CloudCheckPhase.downloading;
      _cloudError = null;
      _downloadProgress = 0;
      _downloadBytesTotal = 0;
    });
    final cancel = CancelToken();
    _downloadCancel = cancel;
    File? pending;
    void progress(int recv, int total) {
      if (!mounted || cancel.isCancelled) return;
      setState(() {
        _downloadBytesTotal = total;
        _downloadProgress = total > 0 ? (recv / total).clamp(0.0, 1.0) : 0.0;
      });
    }

    try {
      final tmp = await getTemporaryDirectory();
      if (!mounted || cancel.isCancelled) return;
      final ts = DateTime.now().microsecondsSinceEpoch;
      final String name;
      final File file;
      final release = _dedicated;
      if (widget.dedicated) {
        if (release == null || release.version != info.resourceVer) {
          throw const ManagementError('firmware_changed');
        }
        name = 'clip-${release.version}-signed.bin';
        file = File(p.join(tmp.path, 'firmware_${ts}_$name'));
        final bytes = await ref.read(clipFirmwareProvider).fetch(release,
            cancelled: () => cancel.isCancelled, progress: progress);
        if (!mounted || cancel.isCancelled) return;
        pending = file;
        await file.writeAsBytes(bytes, flush: true);
      } else {
        final api = ref.read(firmwareApiProvider);
        final target = await api.resolveDownloadTarget(info);
        name = p.basename(target.description.filename);
        file = File(p.join(tmp.path, 'firmware_${ts}_$name'));
        pending = file;
        await api.downloadFirmware(
            target: target,
            destination: file,
            cancelToken: cancel,
            onProgress: progress);
      }
      if (!mounted || cancel.isCancelled) return;
      final size = await file.length();
      final images = await OtaFirmwareProcessor.processFile(file);
      final version = OtaFirmwareProcessor.verifyImages(images);
      if (release != null &&
          (images.length != 1 ||
              version != release.version ||
              sha256.convert(images.single.data).toString() !=
                  release.digest)) {
        throw const ManagementError('firmware_changed');
      }
      final digests =
          images.map((i) => sha256.convert(i.data).toString()).toList();
      if (!mounted || cancel.isCancelled) return;
      unawaited(_cleanupCloudFirmwareFile());
      pending = null;
      setState(() {
        _resetDeviceCheck();
        _selectedFilePath = file.path;
        _target = version;
        _digests = digests;
        _selectedFileName = 'v$version · $name';
        _selectedFileSize = size;
        _selectedFromCloud = true;
        _cloudPhase = _CloudCheckPhase.downloaded;
        _downloadProgress = 1.0;
        _errorMessage = null;
      });
    } catch (e, st) {
      if (!mounted || cancel.isCancelled) return;
      AppLog.w('FirmwareUpdatePage: cloud download failed', e.runtimeType, st);
      final l10n = AppLocalizations.of(context)!;
      setState(() {
        _cloudPhase =
            _iosCloudOnly ? _CloudCheckPhase.error : _CloudCheckPhase.hasUpdate;
        _cloudError =
            e is OtaFirmwareException ? e.message : _cloudErrorText(e, l10n);
      });
    } finally {
      if (identical(_downloadCancel, cancel)) _downloadCancel = null;
      if (pending != null) {
        try {
          await pending.delete();
        } on FileSystemException {/* already removed */}
      }
    }
  }

  void _cancelDownload() {
    final c = _downloadCancel;
    if (c != null && !c.isCancelled) {
      c.cancel('User cancelled');
    }
    if (mounted) {
      setState(() {
        _cloudPhase = _CloudCheckPhase.hasUpdate;
      });
    }
  }

  Future<void> _cleanupCloudFirmwareFile() async {
    if (!_selectedFromCloud) return;
    final path = _selectedFilePath;
    if (path.isEmpty) return;
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (e, st) {
      AppLog.w(
          'FirmwareUpdatePage: cleanup cloud file failed', e.runtimeType, st);
    }
  }

  static const _minProgressDisplayDuration = Duration(milliseconds: 2500);

  /// Maps PaaS / network failures to user-facing copy (avoid raw
  /// [ServerException.toString] in the UI).
  String _cloudErrorText(Object e, AppLocalizations l10n) {
    if (e is ManagementError) {
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      return switch (e.code) {
        'missing_server' => zh
            ? '请先在「设置 → 服务属性」中配置固件服务器。'
            : 'Configure the firmware server in Settings → Service properties.',
        'controller_required' || 'controller_denied' => zh
            ? '服务器拒绝了固件请求。请检查服务地址和服务器版本。'
            : 'The server denied the firmware request. Check the server address and version.',
        'initialization_unavailable' => zh
            ? '设备尚未支持添加。请检查蓝牙连接，并确认服务器已发布更新的固件。'
            : 'Could not verify setup support. Check Bluetooth and make sure newer firmware is published.',
        'firmware_changed' => zh
            ? '固件版本或校验值发生变化，请重新检查。'
            : 'Firmware changed. Check again before downloading.',
        'firmware_unavailable' =>
          zh ? '服务器上暂无可用固件。' : 'No firmware is available on this server.',
        _ => l10n.cloudFirmwareCheckFailed,
      };
    }
    if (e is ServerException) {
      if (e.bizCode == 11201) return l10n.cloudFirmwareNoPermission;
      if (e.bizCode == 11102) return l10n.cloudFirmwareInvalidToken;
    }
    return l10n.cloudFirmwareCheckFailed;
  }

  Future<void> _startOtaUpdate() async {
    final target = _target;
    final approvedDigests = _digests;
    final package = _selectedFilePath;
    final link = _link;
    if (_selectedFilePath.isEmpty ||
        !_isConnected ||
        target == null ||
        _step != _FwUiStep.ready) {
      return;
    }
    if (!_packageApproved) return;
    final controller = _controller;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
              title: Text(
                  zh ? '安装已签名固件 $target' : 'Install signed firmware $target'),
              scrollable: true,
              content: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(zh
                        ? '升级会覆盖当前固件，不能自动回滚。请确认供电稳定且备有 USB 恢复包。保留蓝牙配对、设置和本地录音。'
                        : 'This replaces the current firmware. There is no automatic rollback. Keep power connected and a USB recovery package available. Pairing, settings and local recordings will be retained.'),
                    const SizedBox(height: 12),
                    Text(zh
                        ? '此设备使用公开开发签名密钥。请与可信来源核对镜像 SHA-256。'
                        : 'This Clip uses a public development signing key. Check image SHA-256 against a trusted source.'),
                    for (final digest in approvedDigests)
                      Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: SelectableText(digest,
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 12))),
                  ]),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(zh ? '取消' : 'Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(zh ? '安装' : 'Install')),
              ],
            ));
    if (!mounted || approved != true || controller.upgrading) {
      return;
    }
    bool started = false;

    final uploadStartTime = DateTime.now();
    _cancelOtaStreams();
    await _otaSession?.dispose();
    _otaSession = null;
    if (!mounted) return;
    _otaProgressTarget.value = 0;
    setState(() {
      _resetDeviceCheck();
      _step = _FwUiStep.uploading;
      _statusText = '';
      _errorMessage = null;
    });

    try {
      final file = File(package);
      final images = await OtaFirmwareProcessor.processFile(file);
      if (OtaFirmwareProcessor.verifyImages(images) != target ||
          !listEquals(approvedDigests,
              images.map((i) => sha256.convert(i.data).toString()).toList())) {
        throw const ClipControlException('package_changed');
      }
      if (!mounted) return;
      if (package != _selectedFilePath || !_packageApproved) {
        throw const ClipControlException('package_changed');
      }
      if (!_isConnected || !identical(link, _link)) {
        throw const ClipControlException('link_changed');
      }
      await controller.beginFirmwareUpgrade(widget.deviceId, target,
          prompt: () async => mounted && _isConnected
              ? confirmClip(context, upgrade: true)
              : null);
      started = true;
      if (!mounted) return;
      final session = OtaSession(
          deviceId: widget.deviceId,
          simulatorOta: ClipSimulatorBridge.installed
              ? ClipSimulatorBridge.upgrade
              : null);

      _otaSession = session;

      _otaProgressSub = session.events.listen(
        (p) {
          if (!mounted) return;
          if (p.progress >= 0) {
            _otaProgressTarget.value = p.progress.clamp(0.0, 1.0);
          } else if (p.phase == OtaPhase.success ||
              p.phase == OtaPhase.validating ||
              p.phase == OtaPhase.resetting) {
            _otaProgressTarget.value = 1.0;
          }
          setState(() => _statusText = p.message);
        },
        cancelOnError: false,
      );

      final ok = await session.upgradeImages(images);
      if (!ok) {
        throw session.lastError ?? StateError('OTA upgrade failed');
      }

      if (mounted) {
        _otaProgressTarget.value = 1.0;
        setState(() => _statusText =
            zh ? '重启后正在复核版本…' : 'Reconnecting to verify firmware…');
      }
      await controller.confirmFirmwareUpgrade(widget.deviceId, target);
      if (!mounted) return;
      if (widget.initialization == null) {
        ref.invalidate(_deviceByIdProvider(widget.deviceId));
      }
      final elapsed = DateTime.now().difference(uploadStartTime);
      final remaining = _minProgressDisplayDuration - elapsed;
      if (remaining > Duration.zero) {
        await Future<void>.delayed(remaining);
      }

      if (!mounted) return;
      setState(() => _step = _FwUiStep.success);
      unawaited(_cleanupCloudFirmwareFile());
    } on ClipControlException catch (error) {
      if (!mounted) return;
      setState(() {
        _step = started ? _FwUiStep.failure : _FwUiStep.ready;
        if (error.code == 'package_changed') {
          unawaited(_cleanupCloudFirmwareFile());
          if (_selectedFromCloud) _cloudPhase = _CloudCheckPhase.error;
          _clearSelection();
        }
        _errorMessage = switch (error.code) {
          'upgrade_cancelled' => null,
          'link_changed' || 'disconnected' => zh
              ? '蓝牙连接已改变。请重连并重新确认升级。'
              : 'Bluetooth connection changed. Reconnect and confirm again.',
          'version_unverified' || 'version_missing' => zh
              ? '未能核实设备版本。请重连并检查版本后再操作。'
              : 'Version unverified. Reconnect and check the version before retrying.',
          'package_changed' => zh
              ? '固件已更改，请重新检查更新。'
              : 'Firmware changed. Check for updates again.',
          'already_installed' =>
            zh ? '此版本已安装。' : 'This version is already installed.',
          'not_idle' =>
            zh ? '请先结束录音或暂停中的会话。' : 'End any active or paused recording first.',
          'wifi_busy' =>
            zh ? '请等待 Wi-Fi 操作结束。' : 'Wait for Wi-Fi activity to finish.',
          'low_battery' => zh
              ? '请先充电至 50% 或连接 USB 电源。'
              : 'Charge to 50% or connect USB power.',
          'control_denied' || 'control_timeout' => zh
              ? '升级码无效或已过期。请重新申请 Clip 上的 BLE Update 验证码。'
              : 'Invalid or expired update code. Request a new BLE Update code.',
          'try_later' => zh
              ? '请检查电量。如已连续输错三次，请等待五分钟。'
              : 'Check battery level. After three failed attempts, wait five minutes.',
          'downgrade' =>
            zh ? '只能升级到更新的固件版本。' : 'A newer firmware version is required.',
          _ => zh
              ? '设备未确认本次升级。请重连后重试。'
              : 'Update not approved by Clip. Reconnect and try again.',
        };
      });
    } catch (e) {
      AppLog.w('FirmwareUpdatePage: OTA failed', e.runtimeType);
      if (!mounted) return;
      if (_stockFirmwareCatalog) {
        unawaited(
          SentryService.captureOtaFailure(
            deviceId: widget.deviceId,
            error: e.runtimeType,
          ),
        );
      }
      setState(() {
        _step = _FwUiStep.failure;
        _errorMessage = switch (e) {
          OtaFirmwareException() || FileSystemException() => zh
              ? '固件无法读取或校验失败，请重新获取固件。'
              : 'Could not read or verify the firmware. Get a fresh copy.',
          TimeoutException() => zh
              ? '升级超时。请重连并核对版本。'
              : 'Update timed out. Reconnect and check the version.',
          _ => zh
              ? '升级未确认。请保持供电，重连并核对设备版本。'
              : 'Update unverified. Keep power connected and recheck the version.',
        };
      });
    } finally {
      if (started) await controller.endFirmwareUpgrade(widget.deviceId);
      _cancelOtaStreams();
      await _otaSession?.dispose();
      _otaSession = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final initialization = widget.initialization;
    final asyncDevice = initialization == null
        ? ref.watch(_deviceByIdProvider(widget.deviceId))
        : AsyncData<Device?>(initialization.device);
    if (initialization == null) {
      ref.listen(deviceControllerProvider.select((state) => state.connection),
          (previous, next) {
        if (!mounted || identical(previous, next)) return;
        setState(_resetDeviceCheck);
      });
    }

    return PopScope(
        canPop: _step != _FwUiStep.uploading,
        child: asyncDevice.when(
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (e, _) => Scaffold(
            appBar: AppBar(
                title: Text(AppLocalizations.of(context)!.firmwareUpdate)),
            body: Center(child: Text(e.toString())),
          ),
          data: (device) {
            final l10n = AppLocalizations.of(context)!;
            if (device == null) {
              return Scaffold(
                appBar: AppBar(title: Text(l10n.firmwareUpdate)),
                body: Center(child: Text(l10n.deviceNotFound)),
              );
            }

            final version = device.firmwareVersion ?? '--';
            final connected = _isConnected;

            return Scaffold(
              backgroundColor: AppColors.surface,
              appBar: AppBar(
                backgroundColor: AppColors.surface,
                surfaceTintColor: Colors.transparent,
                elevation: 0,
                centerTitle: true,
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: _step == _FwUiStep.uploading
                      ? null
                      : () => Navigator.of(context).pop(),
                ),
                title: Text(initialization == null
                    ? l10n.firmwareUpdate
                    : context.clipText('设备初始化', 'Initialize Clip')),
              ),
              body: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return SizedBox(
                        height: constraints.maxHeight,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: switch (_step) {
                            _FwUiStep.ready => () {
                                _ensureRecStatusLoaded(device);
                                _ensureCloudCheckTriggered(device);
                                return _ReadyView(
                                  initializing: initialization != null,
                                  cloudAvailable: _cloudFirmwareCatalog,
                                  key: const ValueKey('ready'),
                                  primary: primary,
                                  device: device,
                                  connected: connected,
                                  recStatus: _recStatus,
                                  selectedFileName: _selectedFileName,
                                  selectedFileSize: _selectedFileSize,
                                  selectedFromCloud: _selectedFromCloud,
                                  packageApproved: _packageApproved,
                                  errorMessage: _errorMessage,
                                  cloudPhase: _cloudPhase,
                                  cloudInfo: _cloudInfo,
                                  cloudError: _cloudError,
                                  downloadProgress: _downloadProgress,
                                  downloadBytesTotal: _downloadBytesTotal,
                                  onSelectFile:
                                      _iosCloudOnly || initialization != null
                                          ? null
                                          : _selectFirmwareFile,
                                  onCheckCloud: _recheckCloud,
                                  onDownloadCloud: _downloadCloudFirmware,
                                  onCancelDownload: _cancelDownload,
                                  onStartUpdate: _startOtaUpdate,
                                  l10n: l10n,
                                );
                              }(),
                            _FwUiStep.uploading => _ProgressView(
                                key: const ValueKey('uploading'),
                                primary: primary,
                                title: _statusText.isNotEmpty
                                    ? _statusText
                                    : l10n.uploadingFirmware,
                                firmwareLabel: _target ?? version,
                                progressTarget: _otaProgressTarget,
                                hintTitle: l10n.keepDeviceClose,
                                hintText: l10n.doNotTurnOffDuringInstall,
                                l10n: l10n,
                              ),
                            _FwUiStep.success => _SuccessView(
                                key: const ValueKey('success'),
                                primary: primary,
                                version: _target ?? version,
                                initializing: initialization != null,
                                alreadyInstalled:
                                    initialization != null && _target == null,
                                onBack: () => Navigator.of(context).pop(
                                    initialization?.device.copyWith(
                                        firmwareVersion: _target ?? version,
                                        isOnline: false)),
                                l10n: l10n,
                              ),
                            _FwUiStep.failure => _FailureView(
                                key: const ValueKey('failure'),
                                primary: primary,
                                errorMessage: _errorMessage,
                                onBack: () => Navigator.of(context).pop(),
                                l10n: l10n,
                              ),
                          },
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ));
  }
}

class _ReadyView extends StatelessWidget {
  final bool cloudAvailable;
  final bool initializing;
  const _ReadyView({
    required this.cloudAvailable,
    required this.initializing,
    super.key,
    required this.primary,
    required this.device,
    required this.connected,
    required this.recStatus,
    required this.selectedFileName,
    required this.selectedFileSize,
    required this.selectedFromCloud,
    required this.packageApproved,
    required this.errorMessage,
    required this.cloudPhase,
    required this.cloudInfo,
    required this.cloudError,
    required this.downloadProgress,
    required this.downloadBytesTotal,
    required this.onSelectFile,
    required this.onCheckCloud,
    required this.onDownloadCloud,
    required this.onCancelDownload,
    required this.onStartUpdate,
    required this.l10n,
  });

  final Color primary;
  final Device device;
  final bool connected;
  final RecStatus? recStatus;
  final String selectedFileName;
  final int selectedFileSize;
  final bool selectedFromCloud;
  final bool packageApproved;
  final String? errorMessage;
  final _CloudCheckPhase cloudPhase;
  final FirmwareUpdateInfo? cloudInfo;
  final String? cloudError;
  final double downloadProgress;
  final int downloadBytesTotal;
  final VoidCallback? onSelectFile;
  final VoidCallback onCheckCloud;
  final VoidCallback onDownloadCloud;
  final VoidCallback onCancelDownload;
  final VoidCallback onStartUpdate;
  final AppLocalizations l10n;

  bool get _batteryOk => _powerReady(device, recStatus);

  bool get _idle => recStatus?.state == 'idle';

  bool get _allChecksPass => connected && _batteryOk && _idle;

  String get _downloadMessage {
    if (_allChecksPass) return l10n.firmwareDownloadedReady;
    final zh = l10n.locale.languageCode == 'zh';
    if (!connected) {
      return zh
          ? '固件已下载，请重新连接录音机。'
          : 'Firmware downloaded. Reconnect your Clip.';
    }
    if (recStatus == null) {
      return zh
          ? '固件已下载，正在读取设备状态。'
          : 'Firmware downloaded. Checking device status.';
    }
    if (!_batteryOk) {
      return zh ? '固件已下载，请给录音机充电。' : 'Firmware downloaded. Charge your Clip.';
    }
    if (recStatus?.state == 'transmitting') {
      return zh
          ? '固件已下载，Wi-Fi 连接或上传结束后会自动重新检查。'
          : 'Firmware downloaded. Checking again when Wi-Fi is idle.';
    }
    return zh
        ? '固件已下载，请先结束录音，包括已暂停的录音。'
        : 'Firmware downloaded. Stop any active or paused recording first.';
  }

  bool get _downloading => cloudPhase == _CloudCheckPhase.downloading;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 4),
                if (initializing) ...[
                  Text(device.name,
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text(
                      context.clipText('当前固件 ${device.firmwareVersion}',
                          'Installed firmware ${device.firmwareVersion}'),
                      style: const TextStyle(color: AppColors.textSecondary)),
                  const SizedBox(height: 18),
                ],
                if (cloudAvailable &&
                    (device.firmwareVersion?.trim().isNotEmpty ?? false)) ...[
                  _buildCloudCard(context),
                  const SizedBox(height: 14),
                ],
                if (onSelectFile != null) _buildLocalCard(context),
                if (!connected) ...[
                  const SizedBox(height: 14),
                  _buildNotConnectedBanner(),
                ],
                const SizedBox(height: 18),
                _buildSystemCheckCard(),
                if (errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFEBEE),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE57373)),
                    ),
                    child: Text(errorMessage!,
                        style: const TextStyle(
                            fontSize: 13, color: Color(0xFFC62828))),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        AppBlackPillButton(
          label: l10n.startFirmwareUpdate,
          onPressed: (_allChecksPass &&
                  selectedFileName.isNotEmpty &&
                  packageApproved &&
                  !_downloading)
              ? onStartUpdate
              : null,
        ),
        const SizedBox(height: 10),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.laterButton,
              style: const TextStyle(
                  color: AppColors.textPlaceholder,
                  fontWeight: FontWeight.w500,
                  fontSize: AppTypography.s14)),
        ),
      ],
    );
  }

  Widget _buildCloudCard(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F7F6),
        borderRadius: BorderRadius.circular(AppRadii.r18),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: primary.withValues(alpha: 0.3), width: 1),
                ),
                child: Icon(Icons.cloud_outlined, color: primary, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.cloudFirmwareTitle,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textTertiary,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              if (cloudPhase == _CloudCheckPhase.noUpdate ||
                  cloudPhase == _CloudCheckPhase.error)
                TextButton(
                  onPressed: onCheckCloud,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 28),
                  ),
                  child: Text(
                    l10n.cloudFirmwareCheckAgain,
                    style: TextStyle(
                        color: primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _buildCloudBody(context),
        ],
      ),
    );
  }

  Widget _buildCloudBody(BuildContext context) {
    switch (cloudPhase) {
      case _CloudCheckPhase.idle:
      case _CloudCheckPhase.checking:
        return Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.cloudFirmwareChecking,
                style:
                    const TextStyle(fontSize: 14, color: AppColors.textPrimary),
              ),
            ),
          ],
        );
      case _CloudCheckPhase.noUpdate:
        return Row(
          children: [
            const Icon(Icons.check_circle, color: Color(0xFF34A853), size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.firmwareUpToDate,
                style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w500),
              ),
            ),
          ],
        );
      case _CloudCheckPhase.error:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.error_outline,
                    color: Color(0xFFE25555), size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.cloudFirmwareCheckFailed,
                    style: const TextStyle(
                        fontSize: 14,
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
            if ((cloudError ?? '').isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(cloudError!,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textTertiary)),
            ],
          ],
        );
      case _CloudCheckPhase.hasUpdate:
      case _CloudCheckPhase.downloading:
      case _CloudCheckPhase.downloaded:
        final info = cloudInfo;
        if (info == null) {
          return Text(l10n.cloudFirmwareCheckFailed,
              style: const TextStyle(fontSize: 14));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.newFirmwareVersion(info.resourceVer),
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary),
            ),
            if ((info.resourceName ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(info.resourceName!.trim(),
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textTertiary)),
            ],
            if ((info.resourceDesc ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                info.resourceDesc!.trim(),
                style: const TextStyle(
                    fontSize: 13, color: AppColors.textSecondary, height: 1.4),
              ),
            ],
            if (info.mustUpdate) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3DB),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  l10n.firmwareMustUpdate,
                  style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF8B6914),
                      fontWeight: FontWeight.w600),
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (cloudPhase == _CloudCheckPhase.downloading)
              _buildDownloadingControls()
            else if (cloudPhase == _CloudCheckPhase.downloaded)
              Row(
                children: [
                  const Icon(Icons.check_circle,
                      color: Color(0xFF34A853), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _downloadMessage,
                      style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              )
            else
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: onDownloadCloud,
                  icon: const Icon(Icons.download_outlined, size: 20),
                  label: Text(l10n.downloadFirmwareButton),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.pill)),
                  ),
                ),
              ),
            if ((cloudError ?? '').isNotEmpty &&
                cloudPhase != _CloudCheckPhase.downloading) ...[
              const SizedBox(height: 8),
              Text(cloudError!,
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFFC62828))),
            ],
          ],
        );
    }
  }

  Widget _buildDownloadingControls() {
    final percent = (downloadProgress * 100).clamp(0, 100).round();
    final progressLabel = downloadBytesTotal > 0
        ? '$percent%  (${_formatSize((downloadProgress * downloadBytesTotal).round())} / ${_formatSize(downloadBytesTotal)})'
        : l10n.cloudFirmwareDownloading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.pill),
          child: LinearProgressIndicator(
            value: downloadBytesTotal > 0 ? downloadProgress : null,
            minHeight: 8,
            color: primary,
            backgroundColor: const Color(0xFFE4E4E4),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                progressLabel,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.textTertiary),
              ),
            ),
            TextButton(
              onPressed: onCancelDownload,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                visualDensity: VisualDensity.compact,
              ),
              child:
                  Text(l10n.cancelButton, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLocalCard(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F7F6),
        borderRadius: BorderRadius.circular(AppRadii.r18),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: primary.withValues(alpha: 0.3), width: 1),
                ),
                child: Icon(Icons.folder_open, color: primary, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.localFirmwareTitle,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textTertiary,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (selectedFileName.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.grayE0),
              ),
              child: Row(
                children: [
                  Icon(
                    selectedFromCloud
                        ? Icons.cloud_done_outlined
                        : Icons.insert_drive_file_outlined,
                    size: 20,
                    color: primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selectedFileName,
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          selectedFileSize > 0
                              ? '${selectedFromCloud ? l10n.fromCloudLabel : l10n.fromLocalLabel} · ${_formatSize(selectedFileSize)}'
                              : (selectedFromCloud
                                  ? l10n.fromCloudLabel
                                  : l10n.fromLocalLabel),
                          style: const TextStyle(
                              fontSize: 11, color: AppColors.textTertiary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (selectedFileName.isNotEmpty) const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _downloading ? null : onSelectFile,
              icon: const Icon(Icons.folder_open, size: 20),
              label: Text(selectedFileName.isEmpty
                  ? l10n.selectFirmwareFile
                  : l10n.selectFirmwareFileAgain),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.pill)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNotConnectedBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3DB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFC7A400)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded,
              color: Color(0xFFC7A400), size: 24),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.otaDeviceNotConnected,
              style: const TextStyle(fontSize: 14, color: Color(0xFF8B6914)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSystemCheckCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F7F6),
        borderRadius: BorderRadius.circular(AppRadii.r18),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.systemCheckTitle,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.textTertiary,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 14),
          _SystemCheckItem(
            icon: Icons.battery_charging_full,
            label: l10n.batteryCheckLabel,
            passed: _batteryOk,
            unknown: recStatus?.batteryPercent == null &&
                device.batteryPercent == null &&
                recStatus?.isCharging != true,
          ),
          const SizedBox(height: 12),
          _SystemCheckItem(
            icon:
                recStatus?.state == 'transmitting' ? Icons.sync : Icons.mic_off,
            label: recStatus?.state == 'transmitting'
                ? (l10n.locale.languageCode == 'zh'
                    ? '等待设备空闲'
                    : 'Waiting for Clip to be idle')
                : l10n.notRecordingLabel,
            passed: _idle,
            unknown: recStatus == null || recStatus?.state == 'transmitting',
          ),
          const SizedBox(height: 12),
          _SystemCheckItem(
            icon: Icons.bluetooth_connected,
            label: l10n.deviceConnectedLabel,
            passed: connected,
            unknown: false,
          ),
        ],
      ),
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _SystemCheckItem extends StatelessWidget {
  const _SystemCheckItem({
    required this.icon,
    required this.label,
    required this.passed,
    required this.unknown,
  });

  final IconData icon;
  final String label;
  final bool passed;
  final bool unknown;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Row(
      children: [
        Icon(icon,
            size: 22,
            color: passed
                ? primary
                : (unknown ? AppColors.textTertiary : AppColors.danger)),
        const SizedBox(width: 12),
        Expanded(
            child: Text(label,
                style: const TextStyle(
                    fontSize: 14,
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w500))),
        Icon(
          passed
              ? Icons.check_circle
              : (unknown ? Icons.help_outline : Icons.cancel),
          size: 22,
          color: passed
              ? primary
              : (unknown ? AppColors.textTertiary : AppColors.danger),
        ),
      ],
    );
  }
}

class _ProgressView extends StatefulWidget {
  const _ProgressView({
    super.key,
    required this.primary,
    required this.title,
    required this.firmwareLabel,
    required this.progressTarget,
    required this.hintTitle,
    required this.hintText,
    required this.l10n,
  });

  final Color primary;
  final String title;
  final String firmwareLabel;
  final ValueListenable<double> progressTarget;
  final String hintTitle;
  final String hintText;
  final AppLocalizations l10n;

  @override
  State<_ProgressView> createState() => _ProgressViewState();
}

/// Smooths mcumgr progress (many small BLE updates) so the bar and % do not flicker.
class _ProgressViewState extends State<_ProgressView>
    with SingleTickerProviderStateMixin {
  static const double _snapEpsilon = 0.001;
  static const double _lerpFactor = 0.22;

  late final Ticker _ticker;
  double _displayProgress = 0;
  double _targetProgress = 0;

  @override
  void initState() {
    super.initState();
    _targetProgress = widget.progressTarget.value.clamp(0.0, 1.0);
    _displayProgress = _targetProgress;
    widget.progressTarget.addListener(_onTargetChanged);
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(covariant _ProgressView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progressTarget != widget.progressTarget) {
      oldWidget.progressTarget.removeListener(_onTargetChanged);
      widget.progressTarget.addListener(_onTargetChanged);
      _onTargetChanged();
    }
  }

  @override
  void dispose() {
    widget.progressTarget.removeListener(_onTargetChanged);
    _ticker.dispose();
    super.dispose();
  }

  void _onTargetChanged() {
    _targetProgress = widget.progressTarget.value.clamp(0.0, 1.0);
    if (!_ticker.isActive &&
        (_displayProgress - _targetProgress).abs() > _snapEpsilon) {
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    final t = _targetProgress;
    var d = _displayProgress;
    final diff = t - d;
    if (diff.abs() < _snapEpsilon) {
      if ((d - t).abs() > _snapEpsilon * 0.1) {
        setState(() => _displayProgress = t);
      }
      _ticker.stop();
      return;
    }
    d = d + diff * _lerpFactor;
    setState(() => _displayProgress = d.clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) {
    final percent = (_displayProgress * 100).round().clamp(0, 100);
    return SingleChildScrollView(
      child: Column(children: [
        const SizedBox(height: 36),
        Text(widget.title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w500,
                fontSize: AppTypography.s18)),
        const SizedBox(height: 10),
        Text('$percent%',
            style: Theme.of(context).textTheme.displayLarge?.copyWith(
                fontWeight: FontWeight.w500, fontSize: AppTypography.s24)),
        const SizedBox(height: 30),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.pill),
          child: LinearProgressIndicator(
            value: _displayProgress,
            minHeight: 10,
            color: widget.primary,
            backgroundColor: const Color(0xFFE4E4E4),
          ),
        ),
        const SizedBox(height: 14),
        Text('${widget.l10n.firmwareLabel} ${widget.firmwareLabel}',
            textAlign: TextAlign.center,
            style: const TextStyle(
                color: AppColors.textTertiary,
                fontWeight: FontWeight.w500,
                fontSize: AppTypography.s14)),
        const SizedBox(height: 36),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
          decoration: BoxDecoration(
            color: AppColors.surfaceSubtle,
            borderRadius: BorderRadius.circular(AppRadii.r16),
            border: Border.all(color: AppColors.grayE0),
          ),
          child: Column(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3DB),
                  borderRadius: BorderRadius.circular(AppRadii.r26),
                ),
                child: const Icon(Icons.warning_amber_rounded,
                    color: Color(0xFFC7A400), size: 28),
              ),
              const SizedBox(height: 14),
              Text(widget.hintTitle,
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontSize: AppTypography.s14),
                  textAlign: TextAlign.center),
              const SizedBox(height: 10),
              Text(widget.hintText,
                  style: TextStyle(
                      color: widget.primary.withValues(alpha: 0.85),
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      fontSize: AppTypography.s14),
                  textAlign: TextAlign.center),
            ],
          ),
        ),
      ]),
    );
  }
}

class _SuccessView extends StatelessWidget {
  final bool initializing;
  final bool alreadyInstalled;
  const _SuccessView({
    required this.alreadyInstalled,
    required this.initializing,
    super.key,
    required this.primary,
    required this.version,
    required this.onBack,
    required this.l10n,
  });

  final Color primary;
  final String version;
  final VoidCallback onBack;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
            child: SingleChildScrollView(
                child: Column(children: [
          const SizedBox(height: 70),
          _BigCheckIcon(primary: primary),
          const SizedBox(height: 28),
          Text(
            initializing
                ? context.clipText('初始化完成', 'Clip initialized')
                : l10n.updateSuccessfulTitle,
            style: Theme.of(context).textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w500, fontSize: AppTypography.s22),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          Text(
            alreadyInstalled
                ? context.clipText('固件 $version 已安装，可以添加设备。',
                    'Firmware $version is installed. Clip is ready to add.')
                : context.clipText('Clip 已重启，当前版本已核实为 $version。',
                    'Clip restarted. Verified firmware $version.'),
            style: const TextStyle(
                color: Color(0xFF9CA3AF),
                height: 1.4,
                fontWeight: FontWeight.w500,
                fontSize: AppTypography.s14),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
        ]))),
        AppPrimaryPillButton(
            label: initializing
                ? context.clipText('添加设备', 'Add Clip')
                : l10n.backToDevice,
            onPressed: onBack),
        const SizedBox(height: 26),
      ],
    );
  }
}

class _FailureView extends StatelessWidget {
  const _FailureView({
    super.key,
    required this.primary,
    this.errorMessage,
    required this.onBack,
    required this.l10n,
  });

  final Color primary;
  final String? errorMessage;
  final VoidCallback onBack;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
            child: SingleChildScrollView(
                child: Column(children: [
          const SizedBox(height: 70),
          Container(
            width: 160,
            height: 160,
            decoration: BoxDecoration(
                color: const Color(0xFFFFE5E5),
                borderRadius: BorderRadius.circular(80)),
            child: const Center(
                child: Icon(Icons.close, size: 56, color: Color(0xFFE25555))),
          ),
          const SizedBox(height: 26),
          Text(
            l10n.updateFailedTitle,
            style: Theme.of(context).textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w500, fontSize: AppTypography.s22),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            errorMessage ?? l10n.updateFailedMessage,
            style: const TextStyle(
                color: Color(0xFF9CA3AF),
                height: 1.4,
                fontWeight: FontWeight.w500,
                fontSize: AppTypography.s14),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
        ]))),
        AppPrimaryPillButton(label: l10n.backToDevice, onPressed: onBack),
        const SizedBox(height: 26),
      ],
    );
  }
}

class _BigCheckIcon extends StatelessWidget {
  final Color primary;

  const _BigCheckIcon({required this.primary});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 180,
      height: 180,
      decoration: BoxDecoration(
        color: primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(90),
      ),
      child: Center(
        child: Container(
          width: 128,
          height: 128,
          decoration: BoxDecoration(
              color: primary, borderRadius: BorderRadius.circular(64)),
          child: const Icon(Icons.check, color: Colors.white, size: 56),
        ),
      ),
    );
  }
}
