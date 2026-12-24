import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

import '../../../app/theme/memora.dart';
import '../../../core/db/clip_account.dart';
import '../data/clip_owner_photos.dart';
import '../data/clip_registration.dart';
import '../data/device_repository.dart';
import 'clip_owner_portrait.dart';
import 'device_controller.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';

enum _Action { disconnect, unbind, reset }

/// Keep the selected device and the BLE connection that opened the sheet.
/// A reconnect or a switch must never redirect a pending command.
Future<void> showClipDeviceActions(
    BuildContext context, WidgetRef ref, Device device) async {
  final link = ref.read(deviceControllerProvider).connection;
  final ctrl = ref.read(deviceControllerProvider.notifier);
  if (ctrl.upgrading) return;
  bool sameLink(DeviceUiState state) =>
      link != null &&
      link.device.remoteId.toString() == device.id &&
      identical(link, state.connection);
  final selected = await showModalBottomSheet<_Action>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: Memora.background,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (sheet) => Consumer(builder: (context, ref, _) {
      final state = ref.watch(deviceControllerProvider);
      return _ClipActions(
        device: device,
        connected: sameLink(state),
        recording: state.firmwareAppearsRecordingOrPaused,
        busy: ctrl.upgrading || state.reconnectStatus == 'reconnecting',
      );
    }),
  );
  if (!context.mounted || selected == null || ctrl.upgrading) return;
  final t = context.clipText;
  if (selected == _Action.disconnect) {
    if (sameLink(ref.read(deviceControllerProvider))) {
      await ctrl.disconnectDevice(device.id);
    }
    return;
  }
  final reset = selected == _Action.reset;
  bool canReset() {
    final state = ref.read(deviceControllerProvider);
    return sameLink(state) && !state.firmwareAppearsRecordingOrPaused;
  }

  if (reset && !canReset()) return;
  final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
            title: Text(reset
                ? t('重置「${device.name}」？', 'Reset “${device.name}”?')
                : t('解绑「${device.name}」？', 'Unbind “${device.name}”?')),
            content: Text(reset
                ? t('将永久删除机内全部录音，清除所有蓝牙配对和 Wi-Fi 设置。云端录音保留。请先确认重要录音已上传。',
                    'This erases all recordings on the Clip, all Bluetooth pairings and Wi-Fi settings. Cloud recordings stay on the server. Check that important recordings have uploaded.')
                : t('从这部 iPhone 移除设备和本机头像，保留相册原图、蓝牙配对和机内录音。已关联云端上传时，需先解除本机的访问权限。',
                    'Remove this Clip and its owner photo from this iPhone. The original photo, Bluetooth pairing and recordings are kept. If linked, release this phone’s recording access first.')),
            actions: [
              CupertinoDialogAction(
                  isDefaultAction: true,
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t('取消', 'Cancel'))),
              CupertinoDialogAction(
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(reset
                      ? t('抹掉并重置', 'Erase and Reset')
                      : t('解绑', 'Unbind'))),
            ],
          ));
  if (!context.mounted || ok != true || ctrl.upgrading) return;
  if (reset) {
    if (!canReset()) return;
    if (!await ctrl.confirmMaintenance(device.id, () => confirmClip(context)) ||
        !context.mounted ||
        !canReset()) {
      return;
    }
    final sent = await ctrl.factoryReset(device.id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(sent
            ? t('设备正在重置。', 'The Clip is resetting.')
            : t('设备没有确认重置。', 'Reset not confirmed by Clip.'))));
  } else {
    final removed = await removeDeviceFromPhone(context, ref, device);
    if (context.mounted && removed) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(t('已从这部 iPhone 移除设备。', 'Removed from this iPhone.'))));
    }
  }
}

class _ClipActions extends StatelessWidget {
  const _ClipActions({
    required this.device,
    required this.connected,
    required this.recording,
    required this.busy,
  });
  final Device device;
  final bool connected, recording, busy;

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final battery = device.batteryPercent;
    final status = [
      if (!connected)
        t('未连接', 'Disconnected')
      else if (recording)
        t('录音会话中', 'Recording session')
      else
        t('已连接', 'Connected'),
      if (connected && battery != null) t('电量 $battery%', '$battery% battery'),
    ].join(' · ');
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 36,
              height: 5,
              decoration: BoxDecoration(
                  color: const Color(0xffc8c8cd),
                  borderRadius: BorderRadius.circular(3))),
          const SizedBox(height: 18),
          Row(children: [
            ClipOwnerPortrait(device: device, size: 58, editable: false),
            const SizedBox(width: 14),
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
                        color: Memora.ink,
                        letterSpacing: -.45)),
                const SizedBox(height: 4),
                Row(children: [
                  Icon(CupertinoIcons.circle_fill,
                      size: 8,
                      color: !connected
                          ? Memora.muted
                          : recording
                              ? Memora.recording
                              : Memora.green),
                  const SizedBox(width: 6),
                  Flexible(
                      child: Text(status,
                          style: const TextStyle(
                              fontSize: 14, color: Memora.muted))),
                ]),
              ],
            )),
            IconButton(
                tooltip: t('关闭', 'Close'),
                onPressed: () => Navigator.pop(context),
                icon: const Icon(CupertinoIcons.xmark_circle_fill,
                    color: Memora.muted, size: 26)),
          ]),
          const SizedBox(height: 22),
          Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                if (connected) ...[
                  _ActionRow(
                    action: _Action.disconnect,
                    enabled: !busy,
                    icon: CupertinoIcons.bluetooth,
                    title: t('断开连接', 'Disconnect'),
                    note: t('暂时断开蓝牙，稍后可重新连接。',
                        'Disconnect Bluetooth. Reconnect anytime.'),
                  ),
                  const Divider(indent: 56, height: 1),
                ],
                _ActionRow(
                  action: _Action.unbind,
                  enabled: !busy,
                  icon: CupertinoIcons.minus_circle,
                  title: t('解绑设备', 'Unbind Device'),
                  note: t('从这部 iPhone 移除，保留机内录音。',
                      'Remove from this iPhone and keep recordings.'),
                ),
              ])),
          const SizedBox(height: 18),
          Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: _ActionRow(
                action: _Action.reset,
                enabled: connected && !busy && !recording,
                icon: CupertinoIcons.exclamationmark_triangle,
                title: t('重置设备', 'Reset Device'),
                note: !connected
                    ? t('连接设备后可恢复出厂设置。', 'Connect to restore factory settings.')
                    : recording
                        ? t('请先结束录音，再重置设备。',
                            'End the recording before resetting.')
                        : t('恢复出厂设置，永久删除机内全部录音。',
                            'Restore factory settings and erase all recordings on the Clip.'),
              )),
        ]),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow(
      {required this.action,
      required this.enabled,
      required this.icon,
      required this.title,
      required this.note});
  final _Action action;
  final bool enabled;
  final IconData icon;
  final String title, note;

  @override
  Widget build(BuildContext context) {
    final color = !enabled
        ? Memora.muted
        : action == _Action.reset
            ? const Color(0xffbf252b)
            : Memora.ink;
    return ListTile(
      enabled: enabled,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      leading: Icon(icon, size: 23, color: color),
      minLeadingWidth: 24,
      title: Text(title,
          style: TextStyle(
              fontSize: 17, fontWeight: FontWeight.w600, color: color)),
      subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(note,
              style: const TextStyle(
                  fontSize: 13, height: 1.4, color: Memora.muted))),
      trailing: action != _Action.disconnect && enabled
          ? const Icon(CupertinoIcons.chevron_forward,
              size: 15, color: Memora.muted)
          : null,
      onTap: enabled ? () => Navigator.pop(context, action) : null,
    );
  }
}

/// Unbinding never sends PAIR=reset, which also formats the recording card.
Future<bool> removeDeviceFromPhone(
    BuildContext context, WidgetRef ref, Device device) async {
  final ctrl = ref.read(deviceControllerProvider.notifier);
  bool needsRevoke;
  try {
    needsRevoke = await ref
        .read(wifiTransferControllerProvider(device.id))
        .hasStoredBinding();
    final control = ctrl.uploadControl(device.id);
    if (!needsRevoke && ClipAccount.enabled) {
      final registration = ref.read(clipRegistrationProvider);
      needsRevoke =
          registration != null && !await registration.prepareRemoval(device.id);
    } else if (!needsRevoke && control != null) {
      needsRevoke = (await control.status())['provisioned'] != false;
    }
  } on Exception {
    needsRevoke = true;
  }
  if (!context.mounted) return false;
  if (needsRevoke) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.clipText('请先在云端上传中解除这部手机的关联，再移除设备。',
            'Unlink this phone in Cloud uploads before removing this Clip.'))));
    await context.push('/device/${device.id}/wifi-transfer');
    return false;
  }
  await ctrl.beginUnbind(device.id);
  await ctrl.teardownForUnbind(device.id);

  // Only remove the local shortcut after resolving any registration.
  final repo = await ref.read(deviceRepositoryProvider.future);
  await repo.delete(device.id);
  ref.read(deviceDbRevisionProvider.notifier).state++;
  if (ClipAccount.enabled && !device.setupPending) {
    try {
      await ClipOwnerPhotos.save(device.ownerPhotoId, null);
      if (context.mounted) {
        ref.invalidate(clipOwnerPhotoProvider(device.ownerPhotoId));
      }
    } on Exception {
      // The device was already removed. A storage error must not retry unbinding.
    }
  }
  return true;
}
