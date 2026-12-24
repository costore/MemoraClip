import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

import '../../../app/theme/memora.dart';
import '../data/device_repository.dart';
import 'clip_device_actions.dart';
import 'clip_relay_controller.dart';
import 'device_controller.dart';
import 'upload_widgets.dart';
import 'wifi_router_page.dart';
import 'wifi_transfer_controller.dart';
import 'wifi_transfer_page.dart';

/// Replaces the dashboard for a new Clip. Dismissing a pushed route or
/// relaunching the app cannot turn a saved BLE link into a completed setup.
class ClipSetup extends ConsumerStatefulWidget {
  const ClipSetup({super.key, required this.device, required this.reconnect});
  final Device device;
  final Future<void> Function() reconnect;
  @override
  ConsumerState<ClipSetup> createState() => _ClipSetupState();
}

class _ClipSetupState extends ConsumerState<ClipSetup> {
  bool _cloud = false;
  bool _working = false;
  String? _problem;

  bool get _connected =>
      ref
          .read(deviceControllerProvider)
          .connection
          ?.device
          .remoteId
          .toString() ==
      widget.device.id;

  bool _canFinish(WifiTransferController m) {
    if (!m.setupReady) return false;
    if (m.wifiReady) return true;
    final relay = ref.read(clipRelayProvider);
    final id = widget.device.id;
    return m.relayVerified &&
        relay != null &&
        relay.ready(id) &&
        relay.enabled(id);
  }

  Future<void> _finish(WifiTransferController m) async {
    if (_working || !_cloud || !_connected || !_canFinish(m)) return;
    final device = m.device;
    if (device == null) return;
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      final repo = await ref.read(deviceRepositoryProvider.future);
      if (!mounted || !_connected || !await m.verifySetup()) return;
      if (!mounted ||
          !_connected ||
          m.device != device ||
          !_canFinish(m) ||
          !identical(
              m, ref.read(wifiTransferControllerProvider(widget.device.id)))) {
        return;
      }
      if (!await repo.finishSetup(widget.device.id, device)) {
        if (mounted) setState(() => _problem = 'link_changed');
        return;
      }
      if (mounted) ref.read(deviceDbRevisionProvider.notifier).state++;
    } catch (_) {
      if (mounted) setState(() => _problem = 'storage_error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _cancel() async {
    if (_working) return;
    final t = context.clipText;
    if (!await confirmUploadAction(
            context,
            t('取消添加这台 Clip？', 'Cancel setup?'),
            t('将从这部 iPhone 移除设备记录。录音和蓝牙配对会保留。',
                'Remove this Clip from the app. Recordings and Bluetooth pairing will be kept.'),
            t('取消添加', 'Cancel setup')) ||
        !mounted) {
      return;
    }
    setState(() => _working = true);
    try {
      await removeDeviceFromPhone(context, ref, widget.device);
    } catch (_) {
      if (mounted) setState(() => _problem = 'storage_error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final device = widget.device;
    final link = ref.watch(deviceControllerProvider);
    final connected = link.connection?.device.remoteId.toString() == device.id;
    // A sheet or confirmation dialog temporarily covers this route. Keep
    // its controller and the step that opened the sheet alive throughout.
    final m =
        connected && !ref.read(deviceControllerProvider.notifier).upgrading
            ? ref.watch(wifiTransferControllerProvider(device.id))
            : null;
    final waiting =
        _working || link.reconnectStatus == 'reconnecting' || m?.busy == true;
    final relay =
        m?.supportsPhoneRelay == true ? ref.watch(clipRelayProvider) : null;
    final phone =
        relay != null && relay.ready(device.id) && relay.enabled(device.id);
    final cloud = _cloud;
    final ready = cloud ? m != null && _canFinish(m) : m?.wifiReady == true;
    final updateForRelay = m?.needsRelayUpdate == true;
    final canTest = m != null &&
        m.canManage &&
        !m.active &&
        m.profiles.isNotEmpty &&
        m.live['recording'] != true &&
        !waiting;
    return PopScope(
        canPop: false,
        child: Scaffold(
            backgroundColor: Memora.background,
            appBar: AppBar(
                automaticallyImplyLeading: false,
                leading: _cloud
                    ? IconButton(
                        tooltip: t('返回 Wi-Fi 设置', 'Back to Wi-Fi'),
                        onPressed: _working
                            ? null
                            : () => setState(() {
                                  _cloud = false;
                                  _problem = null;
                                }),
                        icon: const Icon(CupertinoIcons.back))
                    : null,
                title: Text(t('添加设备', 'Add Clip')),
                actions: [
                  IconButton(
                      tooltip: t('取消添加', 'Cancel setup'),
                      onPressed: _working || m?.busy == true ? null : _cancel,
                      icon: const Icon(CupertinoIcons.xmark, size: 19))
                ]),
            body: SafeArea(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(22, 6, 22, 8),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(children: [
                                          Expanded(
                                              child: Text(device.name,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  maxLines: 1,
                                                  style: const TextStyle(
                                                      fontSize: 14,
                                                      color: Memora.muted))),
                                          const SizedBox(width: 10),
                                          Text(cloud ? '2 / 2' : '1 / 2',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  color: Memora.muted,
                                                  fontSize: 14)),
                                        ]),
                                        const SizedBox(height: 8),
                                        Row(children: [
                                          for (var i = 0; i < 2; i++) ...[
                                            if (i > 0) const SizedBox(width: 6),
                                            Expanded(
                                                child: Container(
                                                    height: 4,
                                                    decoration: BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(3),
                                                        color: i == 0 && cloud
                                                            ? Memora.green
                                                            : i == 0 || cloud
                                                                ? Memora.blue
                                                                : Memora
                                                                    .rule))),
                                          ]
                                        ]),
                                        const SizedBox(height: 18),
                                        Semantics(
                                            header: true,
                                            child: Text(
                                                cloud
                                                    ? t('设置云端上传',
                                                        'Set up cloud uploads')
                                                    : m?.supportsPhoneRelay ==
                                                            true
                                                        ? t('选择上传网络',
                                                            'Choose a connection')
                                                        : t('设置 Wi-Fi',
                                                            'Set up Wi-Fi'),
                                                style: const TextStyle(
                                                    color: Memora.ink,
                                                    fontSize: 25,
                                                    letterSpacing: -.65,
                                                    fontWeight:
                                                        FontWeight.w700))),
                                        if (!cloud && connected)
                                          Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 5),
                                              child: Text(
                                                  ready
                                                      ? t('Clip 已通过网络连接测试。',
                                                          'Clip connected successfully.')
                                                      : phone
                                                          ? t('可跳过 Wi-Fi，通过蓝牙使用这部 iPhone 的网络，可能会消耗蜂窝流量。',
                                                              'Skip Wi-Fi to upload through this iPhone over Bluetooth. Cellular data may be used.')
                                                          : updateForRelay
                                                              ? t('可以添加 Wi-Fi，或升级到固件 1.4.10 后仅使用蓝牙。',
                                                                  'Add Wi-Fi or update to firmware 1.4.10 to use Bluetooth alone.')
                                                              : m?.supportsPhoneRelay ==
                                                                      true
                                                                  ? t('选择 Wi-Fi，或开启蓝牙兜底后继续。',
                                                                      'Choose Wi-Fi or turn on Bluetooth fallback to continue.')
                                                                  : t('为 Clip 选择可用的 Wi-Fi。',
                                                                      'Choose a Wi-Fi network for Clip.'),
                                                  style: const TextStyle(
                                                      fontSize: 14,
                                                      height: 1.35,
                                                      color: Memora.muted))),
                                      ])),
                              Expanded(
                                  child: !connected
                                      ? Center(
                                          child: SingleChildScrollView(
                                              padding: const EdgeInsets.all(24),
                                              child: Text(
                                                  t('蓝牙已断开。请将 Clip 放在手机旁并重新连接。',
                                                      'Bluetooth disconnected. Bring Clip close and reconnect.'),
                                                  textAlign: TextAlign.center)))
                                      : m == null ||
                                              !m.connected && m.error == null
                                          ? const Center(
                                              child:
                                                  CupertinoActivityIndicator())
                                          : cloud
                                              ? WifiTransferPage(
                                                  deviceId: device.id,
                                                  setup: true)
                                              : WifiRouterPage(
                                                  deviceId: device.id,
                                                  setup: true)),
                              if (_problem != null)
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 20),
                                    child: UploadNote(
                                        context.clipError(_problem!),
                                        error: true)),
                              if (!connected ||
                                  ready ||
                                  (!cloud && m?.profiles.isNotEmpty == true))
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        20, 10, 20, 10),
                                    child: !connected
                                        ? FilledButton(
                                            onPressed: waiting
                                                ? null
                                                : widget.reconnect,
                                            child: Text(waiting
                                                ? t('正在连接…', 'Connecting…')
                                                : t('重新连接', 'Reconnect')))
                                        : cloud
                                            ? FilledButton(
                                                key: const ValueKey(
                                                    'setup-finish'),
                                                onPressed: waiting ||
                                                        !ready ||
                                                        m == null
                                                    ? null
                                                    : () => _finish(m),
                                                child: Text(t(
                                                    '开始使用', 'Start using Clip')))
                                            : ready
                                                ? FilledButton(
                                                    key: const ValueKey(
                                                        'setup-next'),
                                                    onPressed: waiting
                                                        ? null
                                                        : () => setState(() {
                                                              _cloud = true;
                                                              _problem = null;
                                                            }),
                                                    child:
                                                        Text(t('下一步', 'Next')))
                                                : OutlinedButton(
                                                    onPressed: canTest
                                                        ? () => m.testNetwork(0)
                                                        : null,
                                                    child: Text(m?.active ==
                                                            true
                                                        ? t('正在验证网络…',
                                                            'Checking network…')
                                                        : t('测试首选网络', 'Test preferred network')))),
                              if (!cloud && connected && phone && !ready)
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        20, 6, 20, 12),
                                    child: FilledButton.icon(
                                        key: const ValueKey('setup-phone'),
                                        onPressed: waiting
                                            ? null
                                            : () => setState(() {
                                                  _cloud = true;
                                                  _problem = null;
                                                }),
                                        icon: const Icon(
                                            CupertinoIcons.bluetooth,
                                            size: 19),
                                        label: Text(t('使用蓝牙继续',
                                            'Continue with Bluetooth')))),
                              if (m != null &&
                                  m.canManage &&
                                  (updateForRelay || !m.supportsOpen) &&
                                  !cloud)
                                TextButton(
                                    key: const ValueKey('setup-update'),
                                    onPressed: waiting || m.active
                                        ? null
                                        : () => context.push(
                                            '/device/${device.id}/firmware'),
                                    child: Text(updateForRelay
                                        ? t('更新固件', 'Update firmware')
                                        : t('升级固件以支持开放网络',
                                            'Update firmware for open networks'))),
                            ]))))));
  }
}
