import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart' show Device;

import '../../../app/theme/memora.dart';
import '../data/clip_owner_photos.dart';
import 'clip_photo_editor.dart';
import 'upload_widgets.dart';

enum _PhotoAction { choose, restore }

class ClipOwnerPortrait extends ConsumerStatefulWidget {
  const ClipOwnerPortrait({
    super.key,
    required this.device,
    required this.size,
    this.editable = true,
  });

  final Device device;
  final double size;
  final bool editable;

  @override
  ConsumerState<ClipOwnerPortrait> createState() => _ClipOwnerPortraitState();
}

class _ClipOwnerPortraitState extends ConsumerState<ClipOwnerPortrait> {
  bool _editing = false;

  Future<void> _edit(bool hasPhoto) async {
    if (_editing) return;
    _editing = true;
    final device = widget.device;
    final id = device.ownerPhotoId;
    final t = context.clipText;
    try {
      final action = await showCupertinoModalPopup<_PhotoAction>(
        context: context,
        builder: (sheet) => CupertinoActionSheet(
          title: Text(t('录音机主人头像', 'Recorder owner photo')),
          message: Text(t('仅在这部 iPhone 上用于「${device.name}」。',
              'Only for “${device.name}” on this iPhone.')),
          actions: [
            CupertinoActionSheetAction(
              onPressed: () => Navigator.pop(sheet, _PhotoAction.choose),
              child: Text(t('从相册选择', 'Choose from Photos')),
            ),
            if (hasPhoto)
              CupertinoActionSheetAction(
                onPressed: () => Navigator.pop(sheet, _PhotoAction.restore),
                child: Text(t('恢复默认图标', 'Restore default icon')),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(sheet),
            child: Text(t('取消', 'Cancel')),
          ),
        ),
      );
      if (action == null || !mounted || widget.device.ownerPhotoId != id) {
        return;
      }
      final photo = action == _PhotoAction.choose
          ? await chooseClipOwnerPhoto(context)
          : null;
      if (action == _PhotoAction.choose && photo == null) return;
      if (!mounted || widget.device.ownerPhotoId != id) return;
      await ClipOwnerPhotos.save(id, photo);
      if (mounted) ref.invalidate(clipOwnerPhotoProvider(id));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              t('未能更换头像，请重试。', 'Could not change the photo. Try again.'))));
    } finally {
      _editing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final photo = ref
        .watch(clipOwnerPhotoProvider(widget.device.ownerPhotoId))
        .valueOrNull;
    final original = ClipPortrait(size: size, shadow: widget.editable);
    final portrait = photo == null
        ? original
        : SizedBox.square(
            dimension: size,
            child: Center(
              child: ClipOval(
                child: Image.memory(photo,
                    width: size * .74,
                    height: size * .74,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.high,
                    errorBuilder: (context, error, stack) => original),
              ),
            ),
          );
    if (!widget.editable) return ExcludeSemantics(child: portrait);
    final badge = (size * .16).clamp(23.0, 34.0);
    return Semantics(
      label: context.clipText('更换主人头像', 'Change owner photo'),
      button: true,
      child: CupertinoButton(
        padding: EdgeInsets.zero,
        onPressed: () => _edit(photo != null),
        child: Stack(children: [
          portrait,
          Positioned(
            right: size * .24 - badge / 2,
            bottom: size * .24 - badge / 2,
            child: Container(
              width: badge,
              height: badge,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Memora.ink,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: Icon(CupertinoIcons.camera_fill,
                  color: Colors.white, size: badge * .52),
            ),
          ),
        ]),
      ),
    );
  }
}
