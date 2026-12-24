part of 'upload_widgets.dart';

/// The Clip is the only source of a valid code. The sheet returns a local
/// refresh action or a six-digit response, never a persistent form value.
Future<String?> confirmClip(BuildContext context,
    {bool upgrade = false, String? action, bool? showNumberPad}) async {
  if (!context.mounted) return null;
  return showModalBottomSheet<String>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Colors.white,
    barrierColor: const Color(0x62000000),
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
    clipBehavior: Clip.antiAlias,
    builder: (_) => _ClipCodeSheet(
        upgrade: upgrade,
        action: action,
        showNumberPad: showNumberPad ?? ClipSimulatorBridge.installed),
  );
}

class _ClipCodeSheet extends StatefulWidget {
  const _ClipCodeSheet(
      {required this.upgrade, required this.showNumberPad, this.action});
  final bool showNumberPad;
  final bool upgrade;
  final String? action;

  @override
  State<_ClipCodeSheet> createState() => _ClipCodeSheetState();
}

class _ClipCodeSheetState extends State<_ClipCodeSheet>
    with WidgetsBindingObserver {
  final _field = TextEditingController();
  final _focus = FocusNode();
  late final Timer _timer;
  int _seconds = 60;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _leaving) return;
      final left = (60 - timer.tick).clamp(0, 60);
      if (left == 0) {
        timer.cancel();
        _field.clear();
        _focus.unfocus();
      }
      setState(() => _seconds = left);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _field.clear();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer.cancel();
    _focus.dispose();
    _field.dispose();
    super.dispose();
  }

  void _close([String? result]) {
    if (_leaving || ModalRoute.of(context)?.isCurrent != true) return;
    _leaving = true;
    _timer.cancel();
    Navigator.pop(context, result);
  }

  void _submit() {
    if (_seconds > 0 && _field.text.length == 6) _close(_field.text);
  }

  void _renew() => _close(requestAnotherClipCode);

  @override
  Widget build(BuildContext context) {
    final t = context.clipText;
    final expired = _seconds == 0;
    final time =
        '${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}';
    final title = widget.upgrade
        ? t('允许本次升级', 'Approve this update')
        : widget.action ?? t('确认这台 Clip', 'Confirm this Clip');
    final label = widget.upgrade ? 'BLE Update' : 'Confirm code';
    final hint = expired
        ? t('确认码已过期，请获取新码。', 'Code expired. Request a new one.')
        : t(widget.upgrade ? '输入 Clip 屏幕上的 6 位升级码' : '输入 Clip 屏幕上的 6 位确认码',
            'Enter the six digits under “$label” on your Clip.');
    final refresh = t('在 Clip 上显示新码', 'Show a new code on Clip');
    // iOS can briefly report a negative inset as the keyboard springs shut.
    // Use the same visible height for both padding and the fallback keypad.
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final bottom = inset.isFinite && inset > 0 ? inset : 0.0;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, bounds) {
          final showKeys = widget.showNumberPad && bottom == 0 && !expired;
          final compact = bounds.maxHeight < (showKeys ? 670 : 420) ||
              MediaQuery.textScalerOf(context).scale(16) > 20;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 24, 0),
              child: Row(children: [
                TextButton(
                  onPressed: _close,
                  style: TextButton.styleFrom(
                      foregroundColor: Memora.blue,
                      textStyle: const TextStyle(fontSize: 16)),
                  child: Text(t('取消', 'Cancel')),
                ),
                const Spacer(),
                if (!expired)
                  Semantics(
                    label: t('还剩 $_seconds 秒', '$_seconds seconds left'),
                    excludeSemantics: true,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(CupertinoIcons.clock,
                          size: 15, color: Memora.muted),
                      const SizedBox(width: 5),
                      Text(time,
                          style: const TextStyle(
                              fontSize: 15,
                              color: Memora.muted,
                              fontFeatures: [FontFeature.tabularFigures()])),
                    ]),
                  ),
              ]),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(24, 0, 24, compact ? 8 : 20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!compact) ...[
                          Center(
                              child: Transform.scale(
                                  scale: 1.24,
                                  child: const ClipPortrait(
                                      size: 86, shadow: false))),
                          const SizedBox(height: 12),
                        ],
                        Semantics(
                          header: true,
                          child: Text(title,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 25,
                                  height: 1.2,
                                  letterSpacing: -.5,
                                  fontWeight: FontWeight.w600,
                                  color: Memora.ink)),
                        ),
                        const SizedBox(height: 8),
                        Semantics(
                          liveRegion: expired,
                          child: Text(hint,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 16,
                                  height: 1.32,
                                  color: expired
                                      ? const Color(0xffb42318)
                                      : Memora.muted)),
                        ),
                        SizedBox(height: compact ? 16 : 26),
                        _ClipDigits(
                            field: _field,
                            focus: _focus,
                            expired: expired,
                            submit: _submit),
                        if (!expired)
                          Center(
                            child: TextButton(
                              key: const ValueKey('refresh-clip-code'),
                              onPressed: _renew,
                              style: TextButton.styleFrom(
                                  minimumSize: const Size(44, 48),
                                  foregroundColor: Memora.blue,
                                  textStyle: const TextStyle(fontSize: 15)),
                              child: Text(refresh, textAlign: TextAlign.center),
                            ),
                          ),
                        SizedBox(
                            height: expired
                                ? 22
                                : compact
                                    ? 0
                                    : 10),
                        if (showKeys) _SimulatorNumberPad(_field),
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _field,
                          builder: (context, value, _) => FilledButton(
                            key: const ValueKey('confirm-clip-code'),
                            onPressed: expired
                                ? _renew
                                : value.text.length == 6
                                    ? _submit
                                    : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: Memora.blue,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: const Color(0xffededf0),
                              disabledForegroundColor: Memora.muted,
                              minimumSize: const Size(0, 52),
                              padding: const EdgeInsets.symmetric(
                                  vertical: 13, horizontal: 16),
                              shape: const StadiumBorder(),
                              textStyle: const TextStyle(
                                  fontSize: 17, fontWeight: FontWeight.w600),
                            ),
                            child: Text(
                                expired
                                    ? refresh
                                    : widget.upgrade
                                        ? t('允许升级', 'Approve update')
                                        : t('确认', 'Confirm'),
                                textAlign: TextAlign.center),
                          ),
                        ),
                      ]),
                ),
              ),
            ),
          ]);
        }),
      ),
    );
  }
}

/// One secure editor preserves number-pad, backspace and VoiceOver behavior.
/// Paint only the number of entered digits, including during OS key reveal.
class _ClipDigits extends StatelessWidget {
  const _ClipDigits(
      {required this.field,
      required this.focus,
      required this.expired,
      required this.submit});
  final TextEditingController field;
  final FocusNode focus;
  final bool expired;
  final VoidCallback submit;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        height: 56,
        child: Stack(fit: StackFit.expand, children: [
          ListenableBuilder(
            listenable: Listenable.merge([field, focus]),
            builder: (context, _) {
              final count = field.text.length;
              return Row(children: [
                for (var i = 0; i < 6; i++) ...[
                  if (i > 0) SizedBox(width: i == 3 ? 16 : 7),
                  Expanded(
                      child: _Digit(
                    entered: count > i,
                    current: !expired && focus.hasFocus && count == i,
                  )),
                ],
              ]);
            },
          ),
          Opacity(
            opacity: 0,
            alwaysIncludeSemantics: true,
            child: Semantics(
              label: context.clipText('6 位确认码', 'Six-digit code'),
              child: TextField(
                controller: field,
                focusNode: focus,
                enabled: !expired,
                autofocus: true,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                enableInteractiveSelection: false,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration.collapsed(hintText: ''),
                onTap: () => field.selection =
                    TextSelection.collapsed(offset: field.text.length),
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6,
                      maxLengthEnforcement: MaxLengthEnforcement.enforced),
                ],
                onEditingComplete: submit,
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Digit extends StatelessWidget {
  const _Digit({required this.entered, required this.current});
  final bool entered;
  final bool current;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 130),
      decoration: BoxDecoration(
          color: current ? Colors.white : const Color(0xfff1f1f4),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: current ? Memora.blue : Colors.transparent, width: 1.7)),
      child: Center(
        child: entered
            ? const DecoratedBox(
                key: ValueKey('clip-code-dot'),
                decoration:
                    BoxDecoration(color: Memora.ink, shape: BoxShape.circle),
                child: SizedBox.square(dimension: 12))
            : current
                ? const ColoredBox(
                    color: Memora.blue, child: SizedBox(width: 2, height: 22))
                : null,
      ),
    );
  }
}

/// Device Hub can route input to the Mac and hide the software keyboard.
/// Keep an on-screen entry path in the debug bridge in that case. Both
/// input paths update the same secure editor. No key press submits a code.
class _SimulatorNumberPad extends StatelessWidget {
  const _SimulatorNumberPad(this.field);
  final TextEditingController field;

  void _edit(int digit) {
    var text = field.text;
    if (digit == -1) {
      if (text.isEmpty) return;
      text = text.substring(0, text.length - 1);
    } else {
      if (text.length >= 6) return;
      text += digit.toString();
    }
    field.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  @override
  Widget build(BuildContext context) {
    Widget key(int n) => Expanded(
        child: Padding(
            padding: const EdgeInsets.all(4),
            child: TextButton(
              key: ValueKey('clip-key-$n'),
              style: TextButton.styleFrom(
                  backgroundColor:
                      n < 0 ? Colors.transparent : Memora.background,
                  foregroundColor: Memora.ink,
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14))),
              onPressed: () => _edit(n),
              child: n < 0
                  ? Icon(CupertinoIcons.delete_left,
                      size: 23,
                      semanticLabel: context.clipText('删除一位', 'Delete digit'))
                  : Text('$n',
                      style: const TextStyle(
                          fontSize: 24, fontWeight: FontWeight.w500)),
            )));
    return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(children: [
          for (var first = 1; first < 10; first += 3)
            Row(children: [key(first), key(first + 1), key(first + 2)]),
          Row(children: [const Spacer(), key(0), key(-1)]),
        ]));
  }
}
