import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../../../app/theme/memora.dart';
import 'upload_widgets.dart';

/// PHPicker grants access to just the selected image. Its temporary copy is
/// unrelated to the original in Photos and should not outlive the import.
Future<Uint8List?> chooseClipOwnerPhoto(BuildContext context) async {
  final picked = await ImagePicker().pickImage(
    source: ImageSource.gallery,
    requestFullMetadata: false,
    maxWidth: 1600,
    maxHeight: 1600,
    imageQuality: 94,
  );
  if (picked == null) return null;
  final Uint8List bytes;
  try {
    bytes = await picked.readAsBytes();
  } finally {
    if (p.equals(p.dirname(picked.path), Directory.systemTemp.path)) {
      try {
        await File(picked.path).delete();
      } on FileSystemException {
        // iOS may already have reclaimed the temporary file.
      }
    }
  }
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  if (!context.mounted) {
    image.dispose();
    return null;
  }
  return Navigator.of(context).push<Uint8List>(CupertinoPageRoute(
    fullscreenDialog: true,
    builder: (_) => _PhotoEditor(image),
  ));
}

class _PhotoEditor extends StatefulWidget {
  const _PhotoEditor(this.image);
  final ui.Image image;

  @override
  State<_PhotoEditor> createState() => _PhotoEditorState();
}

class _PhotoEditorState extends State<_PhotoEditor> {
  static const _side = 320.0;
  final _preview = GlobalKey();
  late final _image = widget.image;
  late final _scale = _side / math.min(_image.width, _image.height);
  late final _transform = TransformationController(Matrix4.translationValues(
      (_side - _image.width * _scale) / 2,
      (_side - _image.height * _scale) / 2,
      0));
  bool _saving = false;

  @override
  void dispose() {
    _transform.dispose();
    _image.dispose();
    super.dispose();
  }

  Future<void> _usePhoto() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      // Export only the circular viewport. No EXIF or original asset leaves
      // the picker flow, and the thumbnail size is independent of screen DPI.
      final preview =
          _preview.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final crop = await preview.toImage(pixelRatio: 2);
      try {
        final data = await crop.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError('Image encoding failed');
        if (mounted) Navigator.pop(context, data.buffer.asUint8List());
      } finally {
        crop.dispose();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.clipText(
              '无法裁剪照片，请重试。', 'Could not crop this photo. Please try again.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        automaticallyImplyLeading: false,
        leadingWidth: 88,
        leading: TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(t('取消', 'Cancel')),
        ),
        title: Text(t('调整头像', 'Adjust photo')),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Column(children: [
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox.square(
                    dimension: _side,
                    child: RepaintBoundary(
                      key: _preview,
                      child: ClipOval(
                        child: InteractiveViewer(
                          constrained: false,
                          transformationController: _transform,
                          minScale: 1,
                          maxScale: 5,
                          child: RawImage(
                            image: _image,
                            width: _image.width * _scale,
                            height: _image.height * _scale,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.high,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(t('拖动照片调整位置，双指缩放', 'Drag to move, pinch to zoom'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Memora.muted, fontSize: 15)),
            const SizedBox(height: 28),
            SizedBox(
              width: 360,
              child: FilledButton(
                onPressed: _saving ? null : _usePhoto,
                child: _saving
                    ? const CupertinoActivityIndicator(color: Colors.white)
                    : Text(t('使用照片', 'Use Photo')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
