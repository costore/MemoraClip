import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/memora.dart';
import '../../../core/platform/clip_simulator_bridge.dart';
import 'wifi_transfer_controller.dart';

part 'clip_code_sheet.dart';

extension UploadCopy on BuildContext {
  String clipText(String zh, String en) =>
      Localizations.localeOf(this).languageCode == 'zh' ? zh : en;

  String clipError(String code) {
    final (zh, en) = switch (code) {
      'live_denied' => (
          '云端已停止接收实时音频。',
          'Live access is disabled on the server.'
        ),
      'live_unconfirmed' => (
          '实时上传状态未确认，请刷新并检查设备和服务器开关。',
          'Live status unconfirmed. Refresh and check both settings.'
        ),
      'authorization_expired' => (
          '授权已过期，请重新授权。',
          'Grant expired. Renew authorization.'
        ),
      'authorization_required' => (
          '请先授权这台 Clip。',
          'Authorize this Clip first.'
        ),
      'authorization_denied' || 'access_denied' => (
          '授权已被拒绝或撤销。',
          'Authorization denied or revoked.'
        ),
      'device_limit' => (
          '服务器已达到设备上限。请先撤销一台不用的 Clip 的上传授权。',
          'The server is at its device limit. Revoke upload access for an unused Clip first.'
        ),
      'controller_required' || 'controller_denied' => (
          '请连接录音机，在「云端上传」中关联这部手机。',
          'Connect this Clip and link this phone in Cloud uploads.'
        ),
      'phone_limit' => (
          '这台录音机已关联 5 部手机。请先在其中一部手机上解除关联。',
          'This Clip already has five phones. Unlink one before adding another.'
        ),
      'verification_pending' || 'link_timeout' => (
          '未收到录音机的连接验证。请检查 Wi-Fi 后重试。',
          'No verification from the recorder. Check Wi-Fi and try again.'
        ),
      'shared_credential' => (
          '其他手机仍在使用这台录音机。请只解除本机关联。',
          'Other phones still use this Clip. Unlink only this phone.'
        ),
      'login_required' => ('请登录上传服务。', 'Sign in to the upload service.'),
      'login_cancelled' => (
          '登录中止，未更改设备授权。',
          'Sign-in stopped. Device grant unchanged.'
        ),
      'wrong_issuer' || 'bad_callback' || 'callback_replayed' => (
          '授权方或回调校验失败。',
          'Issuer or callback validation failed.'
        ),
      'untrusted_target' => (
          '地址、端口或信任配置与服务器不符。',
          'Address, port or trust differs from the registered server.'
        ),
      'scope_changed' => (
          '授权范围已变化，请刷新后重试。',
          'Grant changed. Refresh and retry.'
        ),
      'tls_failed' => ('TLS 证书验证失败。', 'TLS certificate verification failed.'),
      'dns_update_required' => (
          '请先将录音机升级到 1.4.12 或更高版本，再使用自定义域名上传。',
          'Update Clip to firmware 1.4.12 or later to upload to a custom domain.'
        ),
      'network_failed' || 'service_error' => (
          '无法访问 TLS 管理服务。',
          'TLS management service unavailable.'
        ),
      'keychain_failed' => ('解锁手机后再试。', 'Unlock the phone and retry.'),
      'server_identity' => ('DTLS 身份验证失败。', 'DTLS authentication failed.'),
      'server_unreachable' => (
          '未收到可信 DTLS 响应，请检查地址、UDP 端口及凭据。',
          'No verified DTLS reply. Check address, UDP port and grant.'
        ),
      'open_unsupported' => (
          '请先升级到固件 1.4.6，再添加开放网络。',
          'Update Clip to 1.4.6 to add an open network.'
        ),
      'unsupported_network' => (
          'Clip 不支持该网络的安全类型。',
          'Clip does not support this network security type.'
        ),
      'wrong_password' => ('Wi-Fi 密码不正确。', 'Incorrect Wi-Fi password.'),
      'ap_not_found' => ('未发现该热点。', 'Network not found.'),
      'relay_unavailable' => (
          '请保持蓝牙连接，开启蓝牙兜底，并确认手机可以上网。',
          'Stay connected over Bluetooth, enable fallback and check the phone’s internet connection.'
        ),
      'no_profile' => ('请先添加 Wi-Fi 热点。', 'Add a Wi-Fi network first.'),
      'dhcp_failed' => ('已关联热点，未取得 DHCP 地址。', 'Joined Wi-Fi but DHCP failed.'),
      'wifi_failed' || 'link_lost' => (
          'Wi-Fi 连接失败或中断。',
          'Wi-Fi unavailable or disconnected.'
        ),
      'control_denied' || 'control_timeout' => (
          '验证码错误或已失效，请重新确认。',
          'Confirmation incorrect or expired. Try again.'
        ),
      'invalid_parameter' => (
          '请检查名称和密码长度。',
          'Check network name and password length.'
        ),
      'profiles_full' => (
          '已保存 5 个热点，请先删除一个。',
          'Five networks saved. Remove one first.'
        ),
      'storage_error' || 'storage_full' || 'queue_full' => (
          '存储不可用，请检查空间和存储卡。',
          'Check available storage and the SD card.'
        ),
      'file_changed' => (
          '本地文件已变化，已停止上传。',
          'Local file changed. Upload stopped.'
        ),
      'cleanup_pending' => (
          '云端已保存，设备清理未完成。',
          'Saved in the cloud. Cleanup on Clip is pending.'
        ),
      'commit_failed' => (
          '未收到落盘确认，原件保留。',
          'No durable receipt. Original retained.'
        ),
      'paused' => ('已暂停，进度保留。', 'Paused. Progress retained.'),
      'low_battery' => ('电量过低，请先充电。', 'Low battery. Charge before retrying.'),
      'busy' => (
          '设备忙，请等待录音、上传或升级结束。',
          'Wait for recording, upload or update to finish.'
        ),
      'try_later' => ('请稍后重试。', 'Please try again shortly.'),
      'link_changed' => (
          '蓝牙连接已变化，请刷新状态。',
          'Bluetooth link changed. Refresh status.'
        ),
      'no_pending_job' => ('没有可重试的任务。', 'No pending upload.'),
      'cancelled' || '' => ('', ''),
      _ => (
          '操作未完成，请检查连接并重试。',
          'Could not complete request. Check the connection and retry.'
        ),
    };
    return clipText(zh, en);
  }
}

class UploadSection extends StatelessWidget {
  const UploadSection(this.title, this.children, {super.key, this.action});
  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary))),
            if (action != null) action!,
          ]),
          const SizedBox(height: 9),
          Material(
            color: AppColors.surface,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children)),
          ),
        ]),
      );
}

class UploadNote extends StatelessWidget {
  const UploadNote(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => text.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(text,
              style: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: error
                      ? const Color(0xFFAC3527)
                      : AppColors.textSecondary)));
}

class UploadGuard extends StatelessWidget {
  const UploadGuard(this.model, {super.key, this.networkOnly = false});
  final bool networkOnly;
  final WifiTransferController model;
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (model.showingProgress) const LinearProgressIndicator(minHeight: 2),
        if (!model.connected && !model.busy)
          UploadNote(networkOnly
              ? context.clipText(
                  '连接 Clip 后即可管理网络。', 'Connect Clip to manage Wi-Fi.')
              : context.clipText('请重新连接 Clip。已启用的自动上传无需手机在场。',
                  'Reconnect Clip for controls. Enabled auto-uploads continue without the phone.')),
        if (model.unsupported) ...[
          UploadNote(context.clipText('此版本不支持安全上传，请先安装签名固件。',
              'This version needs a signed firmware update for secure uploads.')),
          FilledButton(
              onPressed: () =>
                  context.push('/device/${model.remoteId}/firmware'),
              child: Text(context.clipText('升级固件', 'Update firmware'))),
          const SizedBox(height: 16),
        ],
        for (final code in {if (!networkOnly) model.serviceError, model.error})
          if (code != null) UploadNote(context.clipError(code), error: true),
      ]);
}

Future<bool> confirmUploadAction(
        BuildContext context, String title, String note, String action) async =>
    await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(title),
              content: Text(note),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(context.clipText('取消', 'Cancel'))),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(action)),
              ],
            )) ??
    false;
