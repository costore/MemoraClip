import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/clip_service.dart';

import '../../../app/theme/memora.dart';
import '../data/clip_audio.dart';
import '../data/clip_management.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';

final clipAudioPlayerFactoryProvider =
    Provider<AudioPlayer Function()>((ref) => AudioPlayer.new);

Future<void> playClipRecording(
    BuildContext context, WifiTransferController model, String session) async {
  final api = model.management;
  final id = model.device;
  final scope = model.serverGrant['scope_id'];
  if (api == null || id == null || scope is! String || !model.canSeeCloud) {
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    builder: (_) => _ClipPlayer(model, api, id, scope, session),
  );
}

class _ClipPlayer extends ConsumerStatefulWidget {
  final WifiTransferController model;
  final ClipManagement api;
  final String device, scope, session;
  const _ClipPlayer(
      this.model, this.api, this.device, this.scope, this.session);

  @override
  ConsumerState<_ClipPlayer> createState() => _ClipPlayerState();
}

class _ClipPlayerState extends ConsumerState<_ClipPlayer> {
  ClipAudioSource? _source;
  AudioPlayer? _player;
  StreamSubscription<PlayerException>? _errors;
  StreamSubscription<PlayerState>? _states;
  bool _checking = false;
  bool _ready = false;
  bool _closed = false;
  String? _error;
  double? _drag;

  bool _valid() =>
      mounted &&
      !_closed &&
      widget.model.canSeeCloud &&
      widget.model.device == widget.device &&
      widget.model.serverGrant['scope_id'] == widget.scope;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_checkAccess);
    unawaited(_start());
  }

  void _checkAccess() {
    if (!_valid()) _fail('scope_changed');
  }

  Future<void> _start() async {
    try {
      final source = await ClipAudioSource.prepare(
          widget.api, widget.device, widget.scope, widget.session, _valid);
      if (!_valid()) {
        source.close();
        return;
      }
      _source = source;
      final player = ref.read(clipAudioPlayerFactoryProvider)();
      _player = player;
      _errors = player.errorStream.listen((_) {
        _fail('audio_unavailable');
      });
      _states = player.playerStateStream.listen((state) {
        if (state.playing &&
            state.processingState == ProcessingState.completed) {
          unawaited(_continuePreview(player));
        }
      });
      await player.setAudioSource(source);
      if (!_valid()) return;
      setState(() => _ready = true);
      await player.play();
    } on ManagementError catch (e) {
      _fail(e.code);
    } catch (_) {
      _fail('audio_unavailable');
    }
  }

  // A WAV has a fixed length. Only replace it at the natural end, so active
  // range requests and seeks always use the snapshot the listener opened.
  Future<void> _continuePreview(AudioPlayer player) async {
    final current = _source;
    if (!_valid() ||
        !_ready ||
        _checking ||
        current == null ||
        !current.preview ||
        _drag != null) {
      return;
    }
    bool atEnd() =>
        _valid() &&
        player.playing &&
        _drag == null &&
        player.processingState == ProcessingState.completed;
    setState(() => _checking = true);
    try {
      for (var attempt = 0; atEnd(); attempt++) {
        final next = await ClipAudioSource.prepare(
            widget.api, widget.device, widget.scope, widget.session, _valid,
            timeout: const Duration(seconds: 2));
        final sameSnapshot =
            current.args['snapshot_id'] == next.args['snapshot_id'];
        // Repaired gaps change the timeline. Reopen those from the start.
        if (!atEnd() ||
            !sameSnapshot && (next.preview || current.missingFrames != 0)) {
          next.close();
          return;
        }
        if (next.snapshotDuration <= current.snapshotDuration) {
          next.close();
          // A short first batch may finish before the next one-second burst.
          // Never poll indefinitely after a stalled transfer.
          if (attempt >= 3 || !next.receiving || !sameSnapshot) return;
          await Future<void>.delayed(const Duration(milliseconds: 650));
          continue;
        }
        _source = next;
        try {
          await player.setAudioSource(next,
              initialPosition: current.snapshotDuration);
        } finally {
          current.close();
        }
        return;
      }
    } on ManagementError catch (e) {
      if (!const {'busy', 'network_failed', 'timeout'}.contains(e.code)) {
        _fail(e.code);
      }
    } catch (_) {
      _fail('audio_unavailable');
    } finally {
      if (mounted && !_closed) setState(() => _checking = false);
    }
  }

  Future<void> _stop(AudioPlayer player) async {
    try {
      await player.stop();
    } catch (_) {
      // A pending load may already have been interrupted by closing the source.
    }
    try {
      await player.dispose();
    } catch (_) {
      // The native session may already have been released.
    }
  }

  void _release() {
    if (_closed) return;
    _closed = true;
    widget.model.removeListener(_checkAccess);
    unawaited(_states?.cancel());
    unawaited(_errors?.cancel());
    final player = _player;
    if (player != null) unawaited(_stop(player));
    _source?.close();
  }

  void _fail(String code) {
    if (!mounted || _closed) return;
    _release();
    setState(() => _error = code);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  Future<void> _toggle(AudioPlayer player) async {
    if (!_valid()) return;
    try {
      if (_checking && player.playing) {
        await player.pause();
        return;
      } else if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
      } else if (player.playing) {
        await player.pause();
        return;
      }
      if (_valid()) await player.play();
    } catch (_) {
      _fail('audio_unavailable');
    }
  }

  String _time(int ms) => clipTime(Duration(milliseconds: ms));

  Widget _controls(AudioPlayer player) {
    final t = context.clipText;
    return StreamBuilder<PlayerState>(
        stream: player.playerStateStream,
        builder: (context, snapshot) {
          final done = player.processingState == ProcessingState.completed &&
              !(_checking && player.playing);
          final playing = player.playing && !done;
          final buffering = player.processingState == ProcessingState.buffering;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            StreamBuilder<Duration>(
                stream: player.positionStream,
                builder: (context, position) {
                  final total = player.duration?.inMilliseconds ?? 0;
                  final ms = _drag?.round() ??
                      (position.data ?? Duration.zero)
                          .inMilliseconds
                          .clamp(0, total);
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    Slider(
                        activeColor: Memora.blue,
                        inactiveColor: Memora.rule,
                        value: total == 0 ? 0 : ms.clamp(0, total) / total,
                        onChanged: total == 0
                            ? null
                            : (f) => setState(() => _drag = f * total),
                        onChangeEnd: (f) async {
                          setState(() => _drag = null);
                          try {
                            await player.seek(
                                Duration(milliseconds: (f * total).round()));
                          } catch (_) {
                            _fail('audio_unavailable');
                          }
                        }),
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 22),
                        child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [Text(_time(ms)), Text(_time(total))])),
                  ]);
                }),
            IconButton(
                tooltip: done
                    ? t('重播', 'Replay')
                    : playing
                        ? t('暂停', 'Pause')
                        : t('播放', 'Play'),
                onPressed: () => _toggle(player),
                iconSize: 62,
                color: Memora.blue,
                icon: Icon(done
                    ? CupertinoIcons.arrow_counterclockwise_circle_fill
                    : playing
                        ? CupertinoIcons.pause_circle_fill
                        : CupertinoIcons.play_circle_fill)),
            if (buffering || _checking && player.playing)
              Text(t('正在缓冲…', 'Buffering…'))
            else if (_source?.preview == true)
              Text(
                  done
                      ? t('已播放到当前上传位置', 'End of available audio')
                      : t('正在试听已上传的部分', 'Preview of uploaded audio'),
                  style: const TextStyle(color: Memora.muted)),
          ]);
        });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(clipServiceProvider, (_, __) => _fail('scope_changed'));
    final t = context.clipText;
    final sid = widget.session;
    final date =
        '${sid.substring(0, 4)}-${sid.substring(4, 6)}-${sid.substring(6, 8)}';
    final time =
        '${sid.substring(8, 10)}:${sid.substring(10, 12)}:${sid.substring(12)}';
    // Pop is confirmed as soon as the sheet commits to closing. Waiting
    // for dispose lets a pending prepare() start audio during the animation.
    return PopScope<void>(
        onPopInvokedWithResult: (popped, _) {
          if (popped) _release();
        },
        child: SafeArea(
            top: false,
            child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 26),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    const Icon(CupertinoIcons.waveform, color: Memora.blue),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text('$date  $time',
                            style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: Memora.ink))),
                    IconButton(
                        tooltip: t('关闭', 'Close'),
                        icon: const Icon(CupertinoIcons.xmark_circle_fill),
                        color: Memora.muted,
                        onPressed: () => Navigator.pop(context)),
                  ]),
                  if (_error != null)
                    Padding(
                        padding: const EdgeInsets.all(18),
                        child: Text(
                            _error == 'audio_unavailable'
                                ? t('暂时无法播放这条录音，请稍后重试。',
                                    'This recording is unavailable. Please try again later.')
                                : context.clipError(_error!),
                            textAlign: TextAlign.center))
                  else if (_ready)
                    _controls(_player!)
                  else
                    Padding(
                        padding: const EdgeInsets.all(25),
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          const CupertinoActivityIndicator(),
                          const SizedBox(height: 12),
                          Text(t('正在准备录音…', 'Preparing recording…')),
                        ])),
                ]))));
  }
}
