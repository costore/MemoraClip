import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_localizations.dart';
import '../../device/data/clip_service.dart';
import '../../device/data/clip_registration.dart';
import '../../device/presentation/device_controller.dart';
import 'clip_service_page.dart';
import 'clip_chatgpt_page.dart';
import '../../device/presentation/upload_widgets.dart';

/// The local library and BLE controls are available with no cloud service.
class ClipAccountPage extends ConsumerWidget {
  const ClipAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.clipText;
    final l10n = AppLocalizations.of(context);
    final host = ref.watch(clipServiceProvider)?.clipAddress;
    final sync = ref.watch(clipRegistrationProvider);
    final beforePairing = ref.watch(devicesListProvider
        .select((devices) => devices.asData?.value.isEmpty == true));
    return Scaffold(
      appBar: AppBar(title: Text(t('设置', 'Settings'))),
      body: SafeArea(
          child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
        children: [
          UploadSection(t('通用', 'General'), [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(CupertinoIcons.globe),
              title: Text(l10n?.language ?? t('语言', 'Language')),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              onTap: () => context.push('/settings/language'),
            ),
            const Divider(height: 1),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(CupertinoIcons.hand_raised),
              title: Text(t('系统权限', 'Permissions')),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              onTap: () => context.push('/settings/permissions'),
            ),
          ]),
          UploadSection(t('服务器与安全', 'Server & security'), [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(CupertinoIcons.lock_shield),
              title: Text(t('服务属性', 'Service properties')),
              subtitle: Text(host ?? t('未设置', 'Not configured')),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) =>
                      ClipServicePage(beforePairing: beforePairing))),
            ),
            if (sync != null) ...[
              if (sync.syncing) const LinearProgressIndicator(),
              if (sync.registered + sync.waiting + sync.unknown > 0)
                UploadNote(t(
                    '已登记 ${sync.registered} 台 · 待连接 ${sync.unknown} 台 · 待处理 ${sync.waiting} 台',
                    '${sync.registered} registered · ${sync.unknown} awaiting connection · ${sync.waiting} need attention')),
              if (sync.issue case final String code) ...[
                UploadNote(context.clipError(code), error: true),
                TextButton(
                    onPressed: sync.syncing ? null : sync.refresh,
                    child: Text(t('重新登记', 'Retry registration'))),
              ],
            ],
            UploadNote(beforePairing
                ? t('可以先设置服务地址，再添加录音机。',
                    'You can choose a server before adding your first Clip.')
                : t('所有 Clip 共用此服务。切换后，App 会自动登记已添加的录音机。更换服务器时，请在「云端上传」中确认授权。',
                    'All Clips share this service. Saved Clips register automatically. Confirm access in Cloud uploads when moving to another server.')),
          ]),
          UploadSection(t('第三方连接', 'Connections'), [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(CupertinoIcons.qrcode_viewfinder),
              title: const Text('ChatGPT'),
              subtitle: Text(t(
                  '扫码授权，只读访问云端录音', 'Scan to share cloud recordings read-only')),
              trailing: const Icon(CupertinoIcons.chevron_forward, size: 18),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const ClipChatGPTPage())),
            ),
          ]),
        ],
      )),
    );
  }
}
