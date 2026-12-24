import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show WifiNetwork;

import '../../../app/theme/memora.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import 'clip_settings_widgets.dart';
import 'clip_relay_controller.dart';
import 'clip_wifi_editor.dart';
import 'upload_widgets.dart';
import 'wifi_router_onboarding.dart';
import 'wifi_transfer_controller.dart';

enum _NetworkAction { test, edit, prefer, forget }

class WifiRouterPage extends ConsumerStatefulWidget {
  const WifiRouterPage({super.key, required this.deviceId, this.setup = false});
  final String deviceId;
  final bool setup;
  @override
  ConsumerState<WifiRouterPage> createState() => _WifiRouterPageState();
}

class _WifiRouterPageState extends ConsumerState<WifiRouterPage> {
  bool _scanning = false;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _available(WifiTransferController m) =>
      mounted &&
      identical(ref.read(wifiTransferControllerProvider(widget.deviceId)), m) &&
      ClipSimulatorBridge.allowConfiguration &&
      m.canEditWifi;

  void _feedback(String label) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
          SnackBar(content: Text(label), duration: const Duration(seconds: 2)));
  }

  Future<void> _scan(WifiTransferController m, {required bool previous}) async {
    if (_scanning || (previous ? !m.canEditWifi : !m.canManageWifi)) return;
    setState(() => _scanning = true);
    try {
      await m.scan(previous: previous);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _edit(WifiTransferController m,
      {required String name, required String security}) async {
    if (!_available(m)) return;
    final id = m.device;
    final saved = m.profiles;
    final editing = saved.contains(name);
    if (!editing && saved.length >= WifiRouterOnboarding.capacity) {
      _feedback(context.clipError('profiles_full'));
      return;
    }
    final info = await m.networkInput(
        showModalBottomSheet<({String name, String password})>(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            useSafeArea: true,
            builder: (_) => ClipWifiEditor(
                name: name,
                saved: saved,
                test: widget.setup && m.canManageWifi,
                knownOpen: security == 'open' && m.supportsOpen && !editing)));
    if (!mounted || info == null) return;
    if (!_available(m) || m.device != id || !listEquals(saved, m.profiles)) {
      _feedback(context.clipError('link_changed'));
      return;
    }
    final deferred = !m.canManageWifi;
    final savedOk = await m.saveNetwork(info.name, info.password,
        test: widget.setup && !deferred);
    if (!mounted || !savedOk) return;
    if (_scroll.hasClients) {
      unawaited(_scroll.animateTo(0,
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut));
    }
    if (deferred) {
      _feedback(
          context.clipText('已保存，下次联网时生效', 'Saved for the next connection'));
    } else if (!widget.setup) {
      _feedback(context.clipText(
          editing ? '已更新「${info.name}」的密码' : '已将「${info.name}」保存到 Clip',
          editing
              ? 'Updated the password for ${info.name}'
              : 'Saved ${info.name} on Clip'));
    }
  }

  Future<void> _manage(WifiTransferController m, int index) async {
    final t = context.clipText;
    final id = m.device;
    final name = m.profiles[index];
    final open = m.openNetwork(index);
    final what = await m.networkInput(showModalBottomSheet<_NetworkAction>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        isScrollControlled: true,
        backgroundColor: Memora.background,
        builder: (ctx) {
          Widget row(_NetworkAction action, IconData icon, String label) =>
              ClipSettingsRow(
                  icon: icon,
                  title: label,
                  disclosure: false,
                  color: action == _NetworkAction.forget
                      ? Memora.recording
                      : Memora.ink,
                  onTap: () => Navigator.pop(ctx, action));
          return SafeArea(
              top: false,
              child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                            padding: const EdgeInsets.only(left: 5, bottom: 6),
                            child: Text(name,
                                style: const TextStyle(
                                    color: Memora.ink,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 22))),
                        Padding(
                            padding: const EdgeInsets.fromLTRB(5, 0, 5, 17),
                            child: Text(
                                open ? t('开放网络', 'Open network') : 'WPA2',
                                style: const TextStyle(color: Memora.muted))),
                        ClipSettingsGroup(children: [
                          if (m.canManageWifi)
                            row(_NetworkAction.test, CupertinoIcons.wifi,
                                t('测试连接', 'Test connection')),
                          if (index != 0)
                            row(_NetworkAction.prefer, CupertinoIcons.arrow_up,
                                t('设为首选', 'Make preferred')),
                          row(
                              _NetworkAction.edit,
                              CupertinoIcons.lock,
                              t(open ? '设置密码' : '修改密码',
                                  open ? 'Set password' : 'Change password')),
                        ]),
                        ClipSettingsGroup(children: [
                          row(
                              _NetworkAction.forget,
                              CupertinoIcons.minus_circle,
                              t('移除此网络', 'Forget network')),
                        ]),
                      ])));
        }));
    if (!mounted ||
        what == null ||
        !_available(m) ||
        m.device != id ||
        m.profiles.elementAtOrNull(index) != name) {
      return;
    }
    switch (what) {
      case _NetworkAction.test:
        if (m.canManageWifi) await m.testNetwork(index);
      case _NetworkAction.edit:
        await _edit(m, name: name, security: 'wpa2');
      case _NetworkAction.prefer:
        if (await m.changeNetworkOrder(index, 0) && mounted) {
          _feedback(t('已将「$name」设为首选', 'Made $name the preferred network'));
        }
      case _NetworkAction.forget:
        final ok = await m.networkInput(confirmUploadAction(
            context,
            t('移除此网络？', 'Forget this network?'),
            t('Clip 将不再自动连接「$name」。iPhone 的 Wi-Fi 设置不会改变。',
                'Clip will no longer use “$name”. Wi-Fi settings on your phone will stay the same.'),
            t('移除', 'Forget')));
        if (!ok ||
            !_available(m) ||
            id != m.device ||
            m.profiles.elementAtOrNull(index) != name) {
          return;
        }
        if (await m.changeNetworkOrder(index, null) && mounted) {
          _feedback(t('已从 Clip 移除「$name」', 'Removed $name from Clip'));
        }
    }
  }

  Widget _saved(WifiTransferController m, bool ready) {
    final t = context.clipText;
    final saved = m.profiles;
    final failures = m.status['failures'] as List? ?? const [];
    final selected = m.status['profile'];
    final full = saved.length == WifiRouterOnboarding.capacity;
    return ClipSettingsGroup(
        title: t('已保存的网络', 'Saved networks'),
        action: Text('${saved.length} / ${WifiRouterOnboarding.capacity}',
            style: const TextStyle(color: Memora.muted, fontSize: 14)),
        footer: full
            ? t('已存满 5 个网络，移除一个后可添加新网络。',
                'All five slots are used. Forget a network to add another.')
            : saved.length > 1
                ? t('Clip 按顺序尝试连接。拖动右侧手柄调整优先级。',
                    'Clip tries networks in order. Drag the handles to change priority.')
                : t('上传时自动连接，完成后断开以节省电量。',
                    'Clip connects for uploads and disconnects to save power.'),
        children: [
          ReorderableListView.builder(
              padding: EdgeInsets.zero,
              primary: false,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: saved.length,
              onReorderItem: (from, insert) {
                if (!ready ||
                    !_available(m) ||
                    !listEquals(saved, m.profiles)) {
                  return;
                }
                final to = WifiRouterOnboarding.moveDestination(
                    from, insert, saved.length);
                if (to != from) unawaited(m.changeNetworkOrder(from, to));
              },
              itemBuilder: (ctx, i) {
                final failure = failures.elementAtOrNull(i)?.toString() ?? '';
                final networkFailure = const {
                  'wrong_password',
                  'ap_not_found',
                  'dhcp_failed',
                  'wifi_failed',
                  'link_lost'
                }.contains(failure);
                final online = selected == i && m.status['wifi'] == true;
                final tested = selected == i && m.wifiReady;
                final joining =
                    selected == i && m.active && m.status['phase'] == 'joining';
                final state = joining
                    ? t('正在连接…', 'Connecting…')
                    : online
                        ? t('已连接', 'Connected')
                        : networkFailure
                            ? context.clipError(failure)
                            : tested
                                ? t('上次连接成功', 'Last connection successful')
                                : i == 0 && saved.length > 1
                                    ? t('首选网络', 'Preferred network')
                                    : m.openNetwork(i)
                                        ? t('开放网络', 'Open network')
                                        : 'WPA2';
                final color = joining
                    ? Memora.blue
                    : online
                        ? Memora.green
                        : networkFailure
                            ? const Color(0xffb23328)
                            : tested
                                ? Memora.green
                                : Memora.muted;
                return Material(
                    key: ValueKey(saved[i]),
                    color: Colors.white,
                    child: Column(children: [
                      if (i > 0) const Divider(indent: 52, height: .6),
                      Row(children: [
                        Expanded(
                            child: InkWell(
                                onTap: ready ? () => _manage(m, i) : null,
                                child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        17, 15, 4, 15),
                                    child: Row(children: [
                                      Icon(CupertinoIcons.wifi,
                                          size: 21,
                                          color: online
                                              ? Memora.green
                                              : Memora.ink),
                                      const SizedBox(width: 14),
                                      Expanded(
                                          child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                            Text(saved[i],
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontWeight: FontWeight.w600,
                                                    fontSize: 16,
                                                    color: Memora.ink)),
                                            const SizedBox(height: 4),
                                            Text(state,
                                                style: TextStyle(
                                                    fontSize: 13,
                                                    height: 1.28,
                                                    color: color)),
                                          ])),
                                      const SizedBox(width: 6),
                                      const Icon(CupertinoIcons.info_circle,
                                          color: Memora.blue, size: 21),
                                      const SizedBox(width: 10),
                                    ])))),
                        if (saved.length > 1)
                          ReorderableDragStartListener(
                              index: i,
                              enabled: ready,
                              child: Semantics(
                                  label: t('调整网络顺序', 'Reorder network'),
                                  child: const SizedBox(
                                      width: 46,
                                      height: 52,
                                      child: Icon(
                                          CupertinoIcons.line_horizontal_3,
                                          size: 20,
                                          color: Memora.muted))))
                        else
                          const SizedBox(width: 8),
                      ])
                    ]));
              }),
        ]);
  }

  Widget _nearby(WifiTransferController m, bool idle, bool ready) {
    final t = context.clipText;
    final previous = !idle &&
        m.status['wifi_idle'] == false &&
        m.status['wifi_edit'] == true;
    final seen = <String>{...m.profiles, ''};
    final byStrength = [...m.scans]
      ..sort((a, b) => b.rssiDbm.compareTo(a.rssiDbm));
    final nearby = byStrength.where((n) => seen.add(n.ssid)).toList();
    return ClipSettingsGroup(
        title: t('附近的网络', 'Nearby networks'),
        action: _scanning
            ? const Padding(
                padding: EdgeInsets.all(8), child: CupertinoActivityIndicator())
            : TextButton.icon(
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(44, 36)),
                onPressed:
                    idle || (previous && m.canEditWifi && !m.previousScan)
                        ? () => _scan(m, previous: previous)
                        : null,
                icon: Icon(
                    previous
                        ? CupertinoIcons.clock
                        : CupertinoIcons.arrow_clockwise,
                    size: 16),
                label: Text(previous
                    ? t('上次扫描', 'Last scan')
                    : m.scanned
                        ? t('重新扫描', 'Rescan')
                        : t('扫描', 'Scan'))),
        footer: m.supportsOpen
            ? t('Clip 支持 2.4 GHz 和 5 GHz 的 WPA2 个人网络及开放网络。需要网页认证的网络暂不支持。',
                'Clip supports WPA2 Personal and open Wi-Fi on 2.4 and 5 GHz. Web sign-in is unavailable.')
            : t('当前固件支持 WPA2 个人网络。开放网络需要 1.4.6 或更新版本。',
                'This firmware supports WPA2 Personal. Open networks need firmware 1.4.6 or later.'),
        children: [
          if (m.previousScan && nearby.isNotEmpty)
            UploadNote(t('以下为上次扫描结果，信号和可用性可能已变化。',
                'Last scan results. Signal and availability may have changed.')),
          if (nearby.isEmpty)
            Padding(
                padding:
                    const EdgeInsets.symmetric(vertical: 23, horizontal: 18),
                child: Column(children: [
                  const Icon(CupertinoIcons.wifi,
                      size: 28, color: Memora.muted),
                  const SizedBox(height: 9),
                  Text(
                      _scanning
                          ? previous
                              ? t('正在读取上次扫描结果…', 'Reading last scan…')
                              : t('Clip 正在扫描附近网络…', 'Clip is scanning…')
                          : m.previousScan
                              ? t('上次扫描没有可添加的网络，请在空闲时重新扫描。',
                                  'No saved scan results to add. Rescan when Clip is idle.')
                              : previous
                                  ? t('点「上次扫描」查看已发现的网络。',
                                      'Tap Last scan to see networks Clip found earlier.')
                                  : m.scanned
                                      ? t('未发现其他网络，请靠近路由器再试。',
                                          'No other networks found. Move Clip closer and try again.')
                                      : t('点「扫描」，查找 Clip 附近的 Wi-Fi。',
                                          'Tap Scan to find Wi-Fi near your Clip.'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 14, height: 1.4, color: Memora.muted)),
                ])),
          for (final network in nearby) _scanRow(m, network, ready),
        ]);
  }

  Widget _scanRow(WifiTransferController m, WifiNetwork net, bool ready) {
    final t = context.clipText;
    final supported =
        WifiRouterOnboarding.supported(net, allowOpen: m.supportsOpen);
    final strength = net.rssiDbm >= -60
        ? t('信号强', 'Strong')
        : net.rssiDbm >= -75
            ? t('信号良好', 'Good')
            : t('信号较弱', 'Weak');
    final security =
        net.security == 'open' ? t('开放网络', 'Open') : net.security.toUpperCase();
    return ClipSettingsRow(
        icon:
            net.needsPassword ? CupertinoIcons.lock : CupertinoIcons.lock_open,
        title: net.ssid,
        color: supported ? Memora.ink : Memora.muted,
        detail: supported
            ? '${net.band} GHz · $strength · $security'
            : t('暂不支持 $security', 'Unsupported · $security'),
        onTap: ready && supported
            ? () => _edit(m, name: net.ssid, security: net.security)
            : null);
  }

  @override
  Widget build(BuildContext context) {
    final m = ref.watch(wifiTransferControllerProvider(widget.deviceId));
    final t = context.clipText;
    final relay =
        m.status.containsKey('relaying') ? ref.watch(clipRelayProvider) : null;
    final idle = m.canManageWifi;
    final ready = m.canEditWifi && ClipSimulatorBridge.allowConfiguration;
    final body = RefreshIndicator(
        onRefresh: m.refresh,
        child: ListView(
            key: const PageStorageKey('clip-wifi-list'),
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
            children: [
              UploadGuard(m, networkOnly: true),
              if (m.canManage) ...[
                if (!ClipSimulatorBridge.allowConfiguration)
                  UploadNote(t('模拟器只能扫描和查看网络。',
                      'The simulator can only scan and view networks.')),
                if (m.probingWifi)
                  UploadNote(t('正在自动连接，仍可添加或测试其他网络。',
                      'Clip is reconnecting. You can add or test another network.'))
                else if (m.canEditWifi && !m.canManageWifi)
                  UploadNote(t('可以更改 Wi-Fi，下次联网时生效。录音机空闲后可扫描或测试网络。',
                      'Changes apply on the next connection. Scan or test networks when Clip is idle.'))
                else if (m.active || m.live['recording'] == true)
                  UploadNote(m.status['phase'] == 'joining' ||
                          m.status['phase'] == 'starting'
                      ? t('Clip 正在连接 Wi-Fi，蓝牙可能短暂断开。',
                          'Connecting to Wi-Fi. Bluetooth may briefly disconnect.')
                      : t('录音或上传期间无法更改 Wi-Fi。',
                          'Wait for recording or uploading to finish to edit Wi-Fi.')),
                if (m.profiles.isNotEmpty) _saved(m, ready),
                if (m.profiles.length < WifiRouterOnboarding.capacity)
                  _nearby(m, idle, ready)
                else
                  UploadNote(t('已保存 5 个网络。移除一个后即可添加附近的网络。',
                      'Clip has 5 saved networks. Forget one to add another nearby network.')),
                if (relay != null)
                  ClipSettingsGroup(
                    title: t('上传网络', 'Upload network'),
                    footer: m.supportsPhoneRelay
                        ? t('优先使用录音机的 Wi-Fi。未添加或连接失败时，通过蓝牙连接的这部 iPhone 转发，可能消耗蜂窝流量。',
                            'Without a saved or reachable Wi-Fi network, Clip uploads through this iPhone over Bluetooth. Cellular data may be used.')
                        : t('此固件需要先保存 Wi-Fi。连接失败时，通过蓝牙连接的这部 iPhone 转发，可能消耗蜂窝流量。',
                            'This firmware needs a saved Wi-Fi network first. If it cannot connect, this iPhone can relay uploads over Bluetooth. Cellular data may be used.'),
                    children: [
                      SwitchListTile.adaptive(
                        key: const ValueKey('clip-phone-relay'),
                        secondary: const Icon(CupertinoIcons.bluetooth,
                            color: Memora.blue),
                        title: Text(t('蓝牙兜底', 'Bluetooth fallback')),
                        subtitle: relay.active(widget.deviceId)
                            ? Text(t('正在通过本机上传', 'Uploading via this iPhone'))
                            : null,
                        value: relay.enabled(widget.deviceId),
                        onChanged: relay.ready(widget.deviceId) &&
                                ClipSimulatorBridge.allowConfiguration
                            ? (value) async {
                                final ok = await relay.setEnabled(
                                    widget.deviceId, value);
                                if (!ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                          content: Text(t('未能保存蓝牙兜底设置，请重试。',
                                              'Could not save Bluetooth fallback. Try again.'))));
                                }
                              }
                            : null,
                      ),
                    ],
                  ),
                if (!widget.setup &&
                    m.wifiReady &&
                    !m.active &&
                    m.profiles.length > 1)
                  UploadNote(t('连接测试结束后，Clip 会断开 Wi-Fi 以节省电量。',
                      'Clip turns off Wi-Fi after a test to save power.')),
              ],
            ]));
    if (widget.setup) return body;
    return Scaffold(
        backgroundColor: Memora.background,
        appBar: AppBar(title: Text(t('Wi-Fi 设置', 'Wi-Fi settings'))),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: body))));
  }
}
