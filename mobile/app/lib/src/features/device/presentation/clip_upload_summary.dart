import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../../../app/theme/memora.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';

/// A successful firmware operation can be a network test, a catalog scan,
/// a grant check or a completed recording. Only a receipt proves an upload.
class ClipUploadSummary extends StatelessWidget {
  const ClipUploadSummary(this.model,
      {super.key, this.action, this.setup = false});
  final WifiTransferController model;
  final Widget? action;
  final bool setup;

  @override
  Widget build(BuildContext context) {
    final m = model;
    final t = context.clipText;
    final s = m.status;
    final phase = s['phase'];
    final same = m.matchesAccount;
    final count = same ? s['queued'] as int? ?? 0 : 0;
    final reason = s['reason'] as String? ?? '';
    final total = s['total'];
    final progress = m.uploadProgress;
    final acknowledged = progress?.livePercent;
    final receipt = same &&
        phase == 'complete' &&
        s['persisted'] == true &&
        total is int &&
        total > 0 &&
        s['done'] == total;
    final pending = count == 1
        ? t('1 条录音待上传', '1 recording pending')
        : t('$count 条录音待上传', '$count recordings pending');
    final networkError = const {
      'wifi_failed',
      'link_lost',
      'ap_not_found',
      'wrong_password',
      'dhcp_failed'
    }.contains(reason);
    final verified =
        m.serverActive && s['verified'] == true && s['authorized'] == true;
    final (title, detail, icon, tint) = switch (true) {
      _ when !m.connected => (
          t('请连接 Clip', 'Connect your Clip'),
          t('连接后可查看上传状态。', 'Reconnect to check upload status.'),
          CupertinoIcons.bluetooth,
          Memora.muted
        ),
      _ when !m.loggedIn => (
          t('暂时无法连接服务器', 'Server unavailable'),
          m.automaticEnabled && m.profiles.isNotEmpty
              ? t('自动上传已开启。手机离线时，Clip 仍可独立上传。',
                  'Automatic upload is on. Clip can upload while your phone is offline.')
              : t('请检查手机网络和服务器地址。',
                  'Check your phone connection and server address.'),
          CupertinoIcons.cloud,
          Memora.muted
        ),
      _ when m.needsDnsUpdate => (
          t('请更新录音机固件', 'Update Clip firmware'),
          context.clipError('dns_update_required'),
          CupertinoIcons.arrow_down_circle,
          Memora.blue
        ),
      _ when m.canSyncName => (
          t('服务地址待同步', 'Server address pending'),
          t('Clip 空闲后会自动同步新域名，待传录音会保留。',
              'Clip will apply the new hostname when idle and keep pending recordings.'),
          CupertinoIcons.globe,
          Memora.blue
        ),
      _ when m.needsRelayUpdate => (
          t('未添加 Wi-Fi', 'No Wi-Fi network saved'),
          t('升级到固件 1.4.10 即可通过蓝牙使用手机网络，也可以在「Wi-Fi 设置」中添加网络。',
              'Update to firmware 1.4.10 to upload through this phone over Bluetooth, or add a Wi-Fi network.'),
          CupertinoIcons.bluetooth,
          Memora.blue
        ),
      _ when !m.hasUploadPath => (
          t('需要设置网络', 'Set up a network'),
          t('请先在「Wi-Fi 设置」中为 Clip 添加网络。',
              'Add a network in Wi-Fi settings first.'),
          CupertinoIcons.wifi,
          Memora.blue
        ),
      _ when m.linkRequired => (
          t('关联这部手机', 'Link this phone'),
          t('输入录音机显示的确认码，即可访问这台 Clip 的云端录音。',
              'Use the code on Clip to access its cloud recordings.'),
          CupertinoIcons.link,
          Memora.blue
        ),
      _ when m.needsServiceSync => (
          t('确认上传到新服务器', 'Confirm new server'),
          t('确认后，待传录音和新录音都会上传到新服务器。',
              'Confirm to send pending and future recordings to the new server.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _ when m.grantExpired => (
          t('上传授权已过期', 'Upload access expired'),
          t('续期后，Clip 会继续上传待传录音。', 'Renew access to resume pending uploads.'),
          CupertinoIcons.clock,
          Memora.muted
        ),
      _ when !m.canRotate => (
          t('开启云端上传', 'Set up cloud uploads'),
          m.phoneOnly
              ? t('Clip 将通过蓝牙使用这部 iPhone 的网络。请保持连接，可能会消耗蜂窝流量。',
                  'Clip will upload through this iPhone over Bluetooth. Stay connected. Cellular data may be used.')
              : t('默认开启边录边传，离线时的录音会在联网后自动补传。',
                  'Live upload is on by default. Offline recordings sync automatically when connected.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _ when progress?.awaitingReceipt == true => (
          t('等待云端确认', 'Waiting for confirmation'),
          t('音频已传完。收到云端保存确认后，Clip 会清理设备上的副本。',
              'Audio transfer is complete. Clip keeps its copy until the server confirms the recording is saved.'),
          CupertinoIcons.checkmark_shield,
          Memora.blue
        ),
      _ when acknowledged != null => (
          t('正在补齐录音', 'Finishing live upload'),
          progress?.done == 0
              ? t('录制时已收到 $acknowledged% 的音频。正在查找缺失的部分。',
                  'The server received $acknowledged% during recording. Checking for gaps.')
              : s['relaying'] == true
                  ? t('正通过手机补传缺失的音频，请保持蓝牙连接。进度按整条录音计算。',
                      'Keep Bluetooth connected while this phone fills gaps. Progress covers the whole recording.')
                  : t('只补传缺失的音频。进度包含录制时已上传的部分。',
                      'Only missing audio is sent. Progress includes audio already on the server.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _ when m.active => (
          switch (phase) {
            'indexing' => t('正在检查待传录音', 'Checking recordings'),
            'joining' => t('正在连接网络', 'Connecting to network'),
            'handshake' => t('正在验证服务器', 'Verifying server'),
            'authorizing' => t('正在验证上传权限', 'Checking upload access'),
            'sending' => t('正在上传录音', 'Uploading recording'),
            'streaming' => t('正在边录边传', 'Uploading live audio'),
            'cleaning' => t('正在清理设备副本', 'Removing saved copy'),
            'committing' => t('等待云端确认', 'Waiting for confirmation'),
            'listing' => t('正在读取录音信息', 'Reading recording details'),
            _ => t('正在准备连接', 'Preparing connection'),
          },
          m.status['relaying'] == true
              ? t('正在通过本机转发，请保持蓝牙连接。',
                  'Uploading through this phone. Keep Bluetooth connected.')
              : phase == 'cleaning'
                  ? t('云端已保存，Clip 正在核对本地文件。',
                      'Saved in the cloud. Clip is checking its copy.')
                  : count > 0
                      ? pending
                      : t('Clip 正在上传。', 'Clip is uploading.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _
          when m.phoneOnly &&
              s['relay_ready'] != true &&
              (reason.isEmpty || reason == 'no_profile' || networkError) =>
        (
          t('等待手机转发', 'Waiting for this iPhone'),
          t('请保持蓝牙连接并开启「Wi-Fi 设置」中的蓝牙兜底。录音会保留在 Clip 上。',
              'Stay connected and enable Bluetooth fallback in Wi-Fi settings. Recordings stay on Clip.'),
          CupertinoIcons.bluetooth,
          Memora.blue
        ),
      _ when phase == 'failed' || phase == 'paused' || reason.isNotEmpty => (
          networkError
              ? t('网络连接失败', 'Network unavailable')
              : phase == 'paused'
                  ? t('上传已暂停', 'Uploads paused')
                  : m.cleanupCount > 0 && count == 0
                      ? t('设备副本待清理', 'Cleanup pending')
                      : count > 0
                          ? t('录音未上传完成', 'Upload interrupted')
                          : t('连接未通过验证', 'Connection not verified'),
          [
            if (count > 0) pending,
            if (reason.isNotEmpty) context.clipError(reason),
            if (networkError) t('请在「Wi-Fi 设置」中检查网络。', 'Check Wi-Fi settings.'),
            if (reason.isEmpty)
              t('未上传的录音会保留在 Clip 上。', 'Pending recordings stay on Clip.')
          ].join('  '),
          phase == 'paused'
              ? CupertinoIcons.pause_circle
              : CupertinoIcons.exclamationmark_circle,
          phase == 'paused' ? Memora.muted : const Color(0xffaf4c13)
        ),
      _ when m.pendingForClip => (
          t('等待激活上传', 'Waiting for activation'),
          t('Clip 会自动验证连接。也可以在 1 小时内手动验证。',
              'Clip verifies automatically. You can also verify within an hour.'),
          CupertinoIcons.clock,
          Memora.blue
        ),
      _ when !m.serverActive => (
          t('需要上传授权', 'Upload access required'),
          t('请重新设置这台 Clip 的上传权限。', 'Set up upload access for this Clip.'),
          CupertinoIcons.lock,
          Memora.muted
        ),
      _ when setup && m.setupReady => (
          t('云端上传已就绪', 'Cloud uploads ready'),
          m.relayVerified
              ? t('已通过这部 iPhone 连接上传服务。请保持蓝牙连接。',
                  'Uploads verified through this iPhone. Keep Bluetooth connected.')
              : t('Clip 已连接网络，服务器已确认上传权限。',
                  'The network and upload access are verified.'),
          CupertinoIcons.checkmark_circle_fill,
          Memora.green
        ),
      _ when count > 0 => (
          pending,
          m.phoneOnly
              ? t('蓝牙重连后会通过这部 iPhone 自动补传。',
                  'Uploads resume when Clip reconnects to this iPhone.')
              : t('连上网络后会自动补传，无需手机在旁。',
                  'Clip will upload when online, even without your phone.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _ when m.cleanupCount > 0 => (
          t('录音已保存到云端', 'Saved to the cloud'),
          t('还有 ${m.cleanupCount} 条设备副本待清理。',
              '${m.cleanupCount} local copies await cleanup.'),
          CupertinoIcons.checkmark_circle_fill,
          Memora.green
        ),
      _ when receipt => (
          t('录音已上传', 'Recording uploaded'),
          t('云端已确认保存，暂无待传录音。', 'Saved in the cloud. No pending recordings.'),
          CupertinoIcons.checkmark_circle_fill,
          Memora.green
        ),
      _
          when phase == 'complete' &&
              (m.wifiReady || m.relayVerified) &&
              verified =>
        (
          t('连接验证通过', 'Connection verified'),
          t('上传服务可用，暂无待传录音。',
              'Cloud uploads are ready. No pending recordings.'),
          CupertinoIcons.checkmark_shield_fill,
          Memora.green
        ),
      _ when m.needsServerCheck || setup && !m.setupReady => (
          t('等待设备验证', 'Waiting for Clip'),
          t('已获得授权，连接服务器后即可上传。',
              'Access granted. Clip still needs to verify its connection.'),
          CupertinoIcons.cloud_upload,
          Memora.blue
        ),
      _ => (
          t('自动上传已开启', 'Automatic uploads on'),
          t('暂无待传录音', 'No pending recordings'),
          CupertinoIcons.cloud_fill,
          Memora.green
        ),
    };
    return Padding(
        padding: const EdgeInsets.fromLTRB(4, 9, 4, 26),
        child: Column(children: [
          ExcludeSemantics(
              child: Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: tint.withValues(alpha: .09)),
                  child: Icon(icon, size: 36, color: tint))),
          const SizedBox(height: 14),
          Semantics(
              header: true,
              liveRegion: true,
              child: Text(title,
                  key: const ValueKey('clip-upload-state'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                      color: Memora.ink,
                      letterSpacing: -.5,
                      height: 1.25))),
          const SizedBox(height: 7),
          Text(detail,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Memora.muted, fontSize: 14, height: 1.45)),
          if (progress != null && progress.showProgress) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
                value: progress.fraction,
                minHeight: 6,
                borderRadius: BorderRadius.circular(6),
                color: Memora.blue,
                backgroundColor: Memora.rule),
            const SizedBox(height: 8),
            Text(
                '${progress.percent}%   ·   ${(progress.done / 1000000).toStringAsFixed(2)} / ${(progress.total / 1000000).toStringAsFixed(2)} MB',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: Memora.muted)),
          ],
          if (action != null) ...[
            const SizedBox(height: 18),
            SizedBox(width: double.infinity, child: action)
          ],
        ]));
  }
}
