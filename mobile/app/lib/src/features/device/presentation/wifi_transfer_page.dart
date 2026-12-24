import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import '../../../app/theme/memora.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'clip_settings_widgets.dart';
import 'clip_upload_summary.dart';
import '../../../core/db/clip_account.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import '../data/clip_service.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';
import 'clip_relay_controller.dart';

/// Retains existing deep links. An old local recording ID can never request a
/// new device upload. Only a Clip-generated job index can be retried.
class WifiTransferPage extends ConsumerStatefulWidget {
  const WifiTransferPage(
      {super.key,
      required this.deviceId,
      this.sessionId,
      this.recordingId,
      this.setup = false});
  final bool setup;
  final String deviceId;
  final String? sessionId;
  final String? recordingId;

  @override
  ConsumerState<WifiTransferPage> createState() => _WifiTransferPageState();
}

class _WifiTransferPageState extends ConsumerState<WifiTransferPage> {
  final scroll = ScrollController();

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  ConfirmClip _forAction(String zh, String en) => () => mounted
      ? confirmClip(context, action: context.clipText(zh, en))
      : Future.value();

  Future<void> _offerRelay(WifiTransferController m) async {
    final id = widget.deviceId;
    final relay = ref.read(clipRelayProvider);
    if (relay == null || !relay.ready(id) || !relay.enabled(id)) return;
    await relay.refresh(remoteId: id, revalidate: true);
    if (mounted &&
        widget.deviceId == id &&
        widget.setup &&
        m.supportsPhoneRelay &&
        !m.wifiReady) {
      await m.refresh(silent: true);
    }
  }

  Future<void> _bind(WifiTransferController m, {required bool rotate}) async {
    final endpoint = m.target;
    if (endpoint == null) return;
    final host = endpoint.server;
    final udp = endpoint.port;
    final text = context.clipText;
    final note = rotate
        ? text('更换设备密钥。保留原服务器和待传队列。',
            'Rotate this device credential and keep the current server and queue.')
        : text(
            'Clip 会自动补传待传录音。默认开启边录边传，已授权的手机和 ChatGPT 可提前收听。使用蓝牙兜底时，请保持手机连接，可能会消耗蜂窝流量。云端校验后，Clip 会删除设备副本。',
            'Clip uploads pending recordings and defaults to live upload so linked phones and authorized ChatGPT connections can listen early. Bluetooth fallback requires a connected phone and may use cellular data. Clip deletes its copy after cloud verification.');
    final proceed = rotate && m.canRenew ||
        await confirmUploadAction(
            context,
            text('设置这台 Clip', 'Set up this Clip'),
            'Clip ${m.device}\n${endpoint.displayAddress}\nDTLS 1.2 · PSK · AES-128-CCM\n\n$note',
            ClipAccount.enabled
                ? text('确认并设置', 'Confirm setup')
                : text('继续', 'Continue'));
    if (!mounted || !proceed) return;
    final ok = await m.bind(
        host, udp, _forAction('设置这台 Clip', 'Set up this Clip'),
        rotate: rotate);
    if (mounted && ok) {
      unawaited(_offerRelay(m));
      if (scroll.hasClients) {
        unawaited(scroll.animateTo(0,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut));
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(rotate
              ? text('上传密钥已更新，待传录音已保留。',
                  'Upload key renewed. Pending recordings kept.')
              : text('设置已保存，Clip 将自动验证连接。',
                  'Settings saved. Clip will verify the connection.'))));
    }
  }

  Future<void> _diagnostics(WifiTransferController m) async {
    final stats = await m.readMetrics();
    if (!mounted || stats == null || !m.matchesAccount) return;
    final text = context.clipText;
    final finished = m.status['persisted'] == true &&
        m.status['phase'] == 'complete' &&
        (m.status['total'] as int? ?? 0) > 0 &&
        m.status['done'] == m.status['total'] &&
        stats['new_bytes'] <= (m.status['total'] as int);
    String milliseconds(String key) => '${stats[key]} ms';
    String speed(double? value) =>
        value == null ? '—' : '${value.toStringAsFixed(3)} Mbps';
    final rows = {
      if (m.status['joined'] == true)
        text('本轮入网', 'Wi-Fi join'): milliseconds('join_ms'),
      if (stats['band_mhz'] > 0)
        text('关联频段', 'Associated band'): stats['band_mhz'] == 2400
            ? '2.4 GHz'
            : '${stats['band_mhz'] ~/ 1000} GHz',
      if (stats['channel'] > 0) text('信道', 'Channel'): '${stats['channel']}',
      if (stats['rssi_dbm'] < 0)
        text('入网信号强度', 'RSSI at join'): '${stats['rssi_dbm']} dBm',
      if (m.status['verified'] == true && stats['handshake_ms'] > 0)
        text('最近一次 DTLS 握手', 'Last DTLS handshake'):
            milliseconds('handshake_ms'),
      text('载荷', 'Payload'): '${stats['payload']} B',
      text('最大发送窗口', 'Max send window'): '${stats['window']}',
      if (finished) ...{
        text('本次新增上传', 'New audio sent'): '${stats['new_bytes']} B',
        text('稳定有效吞吐', 'Stable goodput'): speed(stats.stableMbps),
        text('本条有效吞吐', 'Recording goodput'): speed(stats.recordingMbps),
        text('本条开始至首包', 'Recording start to first data'):
            milliseconds('first_ms'),
        text('稳定传输', 'Data to file receipt'): milliseconds('stable_ms'),
        text('尾包至确认', 'Last data to receipt'): milliseconds('last_ms'),
        text('本条开始至确认', 'Recording start to receipt'):
            milliseconds('elapsed_ms'),
        text('重传 / 总发送', 'Retransmitted / sent'):
            '${stats['retransmits']} / ${stats['sent']}',
        text('往返时间', 'RTT'):
            '${(stats['rtt_us'] / 1000).toStringAsFixed(1)} ms',
        if (stats['resumed'] > 0)
          text('断点已有', 'Already received'): '${stats['resumed']} B',
        text('读卡', 'SD reads'): milliseconds('read_ms'),
        if (stats['sd_kib_s'] > 0)
          text('读卡速率', 'SD read rate'): '${stats['sd_kib_s']} KiB/s',
        if (stats.values.containsKey('wait_ms'))
          text('等待确认', 'ACK wait'): milliseconds('wait_ms'),
        if (stats.values.containsKey('backpressure'))
          text('发送队列受限次数', 'Send backpressure events'):
              '${stats['backpressure']}',
        if (stats.values.containsKey('timeouts'))
          text('确认超时次数', 'ACK timeouts'): '${stats['timeouts']}',
        text('校验', 'Hashing'): milliseconds('hash_ms'),
        text('加密与发送', 'Encryption and sends'): milliseconds('send_ms'),
      },
      if (stats['crypto_peak'] != 0)
        text('加密内存峰值', 'Crypto peak'): '${stats['crypto_peak']} B',
      if (stats['stack_free'] != 0)
        text('线程栈余量', 'Worker stack free'): '${stats['stack_free']} B',
    };
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(text('Clip 诊断', 'Clip diagnostics')),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UploadNote(text('以下为 Clip 测量值。仅已确认落盘的新录音字节计入吞吐。',
                  'Measured by the Clip. Goodput counts only new audio bytes confirmed on disk.')),
              if (finished)
                UploadNote(text('同一连接连续上传时，仅第一条的耗时包含入网和握手。后续录音从上条处理完毕开始计时。',
                    'Only the first recording includes connection setup. Later timings start when the preceding upload ends.')),
              for (final item in rows.entries)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 8,
                        children: [
                          Text(item.key),
                          Text(item.value,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600)),
                        ])),
              if (!finished)
                UploadNote(text('本次操作没有录音落盘回执。',
                    'No recording receipt for this operation.')),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(text('关闭', 'Close'))),
        ],
      ),
    );
  }

  Future<void> _revoke(WifiTransferController m, {required bool local}) async {
    final text = context.clipText;
    final ok = await confirmUploadAction(
        context,
        local
            ? text('移除本机凭据', 'Remove local credential')
            : text('解除这部手机的关联', 'Unlink this phone'),
        local
            ? text('Clip 将停止上传，未上传的录音保留。请另行撤销服务器授权。',
                'Clip will stop uploading and keep pending recordings. Revoke server access separately.')
            : text('这部手机将失去录音访问权限。其他关联手机不受影响。如果这是最后一部手机，服务器将停止接收这台 Clip 的上传。',
                'This phone will lose recording access. Other linked phones keep access. Uploads stop if this is the last phone.'),
        local ? text('移除', 'Remove') : text('撤销', 'Revoke'));
    if (!mounted || !ok) return;
    final relay = ref.read(clipRelayProvider);
    final id = widget.deviceId;
    final removed = local
        ? await m.removeLocal(_forAction('移除设备凭据', 'Remove credentials'))
        : await m.revoke(_forAction('解除关联', 'Unlink phone'));
    if (removed || !m.hasLinkedUploader) relay?.withdraw(id);
  }

  String _retention(WifiTransferController m) => m.archiveCleanup
      ? context.clipText('服务器校验并保存整条录音后，Clip 自动删除本地副本。上传中断或未收到确认时会保留录音。',
          'Clip deletes its copy once the server verifies and stores the entire recording. Interrupted or unconfirmed uploads stay on Clip.')
      : context.clipText(
          '此版本会保留设备上的录音。', 'This firmware keeps the recordings on Clip.');

  Future<void> _retry(WifiTransferController m) async {
    final t = context.clipText;
    final cleanup = m.status['queued'] == 0 && m.cleanupCount > 0;
    final id = m.device;
    final scope = m.status['scope_id'];
    final count = m.status['count'];
    final title =
        cleanup ? t('重试清理', 'Retry cleanup') : t('重试上传', 'Retry upload');
    final ok = await confirmUploadAction(
        context,
        title,
        cleanup
            ? t('Clip 会再次核对云端回执，仅清理已保存且核对无误的副本。',
                'Clip will verify the receipt again and remove only matching copies.')
            : _retention(m),
        title);
    if (!mounted ||
        !ok ||
        m.busy ||
        m.active ||
        !m.canUpload ||
        m.device != id ||
        m.status['scope_id'] != scope ||
        m.status['count'] != count) {
      return;
    }
    await m.command(
        () => confirmClip(context, action: title), (c) => c.retryPending());
  }

  Future<void> _toggleLive(WifiTransferController model, bool enable) async {
    await model.requestLiveSwitch(
        enable,
        enable
            ? _forAction('开启边录边传', 'Start live uploads')
            : _forAction('关闭边录边传', 'Stop live uploads'), (target) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
        return Future.value(false);
      }
      final t = context.clipText;
      return confirmUploadAction(
          context,
          t('启用边录边传', 'Enable live upload'),
          t('联网后，Clip 会把正在录制的音频发往 ${target.displayAddress}，授权的手机和 ChatGPT 可提前收听。结束时会补齐缺失内容并校验。边录边传使用单声道，会增加耗电。固件 1.4.9 起，增强模式在上传时也会降噪。',
              'Clip sends audio to ${target.displayAddress} while recording. Linked phones and authorized ChatGPT connections can listen before you stop. Clip fills gaps and verifies the recording when it ends. Live upload uses mono audio and more power. With firmware 1.4.9 or later, Enhanced mode also reduces noise during live uploads.'),
          t('启用并验证设备', 'Enable and verify'));
    });
  }

  Widget _liveSwitch(WifiTransferController m) {
    final t = context.clipText;
    final accepted = m.cloudAllowsLive;
    final sending = accepted && m.cloudLive['streaming'] == true;
    final enabled = m.liveSwitchOn;
    final canChange = !m.liveSwitchBusy &&
        (enabled
            ? m.canDisableLive &&
                (accepted || ClipSimulatorBridge.allowConfiguration)
            : m.canCheckLive &&
                m.hasUploadPath &&
                ClipSimulatorBridge.allowConfiguration);
    final label = switch (true) {
      _ when m.checkingLive =>
        t('正在核对设备和云端状态…', 'Checking Clip and the server…'),
      _ when sending =>
        t('正在上传，可在录音列表中收听', 'Uploading now. Listen in Recordings.'),
      _ when m.liveError != null => context.clipError(m.liveError!),
      _ when !m.connected => t('蓝牙已断开', 'Bluetooth disconnected'),
      _ when !enabled && m.live['recording'] == true =>
        t('正在录音，结束后可开启', 'Stop recording before turning this on.'),
      _ when !enabled && m.probingWifi => t('正在连接 Wi-Fi，轻点开关重新检查',
          'Connecting to Wi-Fi. Tap the switch to check again.'),
      _ when !enabled && m.active =>
        t('正在上传，完成后可开启', 'Wait for the current upload to finish.'),
      _ when !enabled && m.pendingForClip =>
        t('上传密钥正在激活，轻点开关重新检查', 'Activating uploads. Tap to check again.'),
      _ when !enabled && m.serviceError != null =>
        context.clipError(m.serviceError!),
      _ when !m.serverActive => t('请先设置上传服务', 'Set up cloud uploads first.'),
      _ when m.serverGrant['live_supported'] != true =>
        t('当前服务器不支持边录边传', 'Live upload is unavailable on this server.'),
      _ when !m.automaticEnabled =>
        t('请先更新固件并完成设置', 'Update the firmware and complete setup first.'),
      _ when m.needsRelayUpdate => t('请升级到固件 1.4.10，以便不添加 Wi-Fi 也能开启',
          'Update to firmware 1.4.10 to turn this on without Wi-Fi.'),
      _ when !m.hasUploadPath => t('请先添加 Wi-Fi', 'Add a Wi-Fi network first.'),
      _ when !enabled && !m.canEnableLive =>
        t('状态尚未确认，轻点开关重新检查', 'Tap to check live upload status again.'),
      _ when m.liveEnabled && !accepted && m.serverActive => t(
          '云端接收已关闭，录音结束后自动上传',
          'Live reception is off. Recordings upload when you stop.'),
      _ when accepted && !m.liveEnabled =>
        t('设备上未开启，录音结束后自动上传', 'Off on Clip. Recordings upload when you stop.'),
      _ when enabled && m.live['recording'] == true =>
        t('等待云端接收', 'Waiting for the server'),
      _ when m.phoneOnly && enabled => t('保持蓝牙连接，通过这部 iPhone 边录边传',
          'Keep Clip connected to this iPhone for live uploads.'),
      _ when enabled => t('录音时即可收听，结束后自动补齐',
          'Listen during recording. Gaps sync when you stop.'),
      _ => t('关闭时，录音结束后自动上传', 'When off, recordings upload after you stop.'),
    };
    return SwitchListTile.adaptive(
        key: const ValueKey('clip-live-switch'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        secondary:
            const Icon(CupertinoIcons.waveform, color: Memora.ink, size: 22),
        title: Text(t('边录边传', 'Upload while recording'),
            style: const TextStyle(
                fontSize: 16, color: Memora.ink, fontWeight: FontWeight.w500)),
        subtitle: Text(label,
            style: const TextStyle(
                fontSize: 14, color: Memora.muted, height: 1.4)),
        value: enabled,
        onChanged: canChange ? (on) => _toggleLive(m, on) : null);
  }

  Widget _accessGate(WifiTransferController m) {
    final t = context.clipText;
    final checking = m.busy;
    final permission = m.serviceError == 'controller_required' ||
        m.serviceError == 'controller_denied';
    final host = ref.watch(clipServiceProvider)?.clipAddress ??
        m.management?.api.clipAddress;

    final body = SafeArea(
        child: Center(
            child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 20, 32, 60),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Icon(CupertinoIcons.cloud_upload, size: 76, color: Memora.ink),
          const SizedBox(height: 24),
          Text(
              checking
                  ? t('正在验证服务器', 'Checking the server')
                  : permission
                      ? t('暂时无法设置这台 Clip', 'Clip authorization unavailable')
                      : host == null
                          ? t('尚未设置服务器', 'Server not configured')
                          : t('暂时无法连接', 'Couldn’t connect'),
              style: const TextStyle(
                  fontSize: 26,
                  letterSpacing: -.7,
                  height: 1.2,
                  fontWeight: FontWeight.w700),
              textAlign: TextAlign.center),
          const SizedBox(height: 12),
          Text(
              t('Clip 优先使用 Wi-Fi 上传录音。离线时保存在设备上，联网后自动续传。',
                  'Clip prefers Wi-Fi. Recordings stay on Clip while offline and resume when connected.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 16, color: Memora.muted, height: 1.5)),
          if (m.automaticEnabled)
            UploadNote(
                t('自动上传已开启。手机离线后，Clip 仍可通过 Wi-Fi 上传录音。',
                    'Automatic upload is on. Clip can still upload over Wi-Fi while this phone is offline.'),
                error: true),
          const SizedBox(height: 38),
          if (m.error != null && m.error != 'cancelled')
            UploadNote(context.clipError(m.error!), error: true),
          if (m.serviceError != null && m.serviceError != 'login_required')
            UploadNote(context.clipError(m.serviceError!), error: true),
          if (checking)
            const Center(child: CircularProgressIndicator.adaptive())
          else ...[
            if (host != null)
              FilledButton(
                  onPressed: () => m.refresh(),
                  child: Text(t('重试', 'Try again'))),
            TextButton(
                onPressed: () => context.push('/settings'),
                child: Text(t('服务器设置', 'Server settings'))),
          ],
          if (host != null) ...[
            const SizedBox(height: 18),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Icon(CupertinoIcons.lock, size: 14, color: Memora.muted),
              const SizedBox(width: 5),
              Flexible(
                  child: Text(host,
                      style:
                          const TextStyle(fontSize: 13, color: Memora.muted))),
            ]),
          ],
        ]),
      ),
    )));
    if (widget.setup) return body;
    return Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
            backgroundColor: Colors.white,
            title: Text(t('云端上传', 'Cloud uploads'))),
        body: body);
  }

  String _recorded(String id) {
    if (!ClipAccount.enabled || !RegExp(r'^[0-9]{14}$').hasMatch(id)) return id;
    return '${id.substring(0, 4)}-${id.substring(4, 6)}-${id.substring(6, 8)}   '
        '${id.substring(8, 10)}:${id.substring(10, 12)}:${id.substring(12, 14)}';
  }

  String _date(dynamic value) {
    if (value is! int || value <= 0 || value > 0xffffffff) return '—';
    return DateTime.fromMillisecondsSinceEpoch(value * 1000)
        .toLocal()
        .toString()
        .substring(0, 16);
  }

  static String _bytes(dynamic n) =>
      n is int ? '${(n / 1000000).toStringAsFixed(2)} MB' : '—';

  Future<void> _linkPhone(WifiTransferController m) async {
    final relay = ref.read(clipRelayProvider);
    final id = widget.deviceId;
    final ok = await m.linkPhone(_forAction('关联这部手机', 'Link this phone'),
        viaPhone: relay != null && relay.ready(id) && relay.enabled(id)
            ? (target, device, challenge) =>
                relay.verifyLink(id, target, device, challenge)
            : null);
    if (mounted && ok) {
      unawaited(_offerRelay(m));
    }
  }

  Widget? _primary(WifiTransferController m) {
    final t = context.clipText;
    final ready = m.canManage &&
        !m.active &&
        !m.busy &&
        m.live['recording'] != true &&
        ClipSimulatorBridge.allowConfiguration;
    if (!m.canManage || m.active) return null;
    if (!m.loggedIn) {
      return OutlinedButton(
          onPressed: m.busy ? null : m.refresh,
          child: Text(t('重试', 'Try again')));
    }
    if (m.needsRelayUpdate || m.needsDnsUpdate) {
      return OutlinedButton(
          onPressed: ready
              ? () => context.push('/device/${widget.deviceId}/firmware')
              : null,
          child: Text(t('更新固件', 'Update firmware')));
    }
    if (m.canSyncName) {
      return FilledButton(
          onPressed: ready ? m.refresh : null,
          child: Text(t('同步服务地址', 'Sync server address')));
    }
    if (!m.hasUploadPath) return null;
    if (m.linkRequired) {
      return FilledButton(
          onPressed: ready && m.canLink ? () => _linkPhone(m) : null,
          child: Text(t('关联这部手机', 'Link this phone')));
    }
    if (m.pendingForClip && m.canRotate) {
      return FilledButton(
          onPressed: ready && m.canUpload ? m.verifyConnection : null,
          child: Text(t('验证连接并激活', 'Verify and activate')));
    }
    if (!m.canRotate || m.grantExpired || !m.serverActive) {
      return FilledButton(
          onPressed: ready ? () => _bind(m, rotate: m.canRotate) : null,
          child: Text(m.canRotate
              ? t('续期并保留队列', 'Renew and keep queue')
              : m.needsServiceSync
                  ? t('同步服务设置', 'Sync service settings')
                  : t('设置这台 Clip', 'Set up Clip')));
    }
    final failed = m.status['phase'] == 'failed';
    final queued = m.status['queued'] as int? ?? 0;
    if (failed && m.canUpload && (queued > 0 || m.cleanupCount > 0)) {
      return OutlinedButton(
          onPressed: ready ? () => _retry(m) : null,
          child: Text(queued > 0
              ? t('重试上传', 'Retry upload')
              : t('重试清理', 'Retry cleanup')));
    }
    if (m.needsServerCheck || failed || widget.setup && !m.setupReady) {
      return OutlinedButton(
          onPressed: ready && m.canUpload ? m.verifyConnection : null,
          child: Text(t('测试连接', 'Test connection')));
    }
    return null;
  }

  Widget _service(WifiTransferController m) {
    final t = context.clipText;
    final ready = m.canManage &&
        !m.active &&
        !m.busy &&
        m.live['recording'] != true &&
        ClipSimulatorBridge.allowConfiguration;
    final address = m.management?.api.clipAddress;
    final verified = m.canRotate && m.status['verified'] == true;
    final active = m.serverActive && m.status['authorized'] == true;
    final phones = m.serverGrant['phone_count'] as int? ?? 0;
    final grantLabel = switch (true) {
      _ when m.linkRequired => t('待关联', 'Link phone'),
      _ when m.needsServiceSync => t('待同步', 'Sync required'),
      _ when m.pendingForClip => t('待激活', 'Pending'),
      _ when active => t('已验证', 'Active'),
      _ when !m.loggedIn => t('未连接', 'Offline'),
      _ when m.grantExpired => t('授权已过期', 'Expired'),
      _ when m.needsServerCheck => t('待验证', 'Check pending'),
      _ => t('待设置', 'Set up'),
    };
    final advanced = <Widget>[
      if (address != null)
        ClipSettingsRow(
            title: t('服务地址', 'Server'),
            detail: 'TLS · $address',
            onTap: ClipAccount.enabled && !m.busy
                ? () => context.push('/settings')
                : null),
      if (m.target != null)
        ClipSettingsRow(
            title: t('上传地址', 'Upload destination'),
            detail: 'DTLS · ${m.target!.displayAddress}'),
      if (m.matchesAccount) ...[
        ClipSettingsRow(
            title: t('安全连接', 'Secure connection'),
            value: verified ? t('已验证', 'Verified') : t('待验证', 'Not verified')),
        ClipSettingsRow(
            title: t('授权有效期', 'Upload access expires'),
            detail: _date(m.status['expires'])),
      ],
      if (phones > 0)
        ClipSettingsRow(
            title: t('已关联手机', 'Linked phones'),
            value: '$phones / 5',
            onTap: () =>
                context.push('/device/${widget.deviceId}/linked-phones')),
      if (m.status['protection'] == 'software')
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 17),
            child: UploadNote(t('此测试设备使用软件密钥存储。',
                'This test device uses software key storage.'))),
      if (m.canUpload && !m.pendingForClip && !m.needsServerCheck && !m.active)
        ClipSettingsRow(
            icon: CupertinoIcons.arrow_clockwise,
            title: t('测试连接', 'Test connection'),
            color: Memora.blue,
            disclosure: false,
            onTap: ready ? m.verifyConnection : null),
      if (m.matchesAccount && m.status['joined'] == true && !m.active)
        ClipSettingsRow(
            icon: CupertinoIcons.speedometer,
            title: t('连接与速度详情', 'Connection and speed details'),
            onTap: m.busy ? null : () => _diagnostics(m)),
      if (!m.linkRequired &&
          m.canRotate &&
          !m.pendingForClip &&
          !m.grantExpired &&
          m.serverActive)
        ClipSettingsRow(
            icon: CupertinoIcons.shield,
            title: t('续签上传密钥', 'Renew DTLS key and keep queue'),
            onTap: ready ? () => _bind(m, rotate: true) : null),
      if (m.loggedIn && phones > 0)
        ClipSettingsRow(
            title: t('解除这部手机的关联', 'Unlink this phone'),
            color: Memora.recording,
            disclosure: false,
            onTap: m.busy ? null : () => _revoke(m, local: false)),
      if (m.status['provisioned'] == true && !m.linkRequired && phones <= 1)
        ClipSettingsRow(
            title: t('从 Clip 移除凭据', 'Remove credential from Clip'),
            color: Memora.recording,
            disclosure: false,
            onTap: ready ? () => _revoke(m, local: true) : null),
    ];
    return ClipSettingsGroup(dividerInset: 17, children: [
      if (ClipAccount.enabled)
        ExpansionTile(
          key: const ValueKey('clip-server-settings'),
          tilePadding: const EdgeInsets.fromLTRB(17, 4, 14, 4),
          shape: const Border(),
          collapsedShape: const Border(),
          iconColor: Memora.muted,
          collapsedIconColor: Memora.muted,
          leading:
              const Icon(CupertinoIcons.shield, size: 22, color: Memora.ink),
          title: Text(t('服务器与安全', 'Server and security'),
              style: const TextStyle(
                  color: Memora.ink,
                  fontSize: 16,
                  fontWeight: FontWeight.w500)),
          subtitle: Text(grantLabel,
              style: TextStyle(
                  color: active ? Memora.green : Memora.muted, fontSize: 13)),
          children: [
            for (final row in advanced) ...[
              const Divider(height: .6, indent: 17),
              row
            ],
          ],
        )
      else ...[
        ClipSettingsRow(title: t('上传服务', 'Upload service'), value: grantLabel),
        ...advanced,
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final m = ref.watch(wifiTransferControllerProvider(widget.deviceId));
    final t = context.clipText;
    final ios = ClipAccount.enabled;
    if (ios && !m.unsupported && !m.hasLinkedUploader && !m.loggedIn) {
      return _accessGate(m);
    }
    final activeLive = m.supportsLive || m.cloudAllowsLive;
    final archive = m.archiveCleanup;
    final body = RefreshIndicator(
        onRefresh: m.refresh,
        child: ListView(
            controller: scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
            children: [
              UploadGuard(m),
              if (!m.unsupported && (m.canManage || !m.connected))
                ClipUploadSummary(m, setup: widget.setup, action: _primary(m)),
              if (!ClipSimulatorBridge.allowConfiguration)
                UploadNote(t('模拟器只允许查看，暂时无法更改上传设置。',
                    'Read-only simulator. Upload settings cannot be changed.')),
              if (widget.setup && m.management != null) ...[
                ClipSettingsGroup(children: [
                  ClipSettingsRow(
                      icon: CupertinoIcons.lock,
                      title: t('上传服务器', 'Upload server'),
                      detail: m.management!.api.clipAddress,
                      onTap: m.busy ? null : () => context.push('/settings')),
                ]),
                if (archive) UploadNote(_retention(m)),
              ] else ...[
                if (activeLive)
                  ClipSettingsGroup(
                    title: t('上传设置', 'Upload settings'),
                    children: [_liveSwitch(m)],
                  ),
                if (!m.unsupported) _service(m),
                if (!ios && m.loggedIn && m.history.isNotEmpty)
                  UploadSection(t('服务器回执', 'Server receipts'), [
                    for (final rec in m.history.where((r) => r['live'] != true))
                      ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(_recorded(rec['session'] as String)),
                          subtitle: Text(
                              '${_date(rec['committed_at'])} · ${_bytes(rec['audio_bytes'])}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _receipts(m, rec)),
                    if (m.hasMoreHistory)
                      TextButton(
                          onPressed: m.busy ? null : m.moreHistory,
                          child: Text(t('更早的回执', 'Earlier receipts'))),
                  ]),
              ],
            ]));
    if (widget.setup) return body;
    return Scaffold(
        backgroundColor: Memora.background,
        appBar: AppBar(title: Text(t('云端上传', 'Cloud uploads')), actions: [
          IconButton(
              tooltip: t('刷新状态', 'Refresh'),
              onPressed: m.busy ? null : m.refresh,
              icon: const Icon(CupertinoIcons.arrow_clockwise, size: 21)),
        ]),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: body))));
  }

  Future<void> _receipts(WifiTransferController model, UploadInfo rec) async {
    final api = model.management!;
    final id = model.device!;
    final sid = rec['session'] as String;
    final count = (rec['files'] as int) + 1 + (rec['marks'] == true ? 1 : 0);
    var start = 0;
    var fetch = api.receipts(id, sid);
    await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (ctx) => StatefulBuilder(
              builder: (ctx, update) => FractionallySizedBox(
                  heightFactor: .75,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('$sid  ·  SHA-256',
                              style: Theme.of(ctx).textTheme.titleMedium),
                          const SizedBox(height: 12),
                          Expanded(
                              child: FutureBuilder<List<UploadInfo>>(
                                  future: fetch,
                                  builder: (ctx, result) {
                                    if (result.hasError) {
                                      return UploadNote(
                                          ctx.clipError(
                                              WifiTransferController.failure(
                                                  result.error!)),
                                          error: true);
                                    }
                                    if (!result.hasData) {
                                      return const Center(
                                          child: CircularProgressIndicator());
                                    }
                                    return ListView(children: [
                                      for (final item in result.data!)
                                        ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          title: Text(
                                              '${item['file']}  ·  ${item['bytes']} B'),
                                          subtitle: SelectableText(
                                              item['sha256'] as String,
                                              style: const TextStyle(
                                                  fontSize: 12)),
                                        ),
                                    ]);
                                  })),
                          Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                TextButton(
                                    onPressed: start == 0
                                        ? null
                                        : () => update(() {
                                              start -= 64;
                                              fetch = api.receipts(id, sid,
                                                  start: start);
                                            }),
                                    child:
                                        Text(ctx.clipText('上一页', 'Previous'))),
                                TextButton(
                                    onPressed: start + 64 >= count
                                        ? null
                                        : () => update(() {
                                              start += 64;
                                              fetch = api.receipts(id, sid,
                                                  start: start);
                                            }),
                                    child: Text(ctx.clipText('下一页', 'Next'))),
                              ]),
                        ]),
                  )),
            ));
  }
}
