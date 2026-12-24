import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../device/data/clip_management.dart';
import '../../device/data/clip_service.dart';
import '../../device/presentation/upload_widgets.dart';

/// The TLS origin is shared by all recorders in this installation. Secrets
/// and the verified upload destination are never part of the editable form.
class ClipServicePage extends ConsumerStatefulWidget {
  const ClipServicePage({super.key, this.beforePairing = false});
  final bool beforePairing;

  @override
  ConsumerState<ClipServicePage> createState() => _ClipServicePageState();
}

class _ClipServicePageState extends ConsumerState<ClipServicePage> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _host;
  bool _testing = false;
  bool _saving = false;
  String? _error;
  ClipTarget? _tested;

  @override
  void initState() {
    super.initState();
    final current = ref.read(clipServiceProvider);
    _host = TextEditingController(text: current?.clipAddress);
  }

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  void _edited() {
    if (_error == null && _tested == null) return;
    setState(() {
      _error = null;
      _tested = null;
    });
  }

  Future<void> _test() async {
    if (_testing || _saving || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final uri = ClipServiceSettings.parseAddress(_host.text);
    setState(() {
      _testing = true;
      _error = null;
      _tested = null;
    });
    try {
      // A target query checks TLS and ALPN. It never reserves a device slot.
      final target =
          await ClipManagement(ClipManagement.controllerAccount, uri).target();
      if (mounted) setState(() => _tested = target);
    } catch (error) {
      if (mounted) {
        setState(() =>
            _error = error is ManagementError ? error.code : 'network_failed');
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (_testing || _saving || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final origin = ClipServiceSettings.parseAddress(_host.text);
    final notifier = ref.read(clipServiceProvider.notifier);
    setState(() => _saving = true);
    try {
      if (origin == ClipServiceSettings.defaults) {
        await notifier.reset();
      } else {
        await notifier.save(origin.host, origin.port.toString());
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'settings_failed';
        });
      }
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final label = widget.beforePairing
        ? context.clipText('已保存服务地址', 'Server address saved')
        : context.clipText('服务地址已保存，正在同步所有录音机', 'Saved. Syncing all Clips…');
    Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(content: Text(label)));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final busy = _testing || _saving;
    final defaults = ClipServiceSettings.defaults;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: Text(t('服务属性', 'Service properties'))),
        body: SafeArea(
          child: Form(
            key: _form,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                UploadSection(
                    widget.beforePairing
                        ? t('选择服务器', 'Choose a server')
                        : t('所有 Clip 共用', 'Shared by all Clips'),
                    [
                      UploadNote(t('录音上传、在线播放、固件更新和 ChatGPT 授权都会使用这个服务。',
                          'All Clips use this service for uploads, playback, firmware updates and ChatGPT authorization.')),
                      const SizedBox(height: 18),
                      TextFormField(
                        key: const ValueKey('clip-service-host'),
                        controller: _host,
                        enabled: !busy,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: t('服务地址', 'Server address'),
                          hintText:
                              t('域名或 IPv4 地址', 'Hostname or IPv4 address'),
                          prefixIcon: const Icon(CupertinoIcons.globe),
                          border: const OutlineInputBorder(),
                          errorMaxLines: 2,
                        ),
                        onChanged: (_) => _edited(),
                        validator: (v) {
                          try {
                            ClipServiceSettings.parseAddress(v ?? '');
                            return null;
                          } on FormatException {
                            return t('请输入域名或 IPv4 地址。自定义端口可填 1 到 65535。',
                                'Enter a host or IPv4 address. An optional port must be 1 to 65535.');
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      if (_tested != null)
                        UploadNote(t(
                            'TLS 已验证。录音上传目标为 ${_tested!.displayAddress}（DTLS）。',
                            'TLS verified. Recording uploads use ${_tested!.displayAddress} over DTLS.')),
                      if (_error != null)
                        UploadNote(
                            _error == 'settings_failed'
                                ? t('设置未保存，请重试。',
                                    'Settings could not be saved. Try again.')
                                : context.clipError(_error!),
                            error: true),
                      OutlinedButton(
                          onPressed: busy ? null : _test,
                          child: Text(_testing
                              ? t('正在验证…', 'Checking…')
                              : t('测试连接', 'Test connection'))),
                      if (defaults != null)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () {
                                    _host.text = defaults.clipAddress;
                                    _edited();
                                    _form.currentState!.validate();
                                  },
                            child: Text(t('恢复默认值', 'Restore defaults'))),
                    ]),
                UploadNote(widget.beforePairing
                    ? t('保存后，首次添加录音机时会自动使用这个地址。',
                        'Your first Clip will use this address during setup.')
                    : t('已添加的录音机共用这个地址，未连接的设备会在下次连接时同步。更换到同一服务的域名无需重新配对。若换到其他服务器，请在「云端上传」确认授权，已有录音仍保留在原服务。',
                        'All Clips share this address. Offline Clips sync when they reconnect. Changing the address of the same service keeps your pairing. For a different server, confirm access in Cloud uploads. Existing recordings stay on the original server.')),
                const SizedBox(height: 16),
                FilledButton(
                  key: const ValueKey('clip-service-save'),
                  onPressed: busy ? null : _save,
                  child: Text(widget.beforePairing
                      ? t('保存服务地址', 'Save server address')
                      : t('保存并应用到所有设备', 'Save for all devices')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
