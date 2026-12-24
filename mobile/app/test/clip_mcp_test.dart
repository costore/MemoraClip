import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/auth/presentation/clip_chatgpt_page.dart';
import 'package:respeaker_app/src/features/device/data/clip_management.dart';
import 'package:respeaker_app/src/features/device/data/clip_mcp.dart';
import 'package:respeaker_app/src/features/device/data/clip_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _url = 'https://clip.example.test/mcp';
final _ticket = 'ab' * 32;

class _McpServer extends ClipManagement {
  _McpServer()
      : super(
            ClipManagement.controllerAccount, Uri.parse('tls://example.test'));
  final calls = <String>[];
  final consent = <bool>[];
  bool enabled = true, connected = false, expired = false;
  String scope = 'recordings.read', previewUrl = _url, statusUrl = _url;
  int count = 3;

  @override
  Future<dynamic> command(String name, [ManagementJson args = const {}]) async {
    calls.add(name);
    switch (name) {
      case 'mcp_status':
        return <String, dynamic>{
          'enabled': enabled,
          'connected': connected,
          if (enabled) ...{'device_count': count, 'url': statusUrl},
          if (connected) ...{
            'authorized_at': 1797316320,
            'expires_at': 1799908320
          },
        };
      case 'mcp_preview':
        expect(args, {'ticket': _ticket});
        if (expired) throw const ManagementError('expired_request');
        return <String, dynamic>{
          'client': 'ChatGPT',
          'scope': scope,
          'url': previewUrl,
          'code': '046210',
          'device_count': count,
          'expires_in': 179
        };
      case 'mcp_decide':
        expect(args['ticket'], _ticket);
        final allowed = args['allow'] as bool;
        consent.add(allowed);
        if (allowed) connected = true;
        return <String, dynamic>{'allowed': allowed};
      case 'mcp_disconnect':
        expect(args, isEmpty);
        connected = false;
        return <String, dynamic>{'connected': false};
      default:
        throw StateError('Unexpected mutation or recorder command');
    }
  }
}

void main() {
  const native = MethodChannel('cc.seeed.voice/settings');
  Future<void> screen(WidgetTester t, _McpServer api, {String? code}) async {
    final bridge =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bridge.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'scanClipAuthorization');
      return code ?? 'clip-mcp:v1:$_ticket';
    });
    addTearDown(() => bridge.setMockMethodCallHandler(native, null));
    await t.pumpWidget(ProviderScope(overrides: [
      clipServiceClientProvider(ClipManagement.controllerAccount)
          .overrideWithValue(api)
    ], child: const MaterialApp(home: ClipChatGPTPage())));
    await t.pumpAndSettle();
  }

  testWidgets('switching servers replaces the MCP URL and access status',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final first = _McpServer()..connected = true;
    final second = _McpServer()..statusUrl = 'https://new-public.test/mcp';
    final container = ProviderContainer(overrides: [
      initialClipServiceProvider
          .overrideWithValue(Uri.parse('tls://first.test')),
      clipServiceClientProvider(ClipManagement.controllerAccount)
          .overrideWith((ref) => switch (ref.watch(clipServiceProvider)?.host) {
                'first.test' => first,
                'next.test' => second,
                _ => null,
              }),
    ]);
    addTearDown(container.dispose);
    await t.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ClipChatGPTPage())));
    await t.pumpAndSettle();
    expect(find.text(_url), findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    await container.read(clipServiceProvider.notifier).save('next.test', '443');
    await t.pumpAndSettle();
    expect(find.text(_url), findsNothing);
    expect(find.text('Connected'), findsNothing);
    expect(find.text('https://new-public.test/mcp'), findsOneWidget);
    expect(find.text('Scan QR code'), findsOneWidget);
  });

  testWidgets('QR never grants recording access until explicit approval',
      (t) async {
    final api = _McpServer();
    await screen(t, api);
    expect(find.text(_url), findsOneWidget);
    await t.tap(find.text('Scan QR code'));
    await t.pumpAndSettle();
    expect(api.calls, ['mcp_status', 'mcp_preview']);
    expect(find.text('046210'), findsOneWidget);
    expect(find.textContaining(_ticket), findsNothing);
    expect(api.consent, isEmpty);
    await t.tap(find.text('Allow read-only access'));
    await t.pumpAndSettle();
    expect(api.consent, [true]);
    expect(find.text('Connected'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Disconnect ChatGPT'), 140,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Disconnect ChatGPT'));
    await t.pumpAndSettle();
    expect(api.connected, isTrue);
    await t.tap(find.text('Disconnect'));
    await t.pumpAndSettle();
    expect(api.connected, isFalse);
    expect(api.calls.where((c) => c == 'mcp_disconnect'), hasLength(1));
    expect(t.takeException(), isNull);
  });

  testWidgets('the same-phone screenshot can be declined at 320 points',
      (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final api = _McpServer();
    await screen(t, api);
    await t.scrollUntilVisible(find.text('Choose screenshot'), 140,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Choose screenshot'));
    await t.pumpAndSettle();
    expect(find.text('046210'), findsOneWidget);
    await t.tap(find.text('Deny'));
    await t.pumpAndSettle();
    expect(api.consent, [false]);
    expect(api.connected, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('a QR URL never changes the configured Clip service', (t) async {
    final api = _McpServer();
    await screen(t, api, code: 'https://example.test/approve/$_ticket');
    await t.tap(find.text('Scan QR code'));
    await t.pumpAndSettle();
    expect(api.calls, ['mcp_status']);
    expect(api.consent, isEmpty);
    expect(find.textContaining('Clip authorization QR code'), findsOneWidget);
  });

  testWidgets('expired QR has no approval and disabled server has no scanner',
      (t) async {
    final api = _McpServer()..expired = true;
    await screen(t, api);
    await t.tap(find.text('Scan QR code'));
    await t.pumpAndSettle();
    expect(api.consent, isEmpty);
    expect(find.textContaining('has expired'), findsOneWidget);
    api.enabled = false;
    await t.tap(find.byTooltip('Refresh'));
    await t.pumpAndSettle();
    expect(find.text('Scan QR code'), findsNothing);
    expect(find.text(_url), findsNothing);
  });

  test('preview rejects any change of origin, scope or ticket format',
      () async {
    final api = _McpServer();
    final service = ClipMcp(api);
    final status = await service.status();
    for (final invalid in [
      '$_ticket ',
      'clip-mcp:v1:$_ticket\n',
      'clip-mcp:v1:$_ticket/'
    ]) {
      await expectLater(
          service.preview(invalid, status), throwsA(isA<ManagementError>()));
    }
    expect(api.calls, ['mcp_status']);
    api.scope = 'recordings.write';
    await expectLater(service.preview('clip-mcp:v1:$_ticket', status),
        throwsA(isA<ManagementError>()));
    api.scope = 'recordings.read';
    api.previewUrl = 'https://elsewhere.test/mcp';
    await expectLater(service.preview('clip-mcp:v1:$_ticket', status),
        throwsA(isA<ManagementError>()));
    expect(api.consent, isEmpty);
  });
}
