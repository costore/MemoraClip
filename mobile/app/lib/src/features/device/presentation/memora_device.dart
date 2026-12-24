import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

import '../../../app/theme/memora.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import '../../auth/presentation/clip_service_page.dart';
import '../../recordings/presentation/widgets/recording_session_sheet.dart';
import '../data/clip_service.dart';
import 'bluetooth_connect_gate.dart';
import 'clip_library_page.dart';
import 'clip_initialization_page.dart';
import 'clip_device_actions.dart';
import 'clip_owner_portrait.dart';
import 'clip_setup.dart';
import 'device_controller.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';
import 'widgets/device_connect_sheet.dart';

/// Device-first presentation of the existing /devices route on iOS.
class MemoraDevice extends ConsumerStatefulWidget {
  const MemoraDevice({super.key});

  @override
  ConsumerState<MemoraDevice> createState() => _MemoraDeviceState();
}

class _MemoraDeviceState extends ConsumerState<MemoraDevice>
    with WidgetsBindingObserver {
  bool busy = false;
  bool foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) {
      setState(() => foreground = state == AppLifecycleState.resumed);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _connect([Device? remembered, bool setup = false]) async {
    if (busy || ref.read(deviceControllerProvider.notifier).upgrading) return;
    setState(() => busy = true);
    try {
      if (!await ensureBluetoothReadyForConnect(context) || !mounted) return;
      if (remembered != null) {
        final controller = ref.read(deviceControllerProvider.notifier);
        if (await controller.connectById(remembered.id,
            displayName: remembered.name)) {
          return;
        }
        if (!mounted) return;
        if (setup) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(context.clipText('未能重新连接，请确认 Clip 已开机并靠近手机。',
                  'Could not reconnect. Turn on Clip and keep it close.'))));
          return;
        }
      }
      await DeviceConnectSheet.show(context, guideOnConnect: true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.clipText('暂时找不到 Clip，请靠近设备再试。',
                'Move closer to your Clip and try again.'))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _initialize() async {
    if (busy || ref.read(deviceControllerProvider.notifier).upgrading) return;
    final device = await Navigator.of(context, rootNavigator: true)
        .push<Device>(
            MaterialPageRoute(builder: (_) => const ClipInitializationPage()));
    // Only the explicit Add action on the verified success screen returns a device.
    if (device != null && mounted) await _connect(device, true);
  }

  Future<void> _choose(List<Device> known, String? active) async {
    if (busy) return;
    if (known.isEmpty) return _connect();
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
          child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              children: [
            for (final device in known)
              ListTile(
                leading: ClipOwnerPortrait(
                    device: device, size: 44, editable: false),
                title: Text(device.name),
                trailing: device.id == active
                    ? const Icon(CupertinoIcons.checkmark, color: Memora.blue)
                    : null,
                onTap: () => Navigator.pop(ctx, device.id),
              ),
            ListTile(
                leading: const Icon(CupertinoIcons.add),
                title: Text(
                    context.clipText('连接另一台 Clip', 'Connect another Clip')),
                onTap: () => Navigator.pop(ctx, '')),
          ])),
    );
    if (!mounted || choice == null || choice == active) return;
    await _connect(known.where((d) => d.id == choice).firstOrNull);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final state = ref.watch(deviceControllerProvider);
    final saved = ref.watch(devicesListProvider);
    final known = saved.valueOrNull ?? const <Device>[];
    final active = state.connection?.device.remoteId.toString();
    if (saved.isLoading && !saved.hasValue ||
        active != null &&
            !known.any((d) => d.id == active) &&
            (saved.isLoading || busy)) {
      return const Scaffold(body: Center(child: CupertinoActivityIndicator()));
    }
    final pending = known.where((d) => d.setupPending);
    final setup =
        pending.where((d) => d.id == active).firstOrNull ?? pending.firstOrNull;
    if (setup != null) {
      return ClipSetup(
          key: ValueKey(setup.id),
          device: setup,
          reconnect: () => _connect(setup, true));
    }
    final id = active ?? state.lastConnectedDeviceId ?? known.firstOrNull?.id;
    final device = known.where((d) => d.id == id).firstOrNull;
    final connected = active != null;
    final recording = connected && state.firmwareAppearsRecordingOrPaused;
    final waiting = busy || state.reconnectStatus == 'reconnecting';
    final visible = foreground &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    // Stop idle BLE polling as soon as a sheet or another page takes over.
    final upload = id != null &&
            visible &&
            connected &&
            !ref.read(deviceControllerProvider.notifier).upgrading
        ? ref.watch(wifiTransferControllerProvider(id))
        : null;
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.height < 690;
    final portraitSize = compact
        ? (screen.height * (connected ? .20 : .31)).clamp(116, 198).toDouble()
        : (screen.shortestSide * (connected ? .56 : .89))
            .clamp(connected ? 174 : 204, connected ? 270 : 364)
            .toDouble();
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 530),
        child: CustomScrollView(slivers: [
          SliverPadding(
              padding: const EdgeInsets.fromLTRB(24, 10, 18, 2),
              sliver: SliverToBoxAdapter(
                child: Row(children: [
                  const MemoraMark(size: 23),
                  const SizedBox(width: 9),
                  const Expanded(
                      child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text('Memora Clip',
                                  style: TextStyle(
                                      fontSize: 21,
                                      height: 1.15,
                                      color: Memora.ink,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -.8))))),
                  if (!recording) ...[
                    TextButton(
                        key: const ValueKey('clip-initialize'),
                        onPressed:
                            waiting || saved.hasError ? null : _initialize,
                        style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(44, 44),
                            maximumSize: const Size(102, 56)),
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(t('设备初始化', 'Initialize')))),
                    IconButton(
                        key: const ValueKey('clip-add'),
                        tooltip: known.isEmpty
                            ? t('添加设备', 'Add Clip')
                            : t('切换设备', 'Switch device'),
                        onPressed:
                            waiting ? null : () => _choose(known, active),
                        icon: const Icon(CupertinoIcons.plus, size: 24)),
                  ],
                  IconButton(
                      tooltip: t('设置', 'Settings'),
                      onPressed: () => context.push('/settings'),
                      icon: const Icon(CupertinoIcons.gear_alt, size: 25)),
                ]),
              )),
          SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(26, 4, 26, 20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Spacer(flex: 2),
                      Center(
                        child: device == null
                            ? ClipPortrait(size: portraitSize)
                            : ClipOwnerPortrait(
                                device: device, size: portraitSize),
                      ),
                      const SizedBox(height: 12),
                      _DeviceName(
                        name: device?.name ??
                            (connected
                                ? 'Clip'
                                : t('连接你的 Clip', 'Connect your Clip')),
                        paired: device != null,
                        onPressed: waiting || device == null
                            ? null
                            : () => showClipDeviceActions(context, ref, device),
                      ),
                      const SizedBox(height: 10),
                      if (connected) ...[
                        _Status(
                            battery: device?.batteryPercent,
                            recording: recording,
                            paused: state.firmwareRecState == 'paused'),
                        const SizedBox(height: 20),
                        if (ClipSimulatorBridge.allowRecording)
                          Center(
                              child: CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 20),
                            onPressed: () => RecordingSessionSheet.show(context,
                                batteryPercent: device?.batteryPercent),
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Icon(
                                  recording
                                      ? CupertinoIcons.slider_horizontal_3
                                      : CupertinoIcons.circle_fill,
                                  size: 18,
                                  color: Memora.recording),
                              const SizedBox(width: 8),
                              Flexible(
                                  child: Text(t('录音控制', 'Recording controls'),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                          color: Memora.ink,
                                          fontWeight: FontWeight.w600))),
                            ]),
                          ))
                        else
                          Text(
                              recording
                                  ? t('按住侧键约 1 秒结束录音',
                                      'Hold the side button for 1 second to finish.')
                                  : t('按住侧键，感到振动后松开即可录音。',
                                      'Hold the side button until it vibrates, then release to record.'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Memora.muted,
                                  fontSize: 14,
                                  height: 1.4)),
                        const Spacer(),
                        const SizedBox(height: 20),
                        _DeviceControls(
                            id: active, device: device, transfer: upload),
                      ] else ...[
                        Text(
                            waiting
                                ? t('正在连接…', 'Connecting…')
                                : device == null
                                    ? t('打开 Clip，把它放在手机旁。',
                                        'Turn on Clip and place it near your phone.')
                                    : t('尚未连接，请将 Clip 放在手机旁。',
                                        'Move Clip near your phone to reconnect.'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Memora.muted,
                                fontSize: 16,
                                height: 1.45)),
                        const Spacer(flex: 3),
                        SizedBox(height: compact ? 15 : 34),
                        FilledButton(
                          key: const ValueKey('clip-connect'),
                          style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(56)),
                          onPressed: waiting ? null : () => _connect(device),
                          child: waiting
                              ? const CupertinoActivityIndicator(
                                  color: Colors.white)
                              : Text(
                                  device == null
                                      ? t('连接 Clip', 'Connect Clip')
                                      : t('重新连接', 'Reconnect'),
                                  style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(height: 8),
                        if (known.isEmpty)
                          TextButton(
                            key: const ValueKey('clip-initial-server'),
                            onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                    builder: (_) => const ClipServicePage(
                                        beforePairing: true))),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(CupertinoIcons.globe, size: 17),
                                const SizedBox(width: 6),
                                Text(t('服务地址', 'Server')),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                      ref
                                              .watch(clipServiceProvider)
                                              ?.clipAddress ??
                                          t('未设置', 'Not configured'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          const TextStyle(color: Memora.muted)),
                                ),
                                const SizedBox(width: 4),
                                const Icon(CupertinoIcons.chevron_forward,
                                    size: 13),
                              ],
                            ),
                          ),
                        Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              TextButton(
                                  onPressed: () =>
                                      context.push(ClipLibraryPage.path(id)),
                                  child: Text(t('录音列表', 'Recordings'),
                                      style: const TextStyle(
                                          color: Memora.muted, fontSize: 15))),
                              if (id != null) ...[
                                TextButton(
                                    onPressed: () => context
                                        .push('/device/$id/wifi-transfer'),
                                    child: Text(t('云端上传', 'Cloud uploads'),
                                        style: const TextStyle(
                                            color: Memora.muted,
                                            fontSize: 15))),
                                TextButton(
                                    onPressed: () => context
                                        .push('/device/$id/linked-phones'),
                                    child: Text(t('关联手机', 'Linked phones'),
                                        style: const TextStyle(
                                            color: Memora.muted,
                                            fontSize: 15))),
                              ],
                            ]),
                        const Spacer(),
                      ],
                      if (connected) const Spacer(),
                    ]),
              )),
        ]),
      ))),
    );
  }
}

class _DeviceName extends StatelessWidget {
  const _DeviceName({required this.name, required this.paired, this.onPressed});
  final String name;
  final bool paired;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = Text(name,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
            fontSize: 31,
            fontWeight: FontWeight.w700,
            color: Memora.ink,
            height: 1.18,
            letterSpacing: -.95));
    if (!paired) return label;
    return Center(
        child: Semantics(
      key: const ValueKey('clip-device-actions'),
      button: true,
      enabled: onPressed != null,
      label: name,
      hint: context.clipText('打开设备管理菜单', 'Open device actions'),
      excludeSemantics: true,
      onTap: onPressed,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        minimumSize: const Size(76, 48),
        pressedOpacity: .48,
        onPressed: onPressed,
        child: label,
      ),
    ));
  }
}

class _Status extends ConsumerStatefulWidget {
  const _Status({this.battery, required this.recording, required this.paused});
  final int? battery;
  final bool recording;
  final bool paused;
  @override
  ConsumerState<_Status> createState() => _StatusState();
}

class _StatusState extends ConsumerState<_Status> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(_Status oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recording != widget.recording ||
        oldWidget.paused != widget.paused) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _tick?.cancel();
    if (widget.recording && !widget.paused) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && TickerMode.valuesOf(context).enabled) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final seconds = widget.recording
        ? ref
            .read(deviceControllerProvider.notifier)
            .activeRecordingDurationSeconds
        : null;
    final time = seconds == null
        ? ''
        : '  ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    final label = widget.paused
        ? t('已暂停', 'Paused')
        : widget.recording
            ? t('录音中', 'Recording')
            : t('已连接', 'Connected');
    final battery = widget.battery;
    return Wrap(
        alignment: WrapAlignment.center,
        spacing: 16,
        runSpacing: 6,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(CupertinoIcons.circle_fill,
                size: 9,
                color: widget.recording ? Memora.recording : Memora.green),
            const SizedBox(width: 6),
            Text('$label$time',
                style: const TextStyle(
                    color: Memora.ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    fontFeatures: [FontFeature.tabularFigures()])),
          ]),
          if (battery != null)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 24,
                height: 13,
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  border: Border.all(color: Memora.muted),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: (battery / 100).clamp(0, 1).toDouble(),
                  child: DecoratedBox(
                      decoration: BoxDecoration(
                    color: battery <= 20 ? Memora.recording : Memora.ink,
                    borderRadius: BorderRadius.circular(1.8),
                  )),
                ),
              ),
              const SizedBox(width: 1),
              const SizedBox(
                  width: 1.5,
                  height: 5,
                  child: ColoredBox(color: Memora.muted)),
              const SizedBox(width: 5),
              Text('$battery%',
                  style: const TextStyle(color: Memora.muted, fontSize: 15)),
            ]),
        ]);
  }
}

class _DeviceControls extends StatelessWidget {
  const _DeviceControls(
      {required this.id, required this.device, required this.transfer});
  final String id;
  final Device? device;
  final WifiTransferController? transfer;

  String _uploadLabel(BuildContext context, ClipUploadProgress? progress) {
    final m = transfer;
    final t = context.clipText;
    if (m == null) return '';
    if (progress != null) {
      if (progress.awaitingReceipt) return t('等待云端确认', 'Confirming');
      if (progress.livePercent == null) return '${progress.percent}%';
      if (!progress.showProgress) return t('准备补齐', 'Preparing sync');
      return t('补齐中 ${progress.percent}%', 'Syncing ${progress.percent}%');
    }
    if (m.unsupported) return t('需要升级', 'Update required');
    if (m.cloudAllowsLive && m.cloudLive['streaming'] == true) {
      return t('正在接收', 'Streaming');
    }
    if (!m.loggedIn) return m.busy ? t('正在检查', 'Checking') : t('待设置', 'Set up');
    if (m.linkRequired) return t('待关联', 'Link phone');
    if (m.needsServiceSync) return t('待同步', 'Sync service');
    if (m.pendingForClip) return t('等待激活', 'Verify');
    if (!m.serverActive) return t('待授权', 'Authorize');
    if (m.active &&
        m.matchesAccount &&
        m.status['phase'] == 'cleaning' &&
        m.status['persisted'] == true) {
      return t('已存至云端', 'Saved to cloud');
    }
    if (m.liveEnabled && m.cloudAllowsLive) return t('边录边传已开', 'Live enabled');
    if (m.active && m.status['phase'] == 'indexing') {
      return t('正在检查', 'Checking');
    }
    final count = m.status['queued'];
    if (count is int && count > 0) return t('$count 条待传', '$count pending');
    if (!m.supportsBackfill) return t('需要升级', 'Update required');
    return t('已开启', 'On');
  }

  @override
  Widget build(BuildContext context) {
    final m = transfer;
    final t = context.clipText;
    final progress = m?.uploadProgress;
    final networks = m?.profiles.length ?? 0;
    final phones = m?.linkedPhones;
    return Material(
      color: Memora.background,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        _ControlRow(
            icon: CupertinoIcons.wifi,
            title: 'Wi-Fi',
            value: m?.canManage != true
                ? ''
                : m?.status['wifi'] == true
                    ? t('已连接', 'Connected')
                    : networks > 0
                        ? t('已保存 $networks 个', '$networks saved')
                        : t('添加网络', 'Set up'),
            path: '/device/$id/wifi-router'),
        _ControlRow(
            icon: CupertinoIcons.cloud_upload,
            title: t('云端上传', 'Cloud uploads'),
            value: _uploadLabel(context, progress),
            progress: progress != null && progress.showProgress
                ? progress.fraction
                : null,
            path: '/device/$id/wifi-transfer'),
        _ControlRow(
            icon: CupertinoIcons.waveform,
            title: t('录音列表', 'Recordings'),
            path: ClipLibraryPage.path(id)),
        _ControlRow(
            icon: CupertinoIcons.device_phone_portrait,
            title: t('关联手机', 'Linked phones'),
            value: phones == null
                ? ''
                : '${phones.entries.length} / ${phones.limit}',
            path: '/device/$id/linked-phones'),
        _ControlRow(
            icon: CupertinoIcons.slider_horizontal_3,
            title: t('设备设置', 'Device settings'),
            value: device?.firmwareVersion ?? '',
            path: '/device/$id',
            last: true),
      ]),
    );
  }
}

class _ControlRow extends StatelessWidget {
  const _ControlRow(
      {required this.icon,
      required this.title,
      required this.path,
      this.value = '',
      this.last = false,
      this.progress});
  final IconData icon;
  final String title;
  final String path;
  final String value;
  final bool last;
  final double? progress;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => context.push(path),
        child: Column(children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(19, 0, 14, 0),
              child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Row(children: [
                    Icon(icon, size: 22, color: Memora.ink),
                    const SizedBox(width: 15),
                    Expanded(
                        child: Text(title,
                            style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                                color: Memora.ink))),
                    if (value.isNotEmpty)
                      Expanded(
                          child: Text(value,
                              textAlign: TextAlign.end,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 14, color: Memora.muted))),
                    const SizedBox(width: 7),
                    const Icon(CupertinoIcons.chevron_right,
                        size: 16, color: Color(0xff98989e)),
                  ]))),
          if (progress != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(55, 0, 22, 8),
                child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(3))),
          if (!last) const Divider(height: .6, indent: 56),
        ]),
      );
}
