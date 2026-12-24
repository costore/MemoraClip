import 'dart:async';
import 'dart:convert';
import 'package:respeaker_app/src/features/device/data/clip_audio.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:just_audio/just_audio.dart';
import 'package:respeaker_app/src/features/device/data/clip_tls.dart'
    show ClipTlsChannel;
import 'package:respeaker_app/src/features/device/presentation/clip_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_library_page.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_linked_phones_page.dart';
import 'package:respeaker_app/src/features/device/presentation/clip_settings_widgets.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_controller.dart';
import 'package:sensecraft_voice/sensecraft_voice.dart';

const _device = '1122334455667788';
const _scope = '10101010101010101010101010101010';
const _ip = '192.0.2.8';
const _port = 443;

class _AudioChannel implements ClipTlsChannel {
  _AudioChannel(this.api);
  final _Management api;
  bool closed = false;

  @override
  void close() => closed = true;

  @override
  Future<dynamic> call(String cmd, [ManagementJson args = const {}]) async {
    expect(closed, isFalse);
    return api.command(cmd, args);
  }
}

class _AudioPlayer implements AudioPlayer {
  int starts = 0, stops = 0, releases = 0;
  @override
  bool playing = false;
  @override
  ProcessingState get processingState => ProcessingState.ready;
  @override
  Duration get duration => const Duration(seconds: 3682);
  @override
  Stream<PlayerException> get errorStream => const Stream.empty();
  @override
  Stream<PlayerState> get playerStateStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Future<Duration?> setAudioSource(AudioSource source,
          {bool preload = true,
          int? initialIndex,
          Duration? initialPosition}) async =>
      duration;
  @override
  Future<void> play() async {
    starts++;
    playing = true;
  }

  @override
  Future<void> stop() async {
    stops++;
    playing = false;
  }

  @override
  Future<void> dispose() async {
    releases++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GrowingPlayer extends _AudioPlayer {
  final states = StreamController<PlayerState>.broadcast();
  final positions = <Duration>[];
  ProcessingState state = ProcessingState.ready;
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  ProcessingState get processingState => state;

  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    positions.add(initialPosition ?? Duration.zero);
    state = ProcessingState.ready;
    states.add(PlayerState(playing, state));
    return duration;
  }

  void complete() {
    state = ProcessingState.completed;
    states.add(PlayerState(playing, state));
  }

  @override
  Future<void> pause() async {
    playing = false;
    states.add(PlayerState(false, state));
  }

  @override
  Future<void> dispose() async {
    await states.close();
    await super.dispose();
  }
}

class _Management extends ClipManagement {
  _Management(String account, {this.host})
      : super(account, Uri.parse('tls://${host ?? 'api.example.test'}'));

  final String? host;
  String? approvedHost;
  int routeRequests = 0;
  String? responseHost;
  void Function()? onProof;

  final channels = <_AudioChannel>[];
  final metadata = <String>[];
  Completer<void>? hold;
  int preparing = 0;
  int requests = 0;
  bool listDurations = false;

  @override
  Future<ClipTlsChannel> connect() async {
    final channel = _AudioChannel(this);
    channels.add(channel);
    return channel;
  }

  @override
  Future<dynamic> command(String name, [ManagementJson args = const {}]) async {
    if (name == 'grant_route') {
      expect(args, {
        'scope_id': _scope,
        'device': _device,
        'nonce': '42' * 16,
        'host': host
      });
      routeRequests++;
      onProof?.call();
      return {
        'scope_id': _scope,
        'device': _device,
        'host': responseHost ?? host,
        'proof': 'ab' * 32
      };
    }
    if (name != 'audio_info') {
      requests++;
      throw StateError('Unexpected media request $name');
    }
    expect(args['scope_id'], _scope);
    expect(args['device'], _device);
    final session = args['session'] as String;
    metadata.add(session);
    if (hold != null) await hold!.future;
    if (preparing > 0) {
      preparing--;
      return {'state': 'preparing'};
    }
    if (liveMs != null) {
      return {
        'state': 'ready',
        'content_type': 'audio/wav',
        'sample_rate': 16000,
        'channels': uploading ? 2 : 1,
        'live': true,
        'streaming': !uploading,
        if (uploading) 'uploading': true,
        if (waiting) 'waiting': true,
        'bytes': 44 + liveMs! * (uploading ? 64 : 32),
        'duration_ms': liveMs,
        'snapshot_id': 'ab' * 12,
        'snapshot_bytes': 44 + liveMs! * (uploading ? 64 : 32)
      };
    }
    final ms = session.endsWith('0000') ? 3682500 : 37750;
    return {
      'state': 'ready',
      'content_type': 'audio/wav',
      'sample_rate': 16000,
      'channels': 2,
      'bytes': 44 + ms * 64,
      'duration_ms': ms,
    };
  }

  bool authorized = false;
  bool renewable = false;
  bool withholdProof = false;
  bool supportsLive = false;
  bool liveAllowed = false;
  final decisions = <bool>[];
  @override
  Future<void> allowLive(String id, String scope, bool enable) async {
    expect(id, _device);
    expect(scope, _scope);
    decisions.add(enable);
    liveAllowed = enable;
  }

  @override
  Future<ManagementJson> liveStatus(String id, String scope) async => {
        'scope_id': scope,
        'allowed': liveAllowed,
        'streaming': false,
      };
  bool shared = false;
  bool unlinked = false;
  int proofs = 0;
  @override
  Future<String?> beginLink(String id, String scope) async {
    expect((id, scope), (_device, _scope));
    return '23' * 16;
  }

  @override
  Future<bool> finishLink(String id, String ticket) async {
    expect(ticket, '23' * 16);
    proofs++;
    unlinked = false;
    shared = true;
    authorized = true;
    issuedScope = _scope;
    return true;
  }

  bool revoked = false;
  int issues = 0;
  bool atCapacity = false;
  bool expired = false;
  bool loginExpired = false;
  int historyCount = 1;
  int previewIndex = 0;
  int? liveMs;
  bool uploading = false;
  bool waiting = false;
  int historyCalls = 0;
  String? issuedScope;
  String? rotated;
  @override
  Future<ClipTarget> target() async {
    if (loginExpired) throw const ManagementError('login_required');
    return ClipTarget(_ip, _port, serviceName: host);
  }

  @override
  Future<ManagementJson> status(String id) async {
    // Reconnects can call this fake in the middle of a widget frame.
    if (id != _device) throw StateError('Unexpected target in test');
    if (unlinked) throw const ManagementError('controller_required');
    if (revoked || issuedScope == null) return {};
    return {
      'device': id,
      'scope_id': issuedScope,
      if (shared) ...{
        'phone_count': 2,
        'phone_limit': 5,
        'linked_phones': [
          {'linked_at': 1768083600, 'current': false},
          {'linked_at': 1768170000, 'current': true},
        ],
      },
      if (expired) 'expires': 200,
      'active': authorized && !expired,
      'renewable': renewable,
      if (approvedHost != null) 'route_host': approvedHost,
      'live_supported': supportsLive,
      'pending_scope_id': authorized ? null : issuedScope,
      'pending': !authorized,
    };
  }

  @override
  Future<List<ManagementJson>> history(String id, {String? before}) async {
    historyCalls++;
    final rows = List.generate(
        historyCount,
        (i) => <String, dynamic>{
              'session': (20260101010000 - i).toString(),
              if (i == previewIndex && liveMs != null) ...{
                'live': true,
                'streaming': !uploading,
                if (uploading) 'uploading': true,
                if (waiting) 'waiting': true,
                'duration_ms': liveMs,
                'updated_at_ms': 123456,
                'missing_frames': 0,
                'audio_bytes': liveMs! ~/ 20 * (uploading ? 101 : 82),
              } else ...{
                'files': 1,
                'audio_bytes': 1024,
                if (listDurations) 'duration_ms': i == 0 ? 3682500 : 37750,
              },
            });
    return [
      if (before == null) ...rows.where((r) => r['live'] == true),
      ...rows
          .where((r) =>
              r['live'] != true &&
              (before == null ||
                  (r['session'] as String).compareTo(before) < 0))
          .take(20),
    ];
  }

  @override
  Future<bool> revoke(String id) async {
    expect(id, _device);
    revoked = true;
    return !shared;
  }

  @override
  Future<({String scope, ClipGrant secret})> issue(String id, ClipTarget target,
      {String? rotate}) async {
    expect(id, _device);
    issues++;
    if (atCapacity) throw const ManagementError('device_limit');
    issuedScope = _scope;
    rotated = rotate;
    return (
      scope: _scope,
      secret: ClipGrant.fromApi({
        'server': target.server,
        'port': target.port,
        'device': id,
        'permission': 'clip.upload',
        'scope_id': _scope,
        'issued': 100,
        'expires': 200,
        'handle': '12' * 16,
        if (rotate != null && renewable && !withholdProof) 'renewal': 'a3' * 32,
        'key': '55' * 32
      }, device: id, server: _ip, port: _port)
    );
  }
}

class _Clip {
  String? hostname;
  bool ignoreHost = false;
  bool online = true;
  bool provisioned = false;
  bool legacy = false;
  bool catalog = false;
  bool owner = false;
  Completer<void>? catalogWait;
  bool activated = false;
  bool automatic = false;
  bool hasWifi = true;
  UploadInfo snapshot = const {};
  bool hasLive = false;
  bool enabled = false;
  bool failLive = false;
  bool streaming = false;
  int liveQueries = 0;
  String scope = _scope;
  int count = 0;
  final commands = <String>[];
  int batches = 0;
  bool provisioningFails = false;
  bool changeDuringRead = false;
  Completer<void>? pendingStatus;
  late final control =
      ClipUploadControl.withSender((cmd, {timeout = Duration.zero}) async {
    commands.add(cmd.split('=').first);
    final data = <String, dynamic>{};
    switch (cmd) {
      case 'AT+UP?':
        if (legacy) return {'ok': false, 'msg': 'Unknown command'};
        await pendingStatus?.future;
        data.addAll({
          'device': _device,
          'count': count,
          'queued': count,
          'server': hostname?.isNotEmpty == true ? 'id:c0000208' : _ip,
          if (hostname != null) 'host': hostname,
          'port': _port,
          'provisioned': provisioned,
          'scope_id': provisioned ? scope : '',
          'auto': automatic,
          'backfill': true,
          'live': hasLive,
          'active': streaming,
          'owned': catalog && owner,
          if (catalog) 'catalog': 1,
          if (catalog) 'archive_cleanup': true,
          if (catalog) 'cleaning': 0,
          'joined': activated,
          'phase': activated ? 'complete' : 'idle',
          'persisted': false,
          'verified': activated,
          'authorized': activated,
          ...snapshot,
        });
      case 'AT+UP=N':
        data['nonce'] = '42' * 16;
      case 'AT+UP=V':
        liveQueries++;
        data.addAll({
          'v': 1,
          'enabled': enabled,
          'recording': streaming,
          'streaming': streaming,
          'captured_frames': 100,
          'confirmed_frames': 92,
          'packets': 8,
          'repairs': 0,
          'first_ms': 1800,
          'ack_ms': 47,
          'session': '20261222120001',
          'reason': '',
        });
      case 'AT+UP=L,1':
        if (failLive) throw const ClipControlException('control_timeout');
        enabled = true;
      case 'AT+UP=L,0':
        enabled = false;
      case 'AT+UP=M':
        if (changeDuringRead) count++;
        data.addAll({
          'join_ms': 13532,
          'handshake_ms': 117,
          'first_ms': 100,
          'last_ms': 20,
          'stable_ms': 2000,
          'elapsed_ms': 3000,
          'read_ms': 0,
          'hash_ms': 0,
          'send_ms': 0,
          'new_bytes': 1000000,
          'rtt_us': 0,
          'sent': 1,
          'retransmits': 0,
          'crypto_peak': 4344,
          'stack_free': 3508,
          'payload': 1120,
          'window': 16,
        });
      case 'AT+NET?':
        data['profiles'] = hasWifi ? ['4150'] : <String>[];
      case 'AT+OWN':
        owner = false;
      case 'AT+OWN=123456':
        owner = true;
      case 'AT+LS?':
      case 'AT+LS=20261222110002':
        expect(catalog, isTrue);
        await catalogWait?.future;
        final first = cmd == 'AT+LS?';
        data['sessions'] = [
          for (final i in first ? [5, 4, 3, 2] : [1])
            {'session': '2026122211000$i', 'duration': 303, 'files': 2}
        ];
        data['more'] = first;
      case 'AT+UP=X':
        provisioned = false;
        automatic = false;
        enabled = false;
      case 'AT+UP=T':
        activated = true;

      default:
        expect(cmd, startsWith('AT+UP=Q,'));
        final i = int.parse(cmd.split(',').last);
        data.addAll({
          'index': i,
          'session': '202601010001${i.toString().padLeft(2, '0')}'
        });
    }
    return {'ok': true, 'data': data};
  }, (frames) async {
    if (frames.first.startsWith('AT+CFG=B,H,')) {
      commands.add('profile');
      return {'ok': true};
    }
    final payload = frames
        .skip(1)
        .take(frames.length - 2)
        .map((e) => e.split(',').last)
        .join();
    final data = [
      for (int i = 0; i < payload.length; i += 2)
        int.parse(payload.substring(i, i + 2), radix: 16)
    ];
    if (frames.first.startsWith('AT+CFG=B,N,')) {
      expect(data.sublist(data.length - 32), List.filled(32, 0xab));
      if (!ignoreHost) {
        hostname = ascii.decode(data.sublist(0, data.length - 32));
      }
      commands.add('apply-name');
      return {'ok': true};
    }
    if (frames.first.startsWith('AT+CFG=B,T,') && data.length > 88) {
      expect(data[1], 2);
      if (!ignoreHost) hostname = ascii.decode(data.sublist(88));
    } else {
      expect(frames.first, anyOf('AT+CFG=B,T,88', 'AT+CFG=B,R,120'));
    }
    commands.add(frames.first);
    expect(frames.last, 'AT+CFG=C');
    expect(frames.every((c) => c.length <= 20), isTrue);
    batches++;
    if (provisioningFails) throw const ClipControlException('control_timeout');
    provisioned = true;
    automatic = true;
    scope = _scope;
    return {'ok': true};
  }, () => 20);
  WifiTransferController model(_Management service, String id) {
    final m = WifiTransferController(id,
        getControl: () => online ? control : null,
        management: service,
        account: service.account);
    addTearDown(m.dispose);
    return m;
  }
}

Future<String?> _approve() async => '123456';

void main() {
  Future<WifiTransferController> library(
      WidgetTester tester, _Management api, _AudioPlayer player) async {
    final id = api.account;
    final clip = _Clip()..provisioned = true;
    api
      ..authorized = true
      ..issuedScope = _scope;
    final m = WifiTransferController(id,
        getControl: () => clip.control, management: api, account: id);
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(api.metadata, isEmpty);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          wifiTransferControllerProvider(id).overrideWith((ref) => m),
          clipAudioPlayerFactoryProvider.overrideWithValue(() => player),
        ],
        child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: ClipLibraryPage(deviceId: id))));
    await tester.pumpAndSettle();
    return m;
  }

  testWidgets(
      'cloud rows show each session duration over one metadata-only channel',
      (tester) async {
    final api = _Management('duration')..historyCount = 2;
    final player = _AudioPlayer();
    final m = await library(tester, api, player);
    expect(find.textContaining('1:01:22'), findsOneWidget);
    expect(find.textContaining('00:37'), findsOneWidget);
    expect(api.channels, hasLength(1));
    expect(api.channels.single.closed, isTrue);
    expect(api.metadata, ['20260101010000', '20260101009999']);
    await m.refresh();
    await tester.pumpAndSettle();
    expect(api.metadata, hasLength(2));
    expect(player.starts, 0);
    expect(api.requests, 0);
  });

  testWidgets('list durations need no extra TLS requests or media channels',
      (tester) async {
    final api = _Management('inline-duration')
      ..historyCount = 2
      ..listDurations = true;
    final m = await library(tester, api, _AudioPlayer());
    expect(find.textContaining('1:01:22'), findsOneWidget);
    expect(find.textContaining('00:37'), findsOneWidget);
    await m.refresh();
    await tester.pumpAndSettle();
    expect(api.channels, isEmpty);
    expect(api.metadata, isEmpty);
    expect(api.requests, 0);
  });

  testWidgets('live cloud row grows, then becomes one saved recording',
      (tester) async {
    final api = _Management('live-library')
      ..supportsLive = true
      ..liveAllowed = true
      ..liveMs = 3020;
    final m = await library(tester, api, _AudioPlayer());
    expect(find.textContaining('Recording now'), findsOneWidget);
    expect(find.textContaining('00:03'), findsOneWidget);
    expect(api.metadata, isEmpty);
    api.liveMs = 6040;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('00:06'), findsOneWidget);
    expect(find.byTooltip('Play recording'), findsOneWidget);
    api.liveMs = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('Recording now'), findsNothing);
    expect(find.textContaining('Saved'), findsOneWidget);
    expect(find.textContaining('1:01:22'), findsOneWidget);
    expect(m.history, hasLength(1));
    expect(api.metadata, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    final calls = api.historyCalls;
    await tester.pump(const Duration(seconds: 6));
    expect(api.historyCalls, calls);
  });

  test('player pins the live WAV representation selected at play time',
      () async {
    final api = _Management('pin')..liveMs = 2000;
    final source = await ClipAudioSource.prepare(
        api, _device, _scope, '20260101010000', () => true);
    expect(source.bytes, 64044);
    expect(source.args['snapshot_bytes'], 64044);
    expect(source.args['snapshot_id'], 'ab' * 12);
    source.close();
  });

  testWidgets(
      'ordinary upload appears from an empty library with live off, '
      'opens before its first frame and becomes one saved row', (tester) async {
    final api = _Management('upload-library')
      ..supportsLive = true
      ..liveAllowed = false
      ..historyCount = 0;
    final player = _AudioPlayer();
    final m = await library(tester, api, player);
    expect(find.text('No cloud recordings yet'), findsOneWidget);
    api
      ..historyCount = 1
      ..uploading = true
      ..liveMs = 0
      ..preparing = 1;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('Uploading'), findsOneWidget);
    expect(find.textContaining('0.0 KB'), findsNothing);
    expect(api.metadata, isEmpty);
    await tester.tap(find.byTooltip('Play recording'));
    await tester.pump();
    expect(player.starts, 0);
    api.liveMs = 5240;
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(player.starts, 1);
    expect(player.playing, isTrue);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(player.stops, 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('00:05'), findsOneWidget);
    expect(find.textContaining('Uploading'), findsOneWidget);
    api.waiting = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting to resume'), findsOneWidget);
    expect(find.byTooltip('Play recording'), findsOneWidget);
    api
      ..waiting = false
      ..uploading = false
      ..liveMs = null
      ..listDurations = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(m.history, hasLength(1));
    expect(find.textContaining('Saved'), findsOneWidget);
    expect(find.textContaining('Uploading'), findsNothing);
    expect(find.byTooltip('Play recording'), findsOneWidget);
    expect(api.decisions, isEmpty);
  });

  test('silent BLE status checks do not suppress a new cloud upload', () async {
    final api = _Management('parallel-library')
      ..authorized = true
      ..issuedScope = _scope
      ..historyCount = 0;
    final clip = _Clip()..provisioned = true;
    final m = clip.model(api, api.account);
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(m.canSeeCloud, isTrue);
    clip.pendingStatus = Completer<void>();
    final polling = m.refresh(silent: true);
    try {
      expect(m.busy, isTrue);
      api
        ..historyCount = 1
        ..liveMs = 5400
        ..uploading = true;
      await m.refreshLiveHistory();
      expect(m.history.single['uploading'], isTrue);
    } finally {
      clip.pendingStatus!.complete();
      await polling;
    }
  });

  testWidgets(
      'player continues at the end of a growing upload without replaying',
      (tester) async {
    final api = _Management('growing')
      ..uploading = true
      ..liveMs = 2000;
    final player = _GrowingPlayer();
    await library(tester, api, player);
    await tester.tap(find.byTooltip('Play recording'));
    await tester.pumpAndSettle();
    expect(player.positions, [Duration.zero]);
    api.liveMs = 7500;
    player.complete();
    await tester.pumpAndSettle();
    expect(player.positions, [Duration.zero, const Duration(seconds: 2)]);
    api
      ..uploading = false
      ..liveMs = null;
    player.complete();
    await tester.pumpAndSettle();
    expect(player.positions.last, const Duration(milliseconds: 7500));
    expect(player.playing, isTrue);
    player.complete();
    await tester.pumpAndSettle();
    expect(api.metadata, hasLength(3));
    expect(find.byTooltip('Replay'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'reaching the edge just before a new batch does not stop playback',
      (tester) async {
    for (final upload in [true, false]) {
      final api = _Management('between-batches-$upload')
        ..liveMs = 200
        ..uploading = upload;
      final player = _GrowingPlayer();
      await library(tester, api, player);
      await tester.tap(find.byTooltip('Play recording'));
      await tester.pumpAndSettle();
      player.complete();
      await tester.pump();
      await tester.pump();
      expect(api.metadata, hasLength(2));
      expect(find.byTooltip('Pause'), findsOneWidget);
      api.liveMs = 1600;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(
          player.positions, [Duration.zero, const Duration(milliseconds: 200)]);
      expect(api.metadata, hasLength(3));
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a paused upload reaches the preview end without ongoing polling',
      (tester) async {
    final api = _Management('stopped-upload')
      ..liveMs = 2000
      ..uploading = true
      ..waiting = true;
    final player = _GrowingPlayer();
    await library(tester, api, player);
    await tester.tap(find.byTooltip('Play recording'));
    await tester.pumpAndSettle();
    player.complete();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(find.byTooltip('Replay'), findsOneWidget);
    expect(api.metadata, hasLength(2));
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('pausing or dismissing cancels a pending preview continuation',
      (tester) async {
    for (final dismiss in [false, true]) {
      final api = _Management('cancel-edge-$dismiss')..liveMs = 3000;
      final player = _GrowingPlayer();
      await library(tester, api, player);
      await tester.tap(find.byTooltip('Play recording'));
      await tester.pumpAndSettle();
      api.hold = Completer<void>();
      api.liveMs = 6000;
      player.complete();
      await tester.pump();
      await tester.pump();
      expect(api.metadata, hasLength(2));
      await tester.tap(find.byTooltip(dismiss ? 'Close' : 'Pause'));
      await tester.pump();
      api.hold!.complete();
      await tester.pumpAndSettle();
      expect(player.positions, [Duration.zero]);
      expect(player.playing, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }
  });

  test(
      'variable-rate uploads accept empty and playable previews and pin stereo WAV',
      () async {
    final rec = <String, dynamic>{
      'session': '20261222163001',
      'live': true,
      'streaming': false,
      'uploading': true,
      'audio_bytes': 5377,
      'duration_ms': 1000,
      'updated_at_ms': 12345,
      'missing_frames': 0,
    };
    expect(ClipManagement.parseHistory([rec]).single, rec);
    final waiting = {...rec, 'waiting': true};
    expect(ClipManagement.parseHistory([waiting]).single, waiting);
    final empty = {...rec, 'duration_ms': 0, 'audio_bytes': 0};
    expect(ClipManagement.parseHistory([empty]).single, empty);
    final opened = {...empty, 'streaming': true}..remove('uploading');
    expect(ClipManagement.parseHistory([opened]).single, opened);
    final older = {...rec, 'session': '20251102120000'};
    final saved = <String, dynamic>{
      'session': '20261222183000',
      'audio_bytes': 320,
      'files': 1,
      'committed_at': 30,
      'marks': false,
    };
    final groups = <String, dynamic>{
      'previews': [waiting, older],
      'recordings': [saved],
    };
    expect(ClipManagement.parseLibrary(groups), [older, waiting, saved]);
    expect(() => ClipManagement.parseLibrary(groups, before: '20261222190000'),
        throwsA(isA<ManagementError>()));
    for (final bad in [
      {
        ...groups,
        'recordings': [older]
      },
      {
        ...groups,
        'previews': [saved]
      },
      {
        ...groups,
        'previews': [
          {...rec, 'session': saved['session']}
        ]
      },
      {...groups, 'recordings': null},
    ]) {
      expect(() => ClipManagement.parseLibrary(bad),
          throwsA(isA<ManagementError>()));
    }
    for (final bad in [
      {...rec, 'streaming': true},
      {...rec, 'uploading': 'yes'},
      {...rec, 'waiting': 1},
      {...rec, 'audio_bytes': 0},
      {...rec, 'duration_ms': 0},
      {...rec, 'duration_ms': -1},
      {...rec, 'marks': false},
    ]) {
      expect(() => ClipManagement.parseHistory([bad]),
          throwsA(isA<ManagementError>()));
    }
    final api = _Management('pin-upload')
      ..uploading = true
      ..liveMs = 1000;
    final source = await ClipAudioSource.prepare(
        api, _device, _scope, '20260101010000', () => true);
    expect(source.args['snapshot_bytes'], 64044);
    expect(source.args['snapshot_id'], 'ab' * 12);
    source.close();
  });

  testWidgets(
      'preparing media does not block the next duration; access loss closes requests',
      (tester) async {
    final api = _Management('preparing')
      ..historyCount = 2
      ..preparing = 1;
    final m = await library(tester, api, _AudioPlayer());
    expect(find.textContaining('00:37'), findsOneWidget);
    expect(find.textContaining('1:01:22'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('1:01:22'), findsOneWidget);
    api.hold = Completer<void>();
    api.historyCount = 3;
    await m.refresh();
    await tester.pump();
    expect(api.channels.last.closed, isFalse);
    api.revoked = true;
    await m.refresh();
    await tester.pump();
    expect(api.channels.last.closed, isTrue);
    api.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play recording'), findsNothing);
    expect(api.requests, 0);
  });

  testWidgets(
      'scroll and a cancelled drag keep playback; dismissing stops before animation ends',
      (tester) async {
    final api = _Management('swipe')..historyCount = 20;
    final player = _AudioPlayer();
    await library(tester, api, player);
    await tester.drag(find.byType(ListView), const Offset(0, -284));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play recording').at(1));
    await tester.pumpAndSettle();
    expect(player.playing, isTrue);
    await tester.timedDrag(find.byIcon(CupertinoIcons.waveform),
        const Offset(0, 32), const Duration(milliseconds: 520));
    await tester.pumpAndSettle();
    expect(player.stops, 0);
    expect(player.playing, isTrue);
    await tester.fling(
        find.byIcon(CupertinoIcons.waveform), const Offset(0, 365), 1600);
    await tester.pump();
    expect(player.playing, isFalse);
    expect(player.stops, 1);
    await tester.pumpAndSettle();
    expect(player.releases, 1);
    expect(find.byType(Slider), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, 182));
    await tester.pumpAndSettle();
    expect(player.stops, 1);
    expect(player.starts, 1);
  });

  testWidgets('closing while preparing cannot start a late recording',
      (tester) async {
    final api = _Management('pending-audio');
    final player = _AudioPlayer();
    await library(tester, api, player);
    api.hold = Completer<void>();
    await tester.tap(find.byTooltip('Play recording'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Preparing recording…'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    api.hold!.complete();
    await tester.pumpAndSettle();
    expect(player.starts, 0);
    expect(api.requests, 0);
  });

  testWidgets(
      'linked phones are read-only and follow the signed phone identity',
      (tester) async {
    const id = 'linked-phones';
    final api = _Management(id)
      ..shared = true
      ..authorized = true
      ..issuedScope = _scope;
    final clip = _Clip()..provisioned = true;
    final m = WifiTransferController(id,
        getControl: () => clip.control, management: api, account: id);
    await m.start();
    await tester.pumpWidget(ProviderScope(overrides: [
      wifiTransferControllerProvider(id).overrideWith((ref) => m)
    ], child: const MaterialApp(home: ClipLinkedPhonesPage(deviceId: id))));
    await tester.pumpAndSettle();
    expect(find.text('2 / 5'), findsOneWidget);
    expect(find.text('Phone 1'), findsOneWidget);
    expect(find.text('Phone 2'), findsOneWidget);
    expect(find.textContaining('Linked 2026-'), findsNWidgets(2));
    final current = find.ancestor(
        of: find.text('This phone'), matching: find.byType(ClipSettingsRow));
    expect(find.descendant(of: current, matching: find.text('Phone 2')),
        findsOneWidget);
    for (final row
        in tester.widgetList<ClipSettingsRow>(find.byType(ClipSettingsRow))) {
      expect(row.onTap, isNull);
    }
    expect(find.textContaining('Unlink'), findsNothing);
    expect(find.byType(Dismissible), findsNothing);
    expect(find.textContaining(_device), findsNothing);
    expect(api.proofs, 0);
    expect(api.issues, 0);
    expect(api.revoked, isFalse);

    // A server refusal must clear the previous list, even with a local binding.
    api.unlinked = true;
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Phone 2'), findsNothing);
    expect(find.text('This phone'), findsNothing);
    expect(find.text('This phone is not linked'), findsOneWidget);
    expect(api.revoked, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  test('only show complete phone lists for the requested recorder', () async {
    final service = _Management('phone-list')
      ..shared = true
      ..authorized = true
      ..issuedScope = _scope;
    final m = (_Clip()..provisioned = true).model(service, 'phone-list');
    await m.start();
    final grant = m.serverGrant;
    final five =
        List.generate(5, (i) => {'linked_at': 1768083600, 'current': i == 4});
    m.serverGrant = {...grant, 'phone_count': 5, 'linked_phones': five};
    expect(m.linkedPhones!.entries.length, 5);
    expect(m.linkedPhones!.entries.last.current, isTrue);
    for (final bad in [
      {...grant, 'device': '0000000000000000'},
      {...grant, 'phone_count': 1},
      {
        ...grant,
        'phone_count': 6,
        'linked_phones': [...five, five.first]
      },
      {
        ...grant,
        'linked_phones': [five.first, five.first]
      },
      {
        ...grant,
        'linked_phones': [five.last, five.last]
      },
      {
        ...grant,
        'linked_phones': [
          five.first,
          {'linked_at': 0, 'current': true}
        ]
      },
      {
        ...grant,
        'linked_phones': [
          five.first,
          {'linked_at': 3, 'current': true}
        ]
      },
      {
        ...grant,
        'linked_phones': [
          five.first,
          {'linked_at': 1768083600, 'current': 1}
        ]
      },
      {
        ...grant,
        'linked_phones': [five.first, null]
      },
      {...grant, 'linked_phones': null},
      {...grant, 'link_required': true},
    ]) {
      m.serverGrant = bad;
      expect(m.linkedPhones, isNull);
    }
    m.serverGrant = {'phone_count': 0, 'phone_limit': 5, 'linked_phones': []};
    expect(m.linkedPhones!.entries, isEmpty);
  });

  test(
      'a second paired phone verifies the installed grant and leaves without erasing it',
      () async {
    final service = _Management('second-phone')..unlinked = true;
    final clip = _Clip()..provisioned = true;
    final model = clip.model(service, 'same-clip');
    await model.start();
    expect(model.linkRequired, isTrue);
    expect(model.canLink, isTrue);
    expect(model.canSeeCloud, isFalse);
    expect(await model.linkPhone(() async => null), isFalse);
    expect(service.proofs, 0);
    expect(await model.linkPhone(_approve), isTrue);
    expect(service.proofs, 1);
    expect(service.issues, 0);
    expect(clip.batches, 0);
    expect(clip.activated, isTrue);
    expect(model.canSeeCloud, isTrue);
    expect(model.history, isNotEmpty);
    expect(await model.hasStoredBinding(), isTrue);
    expect(await model.revoke(_approve), isTrue);
    expect(await model.hasStoredBinding(), isFalse);
    expect(clip.provisioned, isTrue);
    expect(model.canSeeCloud, isFalse);
  });

  test('phone link with no Wi-Fi verifies the existing grant via Bluetooth',
      () async {
    final service = _Management('another-phone')..unlinked = true;
    final clip = _Clip()
      ..provisioned = true
      ..hasWifi = false
      ..snapshot = {'relay_ready': false, 'relay_verified': false};
    final model = clip.model(service, 'phone-link');
    await model.start();
    expect(model.canLink, isTrue);
    var offers = 0;
    Future<void> viaPhone(
        ClipTarget target, String device, Future<void> Function() check) async {
      offers++;
      expect(target.matches(_ip, _port), isTrue);
      expect(device, _device);
      expect(clip.activated, isFalse);
      expect(service.proofs, 0);
      await check();
      expect(service.proofs, 1);
    }

    expect(
        await model.linkPhone(() async => null, viaPhone: viaPhone), isFalse);
    expect(offers, 0);
    expect(await model.linkPhone(_approve), isFalse);
    expect(clip.activated, isFalse);
    expect(service.proofs, 0);
    expect(await model.linkPhone(_approve, viaPhone: viaPhone), isTrue);
    expect(offers, 1);
    expect(service.issues, 0);
    expect(clip.batches, 0);
    expect(model.canSeeCloud, isTrue);
    expect(await model.hasStoredBinding(), isTrue);
    expect(model.setupReady, isFalse);
  });

  test('a signed status restores access only to the matching recorder scope',
      () async {
    final service = _Management('same-phone')
      ..shared = true
      ..authorized = true
      ..issuedScope = _scope;
    final clip = _Clip()
      ..provisioned = true
      ..scope = '33' * 16;
    final model = clip.model(service, 'restore-remote');
    await model.start();
    expect(model.canSeeCloud, isFalse);
    clip.scope = _scope;
    await model.refresh();
    expect(model.canSeeCloud, isTrue);
    expect(await model.hasStoredBinding(), isTrue);
    expect(service.issues, 0);
  });

  test('first setup installs and reads back the selected host with the grant',
      () async {
    final api = _Management('new-domain', host: 'clip.example.test');
    final clip = _Clip()..hostname = '';
    final m = clip.model(api, 'first-with-name');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(clip.hostname, api.host);
    expect(m.needsServiceSync, isFalse);
    clip
      ..hostname = 'old.example.test'
      ..ignoreHost = true;
    await m.refresh();
    expect(m.needsServiceSync, isTrue);
    expect(await m.bind(_ip, _port, _approve, rotate: false), isFalse);
    expect(m.error, 'scope_changed');
  });

  test(
      'never installs a custom DNS grant on firmware that cannot store the name',
      () async {
    final api = _Management('old-fw', host: 'clip.example.test');
    final clip = _Clip();
    final m = clip.model(api, 'before-update');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isFalse);
    expect(m.error, 'dns_update_required');
    expect(api.issues, 0);
    expect(clip.batches, 0);
    expect(clip.commands, isNot(contains('AT+OWN')));
  });

  test(
      'changing the domain on the same service syncs when idle without rotating the grant',
      () async {
    const name = 'next.example.test';
    final api = _Management('dns-change', host: name)
      ..shared = true
      ..authorized = true
      ..renewable = true
      ..issuedScope = _scope
      ..approvedHost = name;
    final clip = _Clip()
      ..provisioned = true
      ..hostname = 'first.example.test'
      ..count = 2
      ..streaming = true;
    final m = clip.model(api, 'migrated-device');
    await m.start();
    expect(m.needsServiceSync, isTrue);
    expect(api.routeRequests, 0);
    clip.streaming = false;
    await m.refresh(silent: true);
    expect(m.needsServiceSync, isFalse);
    expect(clip.hostname, name);
    expect(m.status['queued'], 2);
    expect(m.canUpload, isTrue);
    await m.refresh();
    expect(api.routeRequests, 1);
    expect(api.issues, 0);
    expect(clip.commands, isNot(contains('AT+OWN')));
  });

  test(
      'an unrelated service, mismatched proof or lost BLE link cannot change the saved host',
      () async {
    const name = 'new.example.test';
    final api = _Management('dns-refused', host: name)
      ..shared = true
      ..authorized = true
      ..renewable = true
      ..issuedScope = _scope
      ..approvedHost = 'other.example.test';
    final clip = _Clip()
      ..provisioned = true
      ..hostname = 'first.example.test';
    final m = clip.model(api, 'no-route-write');
    await m.start();
    expect(api.routeRequests, 0);
    expect(m.canUpload, isFalse);
    api
      ..approvedHost = name
      ..responseHost = 'other.example.test';
    await m.refresh();
    expect(api.routeRequests, 1);
    expect(m.error, 'scope_changed');
    expect(m.needsServiceSync, isTrue);
    api
      ..responseHost = null
      ..onProof = () {
        clip.online = false;
        m.connectionChanged();
      };
    await m.refresh();
    expect(api.routeRequests, 2);
    expect(clip.hostname, 'first.example.test');
    expect(clip.commands, isNot(contains('apply-name')));
    expect(api.issues, 0);
  });

  test('Wi-Fi changes and status checks do not ask for a display code',
      () async {
    final clip = _Clip();
    final service = _Management('wifi-control');
    final model = clip.model(service, 'wifi-remote');
    await model.start();
    expect(
        await model.profileCommand((c) => c.putProfile('test', '0123456789')),
        isTrue);
    expect(clip.commands, contains('profile'));
    expect(clip.commands.any((s) => s.startsWith('AT+OWN')), isFalse);
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    clip.commands.clear();
    expect(await model.verifyConnection(), isTrue);
    expect(clip.activated, isTrue);
    expect(clip.commands.any((s) => s.startsWith('AT+OWN')), isFalse);
  });

  test(
      'renewal without code requires same scope, issued proof and authenticated destination',
      () async {
    final clip = _Clip();
    final service = _Management('renewal');
    final model = clip.model(service, 'renewal-remote');
    await model.start();
    expect(
        await model.bind(_ip, _port, () async => null, rotate: false), isFalse);
    expect(service.issues, 0);
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    service
      ..authorized = true
      ..renewable = true
      ..expired = true;
    await model.refresh();
    clip.commands.clear();
    Future<String?> noCode() async => throw StateError('unexpected code');
    expect(model.canRenew, isTrue);
    expect(await model.bind(_ip, _port + 1, noCode, rotate: true), isFalse);
    service.withholdProof = true;
    expect(await model.bind(_ip, _port, noCode, rotate: true), isFalse);
    expect(clip.batches, 1);
    service.withholdProof = false;
    expect(await model.bind(_ip, _port, noCode, rotate: true), isTrue);
    expect(clip.commands, contains('AT+CFG=B,R,120'));
    expect(clip.commands.any((s) => s.startsWith('AT+OWN')), isFalse);
    expect(clip.batches, 2);
    service.renewable = false;
    await model.refresh();
    expect(
        await model.bind(_ip, _port, () async => null, rotate: true), isFalse);
    expect(clip.batches, 2);
  });

  test('TLS library distinguishes growing audio from durable receipts', () {
    final live = <String, dynamic>{
      'session': '20261222163000',
      'live': true,
      'streaming': true,
      'audio_bytes': 4100,
      'duration_ms': 1000,
      'updated_at_ms': 12345,
      'missing_frames': 2,
    };
    expect(ClipManagement.parseHistory([live]).single, live);
    for (final bad in [
      {...live, 'audio_bytes': 0},
      {...live, 'duration_ms': 990},
      {...live, 'missing_frames': -1},
      {...live, 'streaming': 1},
      {...live, 'committed_at': 10},
      {...live, 'files': 1},
    ]) {
      expect(() => ClipManagement.parseHistory([bad]),
          throwsA(isA<ManagementError>()));
    }
  });

  test('TLS library accepts only small, ordered recording receipts', () {
    final rec = <String, dynamic>{
      'session': '20261222163000',
      'files': 2,
      'audio_bytes': 1100000,
      'duration_ms': 3725,
      'committed_at': 100,
      'marks': false,
      'persist_us': 800,
      'extra': 'ignored',
    };
    final rows = ClipManagement.parseHistory([rec]);
    expect(rows.single['files'], 2);
    expect(rows.single['duration_ms'], 3725);
    expect(rows.single.containsKey('extra'), isFalse);
    expect(ClipManagement.parseHistory(null), isEmpty);
    for (final bad in [
      [rec, rec],
      [
        {...rec, 'duration_ms': 0}
      ],
      [
        {...rec, 'duration_ms': 134217728}
      ],
      [
        {...rec, 'duration_ms': 2.5}
      ],
      [
        {...rec, 'audio_bytes': '1'}
      ],
      [
        {...rec, 'files': 0}
      ],
      [
        {...rec, 'session': 'bad'}
      ],
      [false],
      List.filled(21, rec),
    ]) {
      expect(() => ClipManagement.parseHistory(bad),
          throwsA(isA<ManagementError>()));
    }
    expect(() => ClipManagement.parseHistory([rec], before: '20261222163000'),
        throwsA(isA<ManagementError>()));
  });

  test(
      'paired status and summaries never start a confirmation, page manually and clear on link changes',
      () async {
    final radio = _Clip();
    final api = _Management('device-only');
    final model = radio.model(api, 'private');
    await model.start();
    expect(model.supportsCatalog, isFalse);
    expect(await model.loadDevicePage(), isFalse);
    radio.catalog = true;
    await model.refresh();
    expect(model.archiveCleanup, isTrue);
    expect(model.canSeeCloud, isFalse);
    expect(radio.commands, isNot(contains('AT+LS?')));
    expect(await model.loadDevicePage(), isTrue);
    expect(model.onDevice, hasLength(4));
    expect(model.moreDevice, isTrue);
    final count = radio.commands.length;
    await model.refresh(silent: true);
    expect(
        radio.commands.skip(count).any((c) => c.startsWith('AT+LS')), isFalse);
    expect(await model.loadDevicePage(more: true), isTrue);
    expect(model.onDevice, hasLength(5));
    expect(model.moreDevice, isFalse);
    expect(radio.commands, isNot(contains('AT+DOWNLOAD')));
    expect(radio.commands.where((s) => s.startsWith('AT+OWN')), isEmpty);
    await model.refresh();
    expect(model.onDevice, hasLength(5));
    radio.catalogWait = Completer<void>();
    final result = model.loadDevicePage();
    await Future<void>.delayed(Duration.zero);
    expect(radio.commands.last, 'AT+LS?');
    radio.online = false;
    model.connectionChanged();
    radio.catalogWait!.complete();
    expect(await result, isFalse);
    expect(model.catalogRead, isFalse);
    expect(model.onDevice, isEmpty);
    await Future<void>.delayed(Duration.zero);
  });

  for (final width in [320.0, 390.0, 430.0]) {
    testWidgets(
        'library $width pt offers one play action for each cloud recording',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 720);
      addTearDown(tester.view.reset);
      final id = 'library-$width';
      final radio = _Clip()..provisioned = true;
      final api = _Management(id)
        ..authorized = true
        ..issuedScope = _scope;
      final m = WifiTransferController(id,
          getControl: () => radio.online ? radio.control : null,
          management: api,
          account: api.account);
      await m.start();
      expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
      await tester.pumpWidget(ProviderScope(overrides: [
        wifiTransferControllerProvider(id).overrideWith((ref) => m),
      ], child: MaterialApp(home: ClipLibraryPage(deviceId: id))));
      await tester.pumpAndSettle();
      expect(find.textContaining('Saved'), findsOneWidget);
      expect(find.byIcon(Icons.download), findsNothing);
      expect(find.byTooltip('Play recording'), findsOneWidget);
      expect(find.text('On Clip'), findsNothing);
      expect(find.text('Cloud'), findsNothing);
      radio.catalog = true;
      radio.owner = false;
      await m.refresh();
      await tester.pumpAndSettle();
      expect(find.text('View recordings on Clip'), findsNothing);
      expect(radio.commands.where((c) => c.startsWith('AT+LS')), isEmpty);
      radio.online = false;
      m.connectionChanged();
      await tester.pumpAndSettle();
      expect(m.canSeeCloud, isTrue);
      expect(m.history, hasLength(1));
      expect(find.textContaining('Saved'), findsOneWidget);
      expect(find.byTooltip('Play recording'), findsOneWidget);
      expect(m.onDevice, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test(
      'first use starts empty, requires a fresh display code and never requests a previous scope',
      () async {
    final radio = _Clip()
      ..provisioned = true
      ..scope = 'ab' * 16;
    final api = _Management('fresh-installation');
    final model = radio.model(api, 'new-device');
    await model.start();
    expect(model.matchesAccount, isFalse);
    expect(model.jobs, isEmpty);
    expect(model.history, isEmpty);
    expect(
        await model.bind(_ip, _port, () async => null, rotate: false), isFalse);
    expect(api.issues, 0);
    var prompts = 0;
    final before = radio.commands.where((cmd) => cmd == 'AT+OWN').length;
    expect(
        await model.bind(
            _ip,
            _port,
            () async =>
                prompts++ == 0 ? requestAnotherClipCode : await _approve(),
            rotate: false),
        isTrue);
    expect(prompts, 2);
    expect(radio.commands.where((cmd) => cmd == 'AT+OWN').length - before, 3);
    expect(api.issues, 1);
    expect(api.rotated, isNull);
    expect(radio.batches, 1);
    expect(model.pendingForClip, isTrue);
    expect(model.history, isEmpty);
    expect(model.automaticEnabled, isTrue);
    final other = radio.model(_Management('other-installation'), 'new-device');
    await other.start();
    expect(other.matchesAccount, isFalse);
    expect(other.jobs, isEmpty);
  });

  test('full server leaves device untouched and allows a later setup',
      () async {
    final radio = _Clip()
      ..provisioned = true
      ..scope = 'bc' * 16;
    final api = _Management('device-limit')..atCapacity = true;
    final model = radio.model(api, 'device-limit');
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isFalse);
    expect(model.error, 'device_limit');
    expect(model.matchesAccount, isFalse);
    expect(model.history, isEmpty);
    expect(radio.batches, 0);
    expect(radio.scope, 'bc' * 16);
    expect(api.revoked, isFalse);
    api.atCapacity = false;
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(model.pendingForClip, isTrue);
    expect(api.issues, 2);
    expect(radio.batches, 1);
  });

  test('Bluetooth-only setup needs a current relay and a verified cloud grant',
      () async {
    final clip = _Clip()
      ..hasWifi = false
      ..hasLive = true
      ..snapshot = {
        'relaying': false,
        'relay_ready': false,
        'relay_verified': false,
      };
    final api = _Management('phone-setup')..supportsLive = true;
    final model = clip.model(api, 'phone-only');
    await model.start();
    expect(model.wifiReady, isFalse);
    expect(model.setupReady, isFalse);
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(model.pendingForClip, isTrue);
    expect(model.setupReady, isFalse);
    api.authorized = true;
    clip.activated = true;
    clip.snapshot = {...clip.snapshot, 'joined': false, 'relay_ready': true};
    await model.refresh();
    expect(model.setupReady, isFalse);
    clip.snapshot = {...clip.snapshot, 'relay_verified': true};
    await model.refresh();
    expect(await model.verifySetup(), isTrue);
    expect(model.wifiReady, isFalse);
    expect(model.canEnableLive, isTrue);
    expect(await model.enableLive(_approve), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(await model.disableLive(_approve), isTrue);
    expect(await model.enableLive(_approve), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(model.cloudAllowsLive && model.liveEnabled, isTrue);
    expect(model.profiles, isEmpty);
    clip.snapshot = {...clip.snapshot, 'relay_ready': false};
    expect(await model.verifySetup(), isFalse);
    clip.snapshot = {
      ...clip.snapshot,
      'relay_ready': true,
      'authorized': false
    };
    await model.refresh();
    expect(model.setupReady, isFalse);
  });

  test('new Clip setup requires a proven network and an active, matching grant',
      () async {
    final clip = _Clip();
    final api = _Management('setup-gate');
    final m = clip.model(api, 'adding');
    await m.start();
    expect(m.wifiReady, isFalse);
    expect(m.setupReady, isFalse);
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(await m.verifyConnection(), isTrue);
    expect(m.wifiReady, isTrue);
    expect(m.setupReady, isFalse);
    api.authorized = true;
    await m.refresh();
    expect(m.setupReady, isTrue);
    clip.snapshot = {'server': '192.0.2.42'};
    await m.refresh();
    expect(m.setupReady, isFalse);
    clip.snapshot = {'authorized': false};
    await m.refresh();
    expect(m.setupReady, isFalse);
    clip.snapshot = {};
    await m.refresh();
    api.revoked = true;
    expect(await m.verifySetup(), isFalse);
    expect(m.setupReady, isFalse);
    clip.online = false;
    await m.refresh();
    expect(m.wifiReady, isFalse);
    expect(m.setupReady, isFalse);
  });

  testWidgets('iOS distinguishes checks, receipts, pending and failed uploads',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);
    final clip = _Clip()
      ..count = 12
      ..catalog = true
      ..activated = true
      ..automatic = true
      ..snapshot = {'queued': 0};
    final service = _Management('summary')
      ..authorized = true
      ..issuedScope = _scope;
    final model = WifiTransferController('summary',
        getControl: () => clip.control,
        management: service,
        account: service.account);
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    clip.commands.clear();
    await model.refresh();
    await tester.pumpWidget(ProviderScope(overrides: [
      wifiTransferControllerProvider('summary').overrideWith((ref) => model),
    ], child: const MaterialApp(home: WifiTransferPage(deviceId: 'summary'))));
    await tester.pumpAndSettle();
    expect(find.text('Cloud uploads'), findsOneWidget);
    expect(find.text('Connection verified'), findsOneWidget);
    for (final title in [
      'Complete',
      'More jobs',
      'Previous',
      'Wi-Fi networks',
      'Recordings',
      'Send all pending recordings',
      'Recording uploaded'
    ]) {
      expect(find.text(title), findsNothing);
    }
    expect(clip.commands, isNot(contains('AT+UP')));
    Future<void> show(UploadInfo status) async {
      clip.snapshot = status;
      await model.refresh();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await show({'persisted': true, 'done': 512, 'total': 512, 'queued': 0});
    expect(find.text('Recording uploaded'), findsOneWidget);
    await show({'persisted': true, 'done': 512, 'total': 512, 'queued': 3});
    expect(find.text('3 recordings pending'), findsOneWidget);
    expect(find.text('Recording uploaded'), findsNothing);
    expect(find.text('Retry upload'), findsNothing);
    await show({
      'queued': 2,
      'active': true,
      'phase': 'sending',
      'done': 256,
      'total': 512,
      'bps': 100000
    });
    expect(find.text('Uploading recording'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    clip
      ..hasLive = true
      ..enabled = true;
    final tail = {
      'queued': 1,
      'active': true,
      'session': '20261222120001',
      'phase': 'sending',
      'done': 0,
      'total': 8200,
    };
    await show(tail);
    expect(find.text('Finishing live upload'), findsOneWidget);
    expect(find.textContaining('92%'), findsOneWidget);
    expect(find.textContaining('0.00 /'), findsNothing);
    expect(find.text('Recording uploaded'), findsNothing);
    // Live acknowledgements stay at 92% while the archive cursor advances.
    // It may initially be lower than the scattered live coverage.
    await show({...tail, 'done': 2050});
    expect(find.textContaining('25%'), findsOneWidget);
    expect(find.textContaining('92%'), findsNothing);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .25);
    await show({...tail, 'done': 7790, 'relaying': true});
    expect(find.textContaining('95%'), findsOneWidget);
    expect(find.textContaining('92%'), findsNothing);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .95);
    await show({...tail, 'done': 8199});
    expect(find.textContaining('99%'), findsOneWidget);
    expect(find.textContaining('100%'), findsNothing);
    await show({...tail, 'done': 8200});
    expect(find.text('Waiting for confirmation'), findsOneWidget);
    expect(find.text('Recording uploaded'), findsNothing);
    await show({...tail, 'phase': 'committing'});
    expect(find.text('Waiting for confirmation'), findsOneWidget);
    expect(find.textContaining('92%'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Recording uploaded'), findsNothing);
    await show({...tail, 'session': '20261222120002', 'done': 4100});
    expect(find.text('Uploading recording'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    await show({...tail, 'total': 4100});
    expect(find.text('Uploading recording'), findsOneWidget);
    clip.hasLive = false;
    await show({'queued': 2, 'phase': 'failed', 'reason': 'commit_failed'});
    expect(find.text('Retry upload'), findsOneWidget);
    expect(find.text('Recording uploaded'), findsNothing);
    expect(find.text('More jobs'), findsNothing);
    await show({'queued': 0, 'phase': 'failed', 'reason': 'wrong_password'});
    expect(find.textContaining('Wi-Fi password'), findsOneWidget);
    expect(find.text('Retry upload'), findsNothing);
    await show({
      'queued': 0,
      'cleaning': 1,
      'phase': 'failed',
      'reason': 'storage_error'
    });
    expect(find.text('Retry cleanup'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
      'iOS offers synchronization directly for a previously provisioned Clip',
      (tester) async {
    final radio = _Clip()
      ..provisioned = true
      ..scope = 'cd' * 16;
    final api = _Management('first-use-ui');
    final model = WifiTransferController('first-use-ui',
        getControl: () => radio.control, management: api, account: api.account);
    await model.start();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          wifiTransferControllerProvider('first-use-ui')
              .overrideWith((ref) => model),
        ],
        child: const MaterialApp(
            home: WifiTransferPage(deviceId: 'first-use-ui'))));
    await tester.pumpAndSettle();
    final setup = find.text('Sync service settings');
    await tester.scrollUntilVisible(setup, 240,
        scrollable: find.byType(Scrollable).first, maxScrolls: 14);
    await tester.pumpAndSettle();
    expect(find.textContaining('Phone identifier'), findsNothing);
    expect(find.textContaining('administrator'), findsNothing);
    expect(
        find.textContaining('pending and future recordings to the new server'),
        findsOneWidget);
    await tester.tap(setup);
    await tester.pumpAndSettle();
    expect(find.text('Confirm setup'), findsOneWidget);
    expect(find.textContaining('defaults to live upload'), findsOneWidget);
    expect(find.textContaining('may use cellular data'), findsOneWidget);
    expect(find.textContaining('deletes its copy after cloud verification'),
        findsOneWidget);
    expect(api.issues, 0);
    expect(radio.batches, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  },
      variant:
          const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}));

  test(
      'live opt-in requires both endpoints, compensates lost receipt and stops out of range',
      () async {
    final radio = _Clip()..hasLive = true;
    final api = _Management('live-permission')..supportsLive = true;
    final model = radio.model(api, 'live-permission');
    await model.start();
    expect(model.canEnableLive, isFalse);
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    api.authorized = true;
    await model.refresh();
    expect(model.automaticEnabled, isTrue);
    expect(model.canEnableLive, isTrue);
    expect(await model.enableLive(() async => null), isFalse);
    expect(api.decisions, isEmpty);
    radio.failLive = true;
    expect(await model.enableLive(_approve), isFalse);
    expect(api.decisions, [true, false]);
    await Future<void>.delayed(Duration.zero);
    expect(model.error, 'control_timeout');
    expect(model.cloudAllowsLive, isFalse);
    radio.failLive = false;
    expect(await model.enableLive(_approve), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(model.liveEnabled, isTrue);
    expect(model.cloudAllowsLive, isTrue);
    radio.online = false;
    await model.refresh();
    expect(model.connected, isFalse);
    expect(model.canDisableLive, isTrue);
    expect(
        await model.disableLive(() async => fail('BLE unavailable')), isTrue);
    expect(api.liveAllowed, isFalse);
    expect(radio.enabled, isTrue);
    radio.online = true;
    await model.refresh();
    expect(await model.disableLive(_approve), isTrue);
    expect(radio.enabled, isFalse);
    expect(radio.automatic, isTrue);
  });

  test(
      'live cannot start if ownership prompt outlives grant, stopping live keeps file uploads on',
      () async {
    final radio = _Clip()..hasLive = true;
    final api = _Management('live-loss')..supportsLive = true;
    final model = radio.model(api, 'live-loss');
    await model.start();
    await model.bind(_ip, _port, _approve, rotate: false);
    api.authorized = true;
    radio.automatic = true;
    await model.refresh();
    expect(
        await model.enableLive(() async {
          api.authorized = false;
          return '123456';
        }),
        isFalse);
    expect(api.decisions, isEmpty);
    api.authorized = true;
    await model.refresh();
    expect(await model.enableLive(_approve), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(await model.disableLive(_approve), isTrue);
    expect(radio.automatic, isTrue);
    expect(radio.enabled || api.liveAllowed, isFalse);
    expect(api.decisions, [true, false]);
  });

  Future<void> confirmLiveCode(WidgetTester tester) async {
    // The upload guard animates until the verification sheet closes.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('confirm-clip-code')));
    await tester.pumpAndSettle();
  }

  final liveRow = find.byKey(const ValueKey('clip-live-switch'));
  final liveThumb = find.descendant(of: liveRow, matching: find.byType(Switch));

  Future<({WifiTransferController model, _Clip clip, _Management api})>
      stopFromRightSwitch(WidgetTester tester, String id,
          {bool wifi = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final clip = _Clip()
      ..catalog = true
      ..hasWifi = wifi
      ..snapshot = {
        if (!wifi) ...{
          'relaying': false,
          'relay_ready': true,
          'relay_verified': true,
          'joined': false,
          'profile': -1,
        }
      }
      ..activated = true
      ..hasLive = true
      ..provisioned = true
      ..automatic = true
      ..enabled = true;
    final api = _Management(id)
      ..shared = true
      ..issuedScope = _scope
      ..authorized = true
      ..supportsLive = true
      ..liveAllowed = true;
    final model = WifiTransferController(id,
        getControl: () => clip.online ? clip.control : null,
        management: api,
        account: id);
    await model.start();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          wifiTransferControllerProvider(id).overrideWith((ref) => model),
        ],
        child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: WifiTransferPage(deviceId: id))));
    await tester.pumpAndSettle();
    await tester.ensureVisible(liveThumb);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    await tester.tap(liveThumb);
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isFalse);
    expect(model.automaticEnabled, isTrue);
    expect(model.cloudAllowsLive, isFalse);
    expect(model.liveEnabled, isFalse);
    return (model: model, clip: clip, api: api);
  }

  testWidgets('iOS live switch can be re-enabled on the right after stopping',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-right');
    await tester.tap(liveThumb);
    await tester.pumpAndSettle();
    expect(find.text('Enable live upload'), findsOneWidget);
    await tester.tap(find.text('Enable and verify'));
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    expect(f.model.cloudAllowsLive && f.model.liveEnabled, isTrue);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS live switch reopens with zero saved Wi-Fi networks',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-no-wifi', wifi: false);
    expect(f.model.profiles, isEmpty);
    expect(f.model.wifiReady, isFalse);
    await tester.tap(liveThumb);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable and verify'));
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    expect(f.api.decisions, [false, true]);
    expect(f.model.profiles, isEmpty);
    expect(f.clip.commands, isNot(contains('profile')));
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS live switch never starts on a replacement BLE connection',
      (tester) async {
    final f =
        await stopFromRightSwitch(tester, 'live-link-change', wifi: false);
    final pending = f.clip.pendingStatus = Completer<void>();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    await tester.tap(liveThumb);
    await tester.pump();
    f.model.connectionChanged();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Enable live upload'), findsNothing);
    expect(f.api.decisions, [false]);
    expect(f.clip.enabled, isFalse);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
      'iOS status polling yields to the relay while the screen is locked',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'locked-status', wifi: false);
    final queries = f.clip.liveQueries;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 3));
    final whileLocked = f.clip.liveQueries;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(whileLocked, queries);
    expect(f.clip.liveQueries, greaterThan(queries));
    expect(f.api.decisions, [false]);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS live switch accepts a tap during background status refresh',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-poll');
    final pending = f.clip.pendingStatus = Completer<void>();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(f.model.busy && !f.model.showingProgress, isTrue);
    await tester.tap(liveThumb);
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Enable live upload'), findsOneWidget);
    await tester.tap(find.text('Enable and verify'));
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS live switch rechecks a stale Wi-Fi probe before enabling',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-probe');
    f.clip.snapshot = {'active': true, 'phase': 'joining', 'wifi_probe': true};
    await f.model.refresh();
    await tester.pump();
    expect(f.model.probingWifi, isTrue);
    f.clip.snapshot = {};
    await tester.tap(liveThumb);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Enable live upload'), findsOneWidget);
    await tester.tap(find.text('Enable and verify'));
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS live switch keeps verification open across a poll deadline',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-deadline');
    await tester.tap(liveThumb);
    await tester.pumpAndSettle();
    final pending = f.clip.pendingStatus = Completer<void>();
    await tester.pump(const Duration(seconds: 17));
    await tester.tap(find.text('Enable and verify'));
    await tester.pump();
    pending.complete();
    await confirmLiveCode(tester);
    expect(tester.widget<Switch>(liveThumb).value, isTrue);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
      'iOS live switch explains an ongoing Wi-Fi probe without enabling',
      (tester) async {
    final f = await stopFromRightSwitch(tester, 'live-busy');
    f.clip.snapshot = {'active': true, 'phase': 'joining', 'wifi_probe': true};
    await f.model.refresh();
    await tester.pump();
    await tester.tap(liveThumb);
    await tester.pump();
    expect(find.descendant(of: liveRow, matching: find.textContaining('Wi-Fi')),
        findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(f.model.canEnableLive, isFalse);
    expect(f.api.decisions, [false]);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
      'upload settings show only the live switch and require confirmation',
      (tester) async {
    final radio = _Clip()
      ..hasLive = true
      ..automatic = true
      ..provisioned = true;
    final api = _Management('live-ui')
      ..authorized = true
      ..supportsLive = true
      ..issuedScope = _scope;
    final model = WifiTransferController('memora-ui',
        getControl: () => radio.control, management: api, account: api.account);
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          wifiTransferControllerProvider('memora-ui')
              .overrideWith((ref) => model),
        ],
        child:
            const MaterialApp(home: WifiTransferPage(deviceId: 'memora-ui'))));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('clip-live-switch'));
    await tester.scrollUntilVisible(toggle, 300,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('92 / 100 frames'), findsNothing);
    expect(find.text('Upload new recordings automatically'), findsNothing);
    expect(find.byKey(const ValueKey('clip-auto-uploads')), findsNothing);
    expect(find.byType(SwitchListTile), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Enable live upload'), findsOneWidget);
    expect(find.textContaining('firmware 1.4.9 or later'), findsOneWidget);
    expect(find.textContaining('disables enhanced noise'), findsNothing);
    expect(api.decisions, isEmpty);
    expect(radio.enabled, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'login expiry hides the queue, automatic uploads have no off switch',
      (tester) async {
    final radio = _Clip()..count = 1;
    final service = _Management('login-expiry');
    final model = WifiTransferController('expiring',
        getControl: () => radio.control,
        management: service,
        account: service.account);
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    service.authorized = true;
    radio.automatic = true;
    await model.refresh();
    expect(model.jobs, hasLength(1));
    service.loginExpired = true;
    await model.refresh(silent: true);
    expect(model.loggedIn, isFalse);
    expect(model.jobs, isEmpty);
    expect(model.history, isEmpty);
    expect(model.canUpload, isFalse);

    await tester.pumpWidget(ProviderScope(overrides: [
      wifiTransferControllerProvider('expiring').overrideWith((ref) => model),
    ], child: const MaterialApp(home: WifiTransferPage(deviceId: 'expiring'))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Automatic upload is on.'), findsOneWidget);
    expect(find.byKey(const ValueKey('clip-auto-uploads')), findsNothing);
    expect(find.text('Upload new recordings automatically'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.text('Pending uploads  0'), findsNothing);
    expect(find.text('Pending uploads  1'), findsNothing);
    expect(model.jobs, isEmpty);
    expect(radio.automatic, isTrue);
    expect(service.issues, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('offline live control requires the same local account, Clip and scope',
      () async {
    final radio = _Clip()..hasLive = true;
    final service = _Management('linked-offline');
    final m = radio.model(service, 'linked');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    radio.enabled = true;
    service.loginExpired = true;
    await m.refresh();
    expect(await m.disableLive(() async => null), isFalse);
    final other =
        radio.model(_Management('other')..loginExpired = true, 'linked');
    await other.start();
    expect(other.canDisableLive, isFalse);
    expect(await other.disableLive(_approve), isFalse);
    expect(
        await m.disableLive(() async {
          radio.scope = 'ee' * 16;
          return _approve();
        }),
        isFalse);
    expect(m.error, 'scope_changed');
    expect(radio.automatic, isTrue);
    expect(radio.enabled, isTrue);
  });

  testWidgets(
      'pending grant guides the user to activation without another issue',
      (tester) async {
    final radio = _Clip();
    final service = _Management('activate');
    final model = WifiTransferController('pending',
        getControl: () => radio.control,
        management: service,
        account: service.account);
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    await tester.pumpWidget(ProviderScope(overrides: [
      wifiTransferControllerProvider('pending').overrideWith((ref) => model),
    ], child: const MaterialApp(home: WifiTransferPage(deviceId: 'pending'))));
    await tester.pumpAndSettle();
    final activate = find.text('Verify and activate');
    expect(activate, findsOneWidget);
    expect(find.text('Renew DTLS key and keep queue'), findsNothing);
    await Scrollable.ensureVisible(tester.element(activate), alignment: 0.4);
    await tester.pumpAndSettle();
    radio.commands.clear();
    await tester.tap(activate);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(radio.commands.any((s) => s.startsWith('AT+OWN')), isFalse);
    expect(service.issues, 1);
    expect(radio.activated, isTrue,
        reason: '${model.error}, ${radio.commands}');
    service.authorized = true;
    await model.refresh();
    await tester.pumpAndSettle();
    expect(activate, findsNothing);
    expect(find.text('Active'), findsOneWidget);
    final details = find.text('Connection and speed details');
    await Scrollable.ensureVisible(tester.element(details), alignment: 0.4);
    await tester.pumpAndSettle();
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.text('117 ms'), findsOneWidget);
    expect(find.text('13532 ms'), findsOneWidget);
    // An earlier completed job must not turn a test into a speed result.
    expect(find.text('Stable goodput'), findsNothing);
    expect(
        find.text('No recording receipt for this operation.'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('metrics cannot cross an autonomous recording or queue change',
      () async {
    final radio = _Clip();
    final api = _Management('metrics');
    final m = radio.model(api, 'metrics-peer');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    api.authorized = true;
    radio.activated = true;
    await m.refresh();
    expect(await m.readMetrics(), isNotNull);
    radio.changeDuringRead = true;
    expect(await m.readMetrics(), isNull);
    expect(m.error, 'busy');
    await m.refresh();
    expect(m.jobs, hasLength(1));
  });

  test('1.0 exposes upgrade only and never starts a legacy transfer', () async {
    final radio = _Clip()..legacy = true;
    final m = radio.model(_Management('A'), 'older');
    await m.start();
    expect(m.unsupported, isTrue);
    expect(m.canManage, isFalse);
    expect(radio.commands, ['AT+UP?']);
  });

  test(
      'ownership comes before issuance, scope validation, activation, queue paging and revocation',
      () async {
    final radio = _Clip();
    final service = _Management('user');
    final m = radio.model(service, 'selected');
    await m.start();
    expect(m.loggedIn, isTrue);
    expect(m.canUpload, isFalse);
    expect(m.profiles, ['AP']);
    expect(await m.bind('127.0.0.1', _port, _approve, rotate: false), isFalse);
    expect(await m.bind(_ip, _port, () async => null, rotate: false), isFalse);
    expect(service.issues, 0);
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(m.pendingForClip, isTrue);
    expect(m.canUpload, isTrue);
    expect(m.history, isEmpty);
    expect(radio.batches, 1);
    expect(await m.command(_approve, (c) => c.test()), isTrue);
    service.authorized = true;
    radio.count = 11;
    await m.refresh();
    expect(m.jobs.length, 8);
    expect(m.jobs.first['index'], 10);
    expect(m.hasMoreJobs, isTrue);
    await m.moreJobs();
    expect(m.jobs.length, 3);
    expect(m.jobs.last['index'], 0);
    await m.moreJobs(previous: true);
    expect(m.jobs.length, 8);
    expect(m.history.length, 1);
    expect(await m.bind(_ip, _port, _approve, rotate: true), isTrue);
    expect(service.rotated, _scope);
    expect(await m.revoke(_approve), isTrue);
    expect(service.revoked, isTrue);
    expect(radio.provisioned, isFalse);
    expect(m.history, isEmpty);
    expect(m.jobs, isEmpty);
    expect(await m.hasStoredBinding(), isFalse);
  });

  test(
      'switching either controller identity or app account isolates the existing queue',
      () async {
    final radio = _Clip()..count = 1;
    final service = _Management('first');
    final a = radio.model(service, 'isolation');
    await a.start();
    expect(await a.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(a.jobs, hasLength(1));
    await a.logout();
    expect(a.jobs, isEmpty);
    expect(a.canUpload, isFalse);
    radio.commands.clear();
    final changedUser = radio.model(_Management('first'), 'isolation');
    await changedUser.start();
    expect(changedUser.canUpload, isFalse);
    expect(changedUser.jobs, isEmpty);
    final b =
        radio.model(_Management('second')..issuedScope = _scope, 'isolation');
    await b.start();
    expect(b.canUpload, isFalse);
    expect(b.jobs, isEmpty);
    expect(radio.commands, isNot(contains('AT+UP')));
  });

  testWidgets(
      'an older upload stays playable above paginated receipts and finishes once',
      (tester) async {
    final api = _Management('backfill')
      ..historyCount = 41
      ..listDurations = true
      ..previewIndex = 25
      ..liveMs = 2400
      ..uploading = true;
    final player = _AudioPlayer();
    final model = await library(tester, api, player);
    final old = model.history.first['session'];
    expect(find.textContaining('Uploading'), findsOneWidget);
    expect(model.history, hasLength(21));
    expect(model.hasMoreHistory, isTrue);
    await tester.tap(find.byTooltip('Play recording').first);
    await tester.pumpAndSettle();
    expect(player.starts, 1);
    expect(api.metadata.single, old);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await model.moreHistory();
    await model.moreHistory();
    await tester.pumpAndSettle();
    expect(model.history, hasLength(41));
    expect(model.hasMoreHistory, isFalse);
    expect(model.history.where((r) => r['session'] == old), hasLength(1));
    api.liveMs = null;
    await model.refreshLiveHistory();
    await tester.pumpAndSettle();
    expect(find.textContaining('Uploading'), findsNothing);
    expect(model.history, hasLength(41));
    expect(model.history[25]['session'], old);
    expect(model.history[25]['live'], isNull);
    expect(model.history.map((r) => r['session']).toSet(), hasLength(41));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'loading the page where a backfill just finished replaces its preview',
      (tester) async {
    final api = _Management('backfill-race')
      ..historyCount = 26
      ..listDurations = true
      ..previewIndex = 22
      ..liveMs = 4000
      ..uploading = true;
    final model = await library(tester, api, _AudioPlayer());
    final old = model.history.first['session'];
    api.liveMs = null;
    await model.moreHistory();
    await tester.pumpAndSettle();
    expect(model.history, hasLength(26));
    expect(model.history[22]['session'], old);
    expect(model.history[22]['live'], isNull);
    expect(model.history.where((r) => r['session'] == old), hasLength(1));
    expect(model.hasMoreHistory, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  test(
      'receipt pages survive a poll and stop on an empty page; expiry pauses upload',
      () async {
    final radio = _Clip();
    final api = _Management('pages')..historyCount = 40;
    final model = radio.model(api, 'history');
    await model.start();
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    api.authorized = true;
    await model.refresh();
    expect(model.needsServerCheck, isTrue);
    expect(model.history, hasLength(20));
    expect(model.hasMoreHistory, isTrue);
    await model.moreHistory();
    await model.moreHistory();
    expect(model.history, hasLength(40));
    expect(model.hasMoreHistory, isFalse);
    await model.refresh(silent: true);
    expect(model.history, hasLength(40));
    expect(model.hasMoreHistory, isFalse);
    api.expired = true;
    await model.refresh();
    expect(model.grantExpired, isTrue);
    expect(model.canUpload, isFalse);
    expect(model.canRotate, isTrue);
    expect(model.history, isEmpty);
    expect(model.hasMoreHistory, isFalse);
    expect(await WifiTransferController.mayRestore('history', api), isFalse);
  });

  test('cold restore requires account, exact radio id and a live TLS grant',
      () async {
    final radio = _Clip();
    final api = _Management('restore');
    final model = radio.model(api, 'known');
    await model.start();
    expect(await WifiTransferController.mayRestore('known', api), isFalse);
    expect(await model.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(await WifiTransferController.mayRestore('known', api), isTrue);
    expect(await WifiTransferController.mayRestore('other', api), isFalse);
    expect(
        await WifiTransferController.mayRestore(
            'known', _Management('other')..issuedScope = _scope),
        isFalse);
    api.authorized = true;
    expect(await WifiTransferController.mayRestore('known', api), isTrue);
    api.issuedScope = 'dd' * 16;
    expect(await WifiTransferController.mayRestore('known', api), isFalse);
    api.revoked = true;
    expect(await WifiTransferController.mayRestore('known', api), isFalse);
  });

  test('revocation while entering the code blocks a queued manual retry',
      () async {
    final radio = _Clip()..count = 2;
    final api = _Management('revoked-during-dialog');
    final m = radio.model(api, 'selected');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    var sent = false;
    expect(
        await m.command(() async {
          api.revoked = true;
          return _approve();
        }, (c) async {
          sent = true;
          await c.retry(0);
        }),
        isFalse);
    expect(sent, isFalse);
    expect(m.canUpload, isFalse);
    expect(m.error, 'scope_changed');
    expect(m.jobs, isEmpty);
  });

  test('interrupted provisioning never saves a successful binding', () async {
    final radio = _Clip()..provisioningFails = true;
    final api = _Management('failed-provision');
    final m = radio.model(api, 'selected');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isFalse);
    expect(m.error, 'control_timeout');
    expect(await m.hasStoredBinding(), isFalse);
    expect(m.canUpload, isFalse);
    expect(radio.provisioned, isFalse);
    radio.provisioningFails = false;
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    expect(await m.hasStoredBinding(), isTrue);
  });

  test('offline revoke reaches TLS even with no Bluetooth', () async {
    final radio = _Clip();
    final api = _Management('offline');
    final m = radio.model(api, 'offline');
    await m.start();
    expect(await m.bind(_ip, _port, _approve, rotate: false), isTrue);
    radio.online = false;
    await m.refresh();
    expect(m.connected, isFalse);
    expect(await m.revoke(_approve), isTrue);
    expect(api.revoked, isTrue);
    expect(radio.provisioned, isTrue);
    expect(m.canUpload, isFalse);
  });

  test('a late AT response cannot populate a new connection', () async {
    final radio = _Clip()..pendingStatus = Completer();
    final m = radio.model(_Management('handoff'), 'late');
    final start = m.start();
    await Future<void>.delayed(Duration.zero);
    radio.online = false;
    m.connectionChanged();
    radio.pendingStatus!.complete();
    await start;
    await Future<void>.delayed(Duration.zero);
    expect(m.connected, isFalse);
    expect(m.profiles, isEmpty);
    expect(m.status, isEmpty);
    expect(radio.commands, ['AT+UP?']);
  });
}
