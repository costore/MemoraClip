import 'dart:async';

import 'package:flutter/cupertino.dart'
    show CupertinoActivityIndicator, CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/memora.dart';
import '../../device/data/clip_management.dart';
import '../../device/data/clip_mcp.dart';
import '../../device/data/clip_service.dart';
import '../../device/presentation/clip_settings_widgets.dart';
import '../../device/presentation/upload_widgets.dart';

class ClipChatGPTPage extends ConsumerWidget {
  const ClipChatGPTPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api =
        ref.watch(clipServiceClientProvider(ClipManagement.controllerAccount));
    return _Connection(key: ObjectKey(api), api: api);
  }
}

class _Connection extends StatefulWidget {
  const _Connection({super.key, required this.api});
  final ClipManagement? api;

  @override
  State<_Connection> createState() => _ConnectionState();
}

class _ConnectionState extends State<_Connection> with WidgetsBindingObserver {
  static const _channel = MethodChannel('cc.seeed.voice/settings');
  ClipMcp? service;
  ClipMcpStatus? status;
  Timer? _timer;
  int _polls = 0;
  bool busy = false;
  String? issue;
  bool get waiting => _polls > 0 && status?.connected != true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.api case final ClipManagement client) service = ClipMcp(client);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !busy) unawaited(_load());
    if (state != AppLifecycleState.resumed) _timer?.cancel();
  }

  Future<void> _run(Future<void> Function(ClipMcp api) action) async {
    final api = service;
    if (busy || api == null) return;
    _timer?.cancel();
    setState(() {
      busy = true;
      issue = null;
    });
    try {
      await action(api);
    } on PlatformException catch (error) {
      issue = error.code == 'camera_denied'
          ? 'camera_denied'
          : error.code == 'invalid_qr'
              ? 'invalid_qr'
              : 'scan_failed';
    } on ManagementError catch (error) {
      issue = error.code;
    } catch (_) {
      issue = 'network_failed';
    } finally {
      if (mounted) {
        if (status?.connected == true || issue != null) _polls = 0;
        if (waiting &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
          _timer = Timer(const Duration(seconds: 3), () {
            _polls--;
            unawaited(_load());
          });
        }
        setState(() => busy = false);
      }
    }
  }

  Future<void> _load() => _run((api) async {
        // Clear stale access and endpoints if a server is unavailable.
        try {
          status = await api.status();
        } catch (_) {
          status = null;
          rethrow;
        }
      });

  Future<void> _scan(bool photo) => _run((api) async {
        final previous = status!;
        final t = context.clipText;
        final raw =
            await _channel.invokeMethod<String>('scanClipAuthorization', {
          'photo': photo,
          'title': t('扫描 ChatGPT 授权码', 'Scan ChatGPT authorization code'),
          'hint': t('只扫描你本人在 ChatGPT 发起的授权。',
              'Only scan a code you requested in ChatGPT.'),
        });
        if (!mounted || raw == null) return;
        final approval = await api.preview(raw, previous);
        if (!mounted) return;
        final allow = await showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) =>
                _Consent(approval: approval, replacing: previous.connected));
        if (!mounted) return;
        await api.decide(approval, allow: allow == true);
        _polls = allow == true ? 20 : 0;
        status = await api.status();
      });

  Future<void> _disconnect() => _run((api) async {
        final t = context.clipText;
        final yes = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
                  title: Text(t('断开 ChatGPT 连接？', 'Disconnect ChatGPT?')),
                  content: Text(t('ChatGPT 将无法再通过这部手机读取录音。录音文件和已关联手机都将保留。',
                      'ChatGPT will lose access through this phone. Recordings and phone links will be kept.')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(dialog, false),
                        child: Text(t('取消', 'Cancel'))),
                    TextButton(
                        onPressed: () => Navigator.pop(dialog, true),
                        child: Text(t('断开', 'Disconnect'),
                            style: const TextStyle(color: Memora.recording)))
                  ],
                ));
        if (yes != true || !mounted) return;
        await api.disconnect();
        status = null;
        _polls = 0;
        status = await api.status();
      });

  String _error(String code) {
    final t = context.clipText;
    return switch (code) {
      'invalid_qr' =>
        t('请扫描 Clip 授权二维码。', 'Scan a Clip authorization QR code.'),
      'camera_denied' => t('请在 iPhone 设置中允许相机权限，或选取二维码截图。',
          'Allow camera access in Settings or choose a screenshot.'),
      'expired_request' => t('二维码已失效，请回到 ChatGPT 重新发起连接。',
          'This code has expired. Start a new connection in ChatGPT.'),
      'scan_failed' => t('无法识别二维码，请重新扫描或选取截图。',
          'Unable to scan. Try again or choose a screenshot.'),
      'no_recorders' =>
        t('请先在这部手机上关联录音机。', 'Link a recorder on this phone first.'),
      'mcp_disabled' =>
        t('此服务器尚未启用 ChatGPT 连接。', 'ChatGPT is not enabled on this server.'),
      _ => t('暂时无法确认授权状态，请检查服务地址和网络后刷新。',
          'Unable to verify access. Check the server and connection, then refresh.'),
    };
  }

  Future<void> _copy(Uri url) async {
    await Clipboard.setData(ClipboardData(text: url.toString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.clipText('已复制 MCP 地址', 'MCP address copied')),
        duration: const Duration(seconds: 2)));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final info = status;
    final connected = info?.connected == true;
    return Scaffold(
      backgroundColor: Memora.background,
      appBar: AppBar(
          backgroundColor: Memora.background,
          title: const Text('ChatGPT'),
          actions: [
            IconButton(
                tooltip: t('刷新', 'Refresh'),
                onPressed: busy || service == null ? null : _load,
                icon: const Icon(CupertinoIcons.refresh))
          ]),
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
            children: [
              if (service == null)
                UploadNote(t('请先在「服务属性」中设置服务器。',
                    'Configure the server in Service properties first.'))
              else if (busy && info == null)
                const Padding(
                    padding: EdgeInsets.only(top: 48),
                    child: CupertinoActivityIndicator())
              else if (info != null && !info.enabled)
                ClipSettingsGroup(children: [
                  ClipSettingsRow(
                      icon: CupertinoIcons.cloud,
                      title: t('服务尚未开启', 'Service unavailable'),
                      detail: _error('mcp_disabled'))
                ]),
              if (issue != null)
                Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: UploadNote(_error(issue!), error: true)),
              if (info != null && info.enabled) ...[
                ClipSettingsGroup(
                    title: t('录音访问', 'Recording access'),
                    footer: t(
                        'ChatGPT 可读取本机当前和以后关联的录音机的云端录音，包括正在边录边传的内容。不能删除录音或更改设备设置。',
                        'ChatGPT can read uploads from recorders linked to this phone now and in the future, including live audio. It cannot delete recordings or change device settings.'),
                    children: [
                      ClipSettingsRow(
                          icon: CupertinoIcons.lock_shield,
                          title: t('只读授权', 'Read-only'),
                          value: connected
                              ? t('已连接', 'Connected')
                              : waiting
                                  ? t('待完成', 'Pending')
                                  : t('未连接', 'Not connected'),
                          valueColor: connected ? Memora.green : Memora.muted,
                          detail: info.expires == null
                              ? t('已关联 ${info.deviceCount} 台录音机',
                                  'Linked recorders · ${info.deviceCount}')
                              : t('授权至 ${info.expires.toString().substring(0, 10)}',
                                  'Until ${info.expires.toString().substring(0, 10)}')),
                    ]),
                ClipSettingsGroup(
                    title: t('连接地址', 'Connection address'),
                    footer: t(
                        '在 ChatGPT 中添加 MCP 服务器，粘贴地址并选择 OAuth。出现二维码后，回到这里扫码确认。',
                        'Add an MCP server in ChatGPT, paste the address and select OAuth. Return here to scan the QR code.'),
                    children: [
                      ListTile(
                          title: Text(info.url.toString(),
                              style: const TextStyle(fontSize: 15)),
                          trailing: IconButton(
                              tooltip: t('复制地址', 'Copy address'),
                              onPressed: () => _copy(info.url!),
                              icon: const Icon(CupertinoIcons.doc_on_doc,
                                  size: 21)))
                    ]),
                if (waiting)
                  UploadNote(t('已确认，请回到 ChatGPT 完成连接。',
                      'Confirmed. Return to ChatGPT to finish connecting.'))
                else if (info.deviceCount == 0)
                  UploadNote(_error('no_recorders'))
                else ...[
                  FilledButton.icon(
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52)),
                      onPressed: busy ? null : () => _scan(false),
                      icon: const Icon(CupertinoIcons.qrcode_viewfinder),
                      label: Text(t('扫码授权', 'Scan QR code'))),
                  const SizedBox(height: 6),
                  TextButton.icon(
                      onPressed: busy ? null : () => _scan(true),
                      icon: const Icon(CupertinoIcons.photo, size: 19),
                      label: Text(t('从相册选取截图', 'Choose screenshot'))),
                ],
                if (connected) ...[
                  const SizedBox(height: 18),
                  TextButton(
                      onPressed: busy ? null : _disconnect,
                      child: Text(t('断开 ChatGPT 连接', 'Disconnect ChatGPT'),
                          style: const TextStyle(color: Memora.recording))),
                ],
              ]
            ]),
      ))),
    );
  }
}

class _Consent extends StatelessWidget {
  const _Consent({required this.approval, required this.replacing});
  final ClipMcpApproval approval;
  final bool replacing;

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    return SafeArea(
        child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                      child: SingleChildScrollView(
                          padding: const EdgeInsets.only(top: 28),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(t('确认连接 ChatGPT', 'Connect to ChatGPT?'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w600)),
                                const SizedBox(height: 18),
                                Text(approval.code,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        fontSize: 34,
                                        letterSpacing: 4,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: [
                                          FontFeature.tabularFigures()
                                        ])),
                                const SizedBox(height: 8),
                                Text(
                                    t('仅当你本人发起连接、网页数字与上方一致时才允许。',
                                        'Only allow a connection you started. Check that the number matches the browser.'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        fontSize: 14,
                                        height: 1.45,
                                        color: Memora.muted)),
                                const SizedBox(height: 18),
                                Text(
                                    t('ChatGPT 将能列出和下载本机已关联的 ${approval.deviceCount} 台录音机及以后关联的录音机的云端录音，包括正在边录边传的内容。授权有效期 30 天，随时可以断开。',
                                        'ChatGPT can list and download uploads from all ${approval.deviceCount} linked recorders and any linked later, including live audio. Access lasts 30 days. Disconnect at any time.'),
                                    style: const TextStyle(
                                        fontSize: 15, height: 1.5)),
                                if (replacing)
                                  Padding(
                                      padding: const EdgeInsets.only(top: 10),
                                      child: Text(
                                          t('连接成功后将替换本机之前的 ChatGPT 授权。',
                                              'This will replace the previous ChatGPT connection for this phone.'),
                                          style: const TextStyle(
                                              fontSize: 14,
                                              color: Memora.muted))),
                                const SizedBox(height: 12),
                              ]))),
                  const SizedBox(height: 8),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(50)),
                      child: Text(t('允许只读访问', 'Allow read-only access'))),
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: Text(t('拒绝', 'Deny'))),
                ])));
  }
}
