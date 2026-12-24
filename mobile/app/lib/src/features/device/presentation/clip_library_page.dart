import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/memora.dart';
import '../data/clip_audio.dart';
import 'device_controller.dart';
import 'clip_player.dart';
import 'upload_widgets.dart';
import 'wifi_transfer_controller.dart';

/// The cloud owns the library. A pending SD file is never a playable row.
class ClipLibraryPage extends ConsumerStatefulWidget {
  const ClipLibraryPage({super.key, this.deviceId});
  final String? deviceId;

  static String path(String? id) => Uri(
        path: '/recordings',
        queryParameters: id == null ? null : {'device': id},
      ).toString();

  @override
  ConsumerState<ClipLibraryPage> createState() => _ClipLibraryPageState();
}

class _ClipLibraryPageState extends ConsumerState<ClipLibraryPage>
    with WidgetsBindingObserver {
  Timer? _timer;
  WifiTransferController? _library;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _library?.refreshLiveHistory();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _library?.refreshLiveHistory();
      _schedule();
    }
  }

  ClipAudioDurations? _durations;
  (WifiTransferController, String, String)? _owner;

  void _clearDurations() {
    _durations?.close();
    _durations = null;
    _owner = null;
  }

  void _syncDurations(WifiTransferController? model) {
    final api = model?.management;
    final id = model?.device;
    final scope = model?.serverGrant['scope_id'];
    if (model == null ||
        api == null ||
        id == null ||
        scope is! String ||
        !model.canSeeCloud ||
        model.history.isEmpty) {
      _clearDurations();
      return;
    }
    if (_owner == (model, id, scope)) return;
    _clearDurations();
    _owner = (model, id, scope);
    _durations = ClipAudioDurations(
        api,
        id,
        scope,
        () =>
            model.canSeeCloud &&
            model.device == id &&
            model.serverGrant['scope_id'] == scope);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _clearDurations();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final id = widget.deviceId ??
        ref.watch(deviceControllerProvider.select((s) =>
            s.connection?.device.remoteId.toString() ??
            s.lastConnectedDeviceId));
    final m = id == null || id.isEmpty
        ? null
        : ref.watch(wifiTransferControllerProvider(id));
    _library = m;
    _syncDurations(m);
    return Scaffold(
      appBar: AppBar(
          title: Text(t('录音列表', 'Recordings')),
          leading: IconButton(
              icon: const Icon(CupertinoIcons.back),
              tooltip: t('返回', 'Back'),
              onPressed: () =>
                  context.canPop() ? context.pop() : context.go('/devices')),
          actions: [
            if (m?.showingProgress == true)
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 17),
                  child: CupertinoActivityIndicator())
            else
              IconButton(
                  tooltip: t('刷新', 'Refresh'),
                  onPressed: m != null && !m.busy
                      ? () {
                          _clearDurations();
                          m.refresh();
                        }
                      : null,
                  icon: const Icon(CupertinoIcons.refresh, size: 22)),
            const SizedBox(width: 6),
          ]),
      body: SafeArea(
        child: Center(
            child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: m == null
              ? _Message(CupertinoIcons.link,
                  t('先连接你的 Clip', 'Connect your Clip first'))
              : _body(context, m),
        )),
      ),
    );
  }

  Widget _body(BuildContext context, WifiTransferController m) {
    final t = context.clipText;
    if (!m.canSeeCloud) {
      if (m.busy) return const Center(child: CupertinoActivityIndicator());
      return _Message(
          CupertinoIcons.cloud,
          m.serviceError != null
              ? context.clipError(m.serviceError!)
              : t('授权这台 Clip 后即可查看云端录音。',
                  'Authorize this Clip to see cloud recordings.'),
          action: t('云端上传', 'Cloud uploads'),
          onTap: () => context.push('/device/${m.remoteId}/wifi-transfer'));
    }
    final records = m.history;
    if (records.isEmpty) {
      return _Message(
          CupertinoIcons.cloud, t('云端还没有录音', 'No cloud recordings yet'));
    }
    return ListView.builder(
        key: PageStorageKey((m.remoteId, _owner)),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
        itemCount: records.length + 1,
        itemBuilder: (context, index) {
          if (index == records.length) {
            return Column(children: [
              if (m.hasMoreHistory)
                TextButton(
                    onPressed: m.busy ? null : m.moreHistory,
                    child: Text(t('加载更多', 'Load more'))),
              if (m.error != null && m.error != 'cancelled')
                Text(context.clipError(m.error!), textAlign: TextAlign.center),
            ]);
          }
          final item = records[index];
          final sid = item['session'] as String;
          return _RecordingRow(
              key: ValueKey((_owner, sid)),
              duration:
                  item['duration_ms'] != null ? null : _durations?.lookup(sid),
              item: item,
              onPlay: () async {
                await playClipRecording(context, m, sid);
                if (mounted && identical(_library, m) && item['live'] == true) {
                  unawaited(m.refreshLiveHistory());
                }
              },
              first: index == 0,
              last: index == records.length - 1);
        });
  }
}

class _RecordingRow extends StatelessWidget {
  const _RecordingRow(
      {super.key,
      required this.item,
      required this.duration,
      required this.onPlay,
      required this.first,
      required this.last});
  final UploadInfo item;
  final Future<Duration?>? duration;
  final VoidCallback onPlay;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final sid = item['session'] as String;
    final date =
        '${sid.substring(0, 4)}-${sid.substring(4, 6)}-${sid.substring(6, 8)}';
    final time =
        '${sid.substring(8, 10)}:${sid.substring(10, 12)}:${sid.substring(12, 14)}';
    final live = item['live'] == true;
    final recording = item['streaming'] == true;
    final bytes = item['audio_bytes'] as int;
    final size = bytes < 1000000
        ? '${(bytes / 1000).toStringAsFixed(1)} KB'
        : '${(bytes / 1000000).toStringAsFixed(2)} MB';
    final waiting = item['waiting'] == true;
    final state = switch (item) {
      {'waiting': true} => t('等待续传', 'Waiting to resume'),
      {'uploading': true} => t('上传中', 'Uploading'),
      {'streaming': true} => t('边录边传', 'Recording now'),
      {'live': true} => t('同步中', 'Syncing'),
      _ => t('已保存', 'Saved'),
    };
    Widget details(Duration? length) => Text(
        live && bytes == 0
            ? waiting
                ? state
                : '$state  ·  ${t('正在接收音频', 'Waiting for audio')}'
            : '${length == null ? '–:––' : clipTime(length)}  ·  $size  ·  $state',
        style: const TextStyle(
            fontSize: 14,
            color: Memora.muted,
            fontFeatures: [FontFeature.tabularFigures()]));
    const cap = Radius.circular(20);
    return DecoratedBox(
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(
                top: first ? cap : Radius.zero,
                bottom: last ? cap : Radius.zero)),
        child: Row(children: [
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 17),
              child: Icon(
                  live && recording
                      ? CupertinoIcons.waveform
                      : live
                          ? CupertinoIcons.cloud_upload_fill
                          : CupertinoIcons.cloud_fill,
                  size: 25,
                  color: live && recording
                      ? CupertinoColors.systemRed
                      : Memora.blue)),
          Expanded(
              child: Container(
            padding: const EdgeInsets.fromLTRB(0, 15, 12, 15),
            decoration: BoxDecoration(
                border: last
                    ? null
                    : const Border(
                        bottom: BorderSide(color: Memora.rule, width: .6))),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('$date  $time',
                  style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: Memora.ink,
                      fontFeatures: [FontFeature.tabularFigures()])),
              const SizedBox(height: 4),
              if (item['duration_ms'] is int)
                details(Duration(milliseconds: item['duration_ms'] as int))
              else
                FutureBuilder<Duration?>(
                    future: duration,
                    builder: (context, snapshot) => details(snapshot.data)),
            ]),
          )),
          Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                tooltip: t('播放录音', 'Play recording'),
                onPressed: onPlay,
                icon: const Icon(CupertinoIcons.play_circle_fill,
                    color: Memora.blue, size: 33),
              )),
        ]));
  }
}

class _Message extends StatelessWidget {
  const _Message(this.icon, this.text, {this.action, this.onTap});
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Center(
          child: SingleChildScrollView(
        padding: const EdgeInsets.all(36),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 48, color: Memora.muted),
          const SizedBox(height: 18),
          Text(text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 17, height: 1.4, color: Memora.muted)),
          if (action != null) ...[
            const SizedBox(height: 12),
            TextButton(
                onPressed: onTap,
                child: Text(action!, textAlign: TextAlign.center)),
          ],
        ]),
      ));
}
