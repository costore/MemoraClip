import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../../../app/theme/memora.dart';
import 'upload_widgets.dart';
import 'wifi_router_onboarding.dart';

/// Credentials only live in this sheet until the user explicitly confirms.
class ClipWifiEditor extends StatefulWidget {
  const ClipWifiEditor({
    super.key,
    required this.saved,
    required this.name,
    this.knownOpen = false,
    this.test = false,
  });
  final List<String> saved;
  final bool knownOpen, test;
  final String name;
  @override
  State<ClipWifiEditor> createState() => _ClipWifiEditorState();
}

class _ClipWifiEditorState extends State<ClipWifiEditor> {
  final _password = TextEditingController();
  bool _hidden = true;
  String? _validation;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final name = widget.name;
    final password = _password.text;
    final validation = WifiRouterOnboarding.validate(
        widget.saved, name, password,
        allowOpen: widget.knownOpen && !widget.saved.contains(name));
    if (validation != null) {
      setState(() => _validation = validation);
      return;
    }
    Navigator.pop(context, (name: name, password: password));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final editing = widget.saved.contains(widget.name);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                      editing
                          ? t('修改密码', 'Change password')
                          : t('连接 Wi-Fi', 'Join Wi-Fi'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 22,
                          color: Memora.ink,
                          letterSpacing: -.4)),
                  const SizedBox(height: 16),
                  Row(children: [
                    const Icon(CupertinoIcons.wifi,
                        color: Memora.ink, size: 21),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text(widget.name,
                            style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: Memora.ink))),
                  ]),
                  const SizedBox(height: 16),
                  if (!widget.knownOpen)
                    TextField(
                      key: const ValueKey('clip-wifi-password'),
                      controller: _password,
                      autofocus: true,
                      obscureText: _hidden,
                      onSubmitted: (_) => _submit(),
                      textInputAction: TextInputAction.done,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: null,
                      enableIMEPersonalizedLearning: false,
                      smartDashesType: SmartDashesType.disabled,
                      smartQuotesType: SmartQuotesType.disabled,
                      decoration: InputDecoration(
                          labelText: t('Wi-Fi 密码', 'Wi-Fi password'),
                          suffixIcon: IconButton(
                              tooltip: _hidden
                                  ? t('显示密码', 'Show password')
                                  : t('隐藏密码', 'Hide password'),
                              icon: Icon(
                                  _hidden
                                      ? CupertinoIcons.eye
                                      : CupertinoIcons.eye_slash,
                                  size: 20),
                              onPressed: () =>
                                  setState(() => _hidden = !_hidden))),
                    ),
                  const SizedBox(height: 4),
                  UploadNote(widget.knownOpen
                      ? t('这是开放网络，无需密码。请确认网络可信，Clip 无法完成网页认证。',
                          'This open network needs no password. Use only a network you trust. Clip cannot sign in on a web page.')
                      : t('请输入或粘贴 WPA2 密码。密码仅保存在 Clip 上。',
                          'Enter or paste the WPA2 password. Only Clip saves it.')),
                  if (_validation != null)
                    UploadNote(
                        _validation == 'invalid_parameter'
                            ? t('网络名称需为 1–32 字节，WPA2 密码需为 8–63 字节。',
                                'Use 1–32 bytes for the name and 8–63 bytes for a WPA2 password.')
                            : context.clipError(_validation!),
                        error: true),
                  const SizedBox(height: 12),
                  FilledButton(
                      onPressed: _submit,
                      child: Text(widget.test
                          ? t('保存并连接', 'Save and connect')
                          : t('保存到 Clip', 'Save on Clip'))),
                  const SizedBox(height: 4),
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(t('取消', 'Cancel'))),
                ]),
          )),
    );
  }
}
