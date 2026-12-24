import 'package:flutter/cupertino.dart'
    show
        CupertinoIcons,
        CupertinoActivityIndicator,
        CupertinoSlidingSegmentedControl;
import 'package:flutter/material.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart'
    show Device, RecordingMode;

import '../../../app/theme/memora.dart';
import '../../../core/l10n/app_localizations.dart';
import 'clip_owner_portrait.dart';
import 'clip_settings_widgets.dart';
import 'device_controller.dart' show DeviceRuntimeInfo;
import 'upload_widgets.dart';

class ClipDeviceSettings extends StatelessWidget {
  const ClipDeviceSettings(
      {super.key,
      required this.device,
      required this.connected,
      required this.runtime,
      required this.networkCount,
      required this.loading,
      required this.onRefresh,
      required this.onName,
      required this.onFirmware,
      required this.onNetworks,
      required this.onUploads,
      required this.onMode});
  final Device device;
  final bool connected, loading;
  final DeviceRuntimeInfo? runtime;
  final int? networkCount;
  final VoidCallback onRefresh, onName, onFirmware, onNetworks, onUploads;
  final ValueChanged<RecordingMode> onMode;

  Widget _header(BuildContext context, int? battery) {
    final t = context.clipText;
    final status = [
      connected ? t('已连接', 'Connected') : t('未连接', 'Disconnected'),
      if (connected && battery != null) '$battery%',
    ].join(' · ');
    return Row(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 0, 10),
        child: ClipOwnerPortrait(device: device, size: 88),
      ),
      Expanded(
        child: Semantics(
          button: true,
          hint: t('修改设备名称', 'Rename device'),
          child: InkWell(
            onTap: onName,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 17, 10),
              child: Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(device.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -.45,
                              height: 1.2,
                              color: Memora.ink)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Icon(CupertinoIcons.circle_fill,
                              size: 8,
                              color: connected ? Memora.green : Memora.muted),
                          Text(status,
                              style: const TextStyle(
                                  fontSize: 14, color: Memora.muted)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(CupertinoIcons.pencil, size: 22, color: Memora.blue),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final l10n = AppLocalizations.of(context)!;
    final battery = runtime?.batteryPercent ?? device.batteryPercent;
    final state = switch (runtime?.state?.toLowerCase()) {
      'idle' => t('待机', 'Idle'),
      'recording' => t('录音中', 'Recording'),
      'paused' => t('已暂停', 'Paused'),
      'transmitting' => t('传输中', 'Transferring'),
      _ => runtime?.state,
    };
    final count = networkCount;
    final chip = CupertinoSlidingSegmentedControl<RecordingMode>(
        groupValue: device.recordingMode,
        onValueChanged: (mode) {
          if (mode != null && mode != device.recordingMode) onMode(mode);
        },
        children: {
          RecordingMode.normal: Text(l10n.recordingModeNormal),
          RecordingMode.enhanced: Text(l10n.recordingModeEnhanced),
        });
    return Scaffold(
        backgroundColor: Memora.background,
        appBar: AppBar(title: Text(l10n.deviceDetailsInfo), actions: [
          if (loading)
            const Padding(
                padding: EdgeInsets.symmetric(horizontal: 18),
                child: CupertinoActivityIndicator())
          else
            IconButton(
                tooltip: l10n.deviceDetailsRefresh,
                onPressed: onRefresh,
                icon: const Icon(CupertinoIcons.arrow_clockwise, size: 21)),
        ]),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: ListView(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                        children: [
                          ClipSettingsGroup(
                              children: [_header(context, battery)]),
                          ClipSettingsGroup(dividerInset: 52, children: [
                            Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 17, vertical: 14),
                                child: LayoutBuilder(builder: (ctx, c) {
                                  final label = Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(CupertinoIcons.mic,
                                            size: 21, color: Memora.ink),
                                        const SizedBox(width: 14),
                                        Flexible(
                                            child: Text(l10n.recordingModeLabel,
                                                style: const TextStyle(
                                                    fontSize: 16,
                                                    color: Memora.ink))),
                                      ]);
                                  if (c.maxWidth < 285 ||
                                      MediaQuery.textScalerOf(ctx).scale(16) >
                                          19 ||
                                      Localizations.localeOf(context)
                                              .languageCode !=
                                          'zh') {
                                    return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Align(
                                              alignment: Alignment.centerLeft,
                                              child: label),
                                          const SizedBox(height: 12),
                                          chip
                                        ]);
                                  }
                                  return Row(children: [
                                    Expanded(child: label),
                                    const SizedBox(width: 8),
                                    SizedBox(width: 148, child: chip)
                                  ]);
                                })),
                            ClipSettingsRow(
                                icon: CupertinoIcons.wifi,
                                title: t('Wi-Fi 设置', 'Wi-Fi settings'),
                                value: !connected || count == null
                                    ? null
                                    : count == 0
                                        ? t('待设置', 'Set up')
                                        : t('已保存 $count 个', '$count saved'),
                                onTap: connected ? onNetworks : null),
                            ClipSettingsRow(
                                icon: CupertinoIcons.cloud_upload,
                                title: t('云端上传', 'Cloud uploads'),
                                onTap: onUploads),
                            ClipSettingsRow(
                                icon: CupertinoIcons.arrow_down_circle,
                                title: l10n.firmwareVersionLabel,
                                value: runtime?.firmware ??
                                    device.firmwareVersion ??
                                    '—',
                                detail: device.hasFirmwareUpdate
                                    ? t('有可用更新', 'Update available')
                                    : null,
                                valueColor: device.hasFirmwareUpdate
                                    ? Memora.blue
                                    : Memora.muted,
                                onTap: onFirmware),
                          ]),
                          ClipSettingsGroup(
                              title: t('关于设备', 'About this Clip'),
                              dividerInset: 17,
                              children: [
                                ClipSettingsRow(
                                    title: l10n.modelLabel,
                                    value: device.model),
                                ClipSettingsRow(
                                    title: l10n.snLabel,
                                    value: device.sn ?? '—'),
                                if (connected &&
                                    state != null &&
                                    state.isNotEmpty)
                                  ClipSettingsRow(
                                      title: l10n.deviceDetailsWorkState,
                                      value: state),
                                if (connected && runtime?.deviceTime != null)
                                  ClipSettingsRow(
                                      title: l10n.deviceDetailsDeviceTime,
                                      value: runtime!.deviceTime),
                              ]),
                        ])))));
  }
}
