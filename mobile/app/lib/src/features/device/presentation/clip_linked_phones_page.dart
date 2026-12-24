import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/memora.dart';
import 'clip_settings_widgets.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';

class ClipLinkedPhonesPage extends ConsumerWidget {
  const ClipLinkedPhonesPage({super.key, required this.deviceId});

  final String deviceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(wifiTransferControllerProvider(deviceId));
    final phones = m.linkedPhones;
    final t = context.clipText;
    final entries = phones?.entries;
    final loading = m.busy && phones == null && !m.linkRequired;
    final title = t('关联手机', 'Linked phones');

    return Scaffold(
      backgroundColor: Memora.background,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: Memora.background,
        actions: [
          IconButton(
            tooltip: t('刷新', 'Refresh'),
            icon: const Icon(CupertinoIcons.refresh),
            onPressed: m.busy ? null : m.refresh,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: RefreshIndicator.adaptive(
              onRefresh: m.refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 32),
                children: [
                  if (entries != null && entries.isNotEmpty)
                    ClipSettingsGroup(
                      title: t('已关联', 'Linked'),
                      action: Text('${entries.length} / ${phones!.limit}',
                          style: const TextStyle(
                              color: Memora.muted, fontSize: 15)),
                      footer: t('按关联时间排序，每台录音机最多可关联 ${phones.limit} 部手机。',
                          'Listed in the order linked. Each recorder supports up to ${phones.limit} phones.'),
                      children: [
                        for (final (index, phone) in entries.indexed)
                          MergeSemantics(
                            child: ClipSettingsRow(
                              icon: CupertinoIcons.device_phone_portrait,
                              title: t('手机 ${index + 1}', 'Phone ${index + 1}'),
                              detail: "${t('关联于', 'Linked')} "
                                  '${phone.linkedAt.toString().substring(0, 16)}',
                              value:
                                  phone.current ? t('本机', 'This phone') : null,
                              valueColor: Memora.green,
                            ),
                          ),
                      ],
                    )
                  else if (loading)
                    const Padding(
                      padding: EdgeInsets.only(top: 56),
                      child: CupertinoActivityIndicator(),
                    )
                  else
                    ClipSettingsGroup(children: [
                      ClipSettingsRow(
                        icon: CupertinoIcons.device_phone_portrait,
                        title: m.linkRequired
                            ? t('这部手机尚未关联', 'This phone is not linked')
                            : entries != null
                                ? t('暂无关联手机', 'No linked phones')
                                : t('暂时无法读取关联手机',
                                    'Unable to load linked phones'),
                        detail: m.linkRequired || entries != null
                            ? null
                            : m.device == null
                                ? t('请先连接录音机。',
                                    'Connect to the recorder first.')
                                : t('请检查网络连接后刷新。',
                                    'Check your connection and refresh.'),
                      ),
                    ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
