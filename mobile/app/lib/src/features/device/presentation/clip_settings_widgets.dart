import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../../../app/theme/memora.dart';

/// Group neighboring Clip controls without adding a border to each row.
class ClipSettingsGroup extends StatelessWidget {
  const ClipSettingsGroup({
    super.key,
    this.title,
    this.action,
    this.footer,
    required this.children,
    this.dividerInset = 52,
  });
  final String? title;
  final Widget? action;
  final String? footer;
  final List<Widget> children;
  final double dividerInset;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 9),
              child: Row(children: [
                Expanded(
                    child: Semantics(
                        header: true,
                        child: Text(title!,
                            style: const TextStyle(
                                fontSize: 16,
                                height: 1.25,
                                color: Memora.ink,
                                fontWeight: FontWeight.w600)))),
                if (action != null) ...[const SizedBox(width: 10), action!],
              ]),
            ),
          Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < children.length; i++) ...[
                      if (i != 0) Divider(indent: dividerInset, height: .6),
                      children[i],
                    ]
                  ])),
          if (footer != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(6, 9, 6, 0),
                child: Text(footer!,
                    style: const TextStyle(
                        color: Memora.muted, fontSize: 13, height: 1.45))),
        ]),
      );
}

class ClipSettingsRow extends StatelessWidget {
  const ClipSettingsRow({
    super.key,
    this.icon,
    required this.title,
    this.value,
    this.detail,
    this.onTap,
    this.color = Memora.ink,
    this.valueColor = Memora.muted,
    this.disclosure = true,
  });
  final IconData? icon;
  final String title;
  final String? value;
  final String? detail;
  final VoidCallback? onTap;
  final Color color;
  final Color valueColor;
  final bool disclosure;

  @override
  Widget build(BuildContext context) {
    final primary =
        Text(title, style: TextStyle(fontSize: 16, height: 1.3, color: color));
    final secondary = value == null
        ? null
        : Text(value!,
            textAlign: TextAlign.end,
            style: TextStyle(color: valueColor, fontSize: 15, height: 1.3));
    return Semantics(
        button: onTap == null ? null : true,
        child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 17, vertical: 13),
                    child: Row(children: [
                      if (icon != null) ...[
                        Icon(icon, color: color, size: 21),
                        const SizedBox(width: 14)
                      ],
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            if (secondary == null)
                              primary
                            else
                              LayoutBuilder(builder: (ctx, constraints) {
                                final large =
                                    MediaQuery.textScalerOf(ctx).scale(16) >
                                            20 ||
                                        constraints.maxWidth < 210;
                                if (large) {
                                  return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        primary,
                                        const SizedBox(height: 4),
                                        secondary
                                      ]);
                                }
                                return Row(children: [
                                  Expanded(child: primary),
                                  const SizedBox(width: 10),
                                  Flexible(
                                      flex: 1,
                                      child: Align(
                                          alignment: Alignment.centerRight,
                                          child: secondary))
                                ]);
                              }),
                            if (detail != null) ...[
                              const SizedBox(height: 4),
                              Text(detail!,
                                  style: const TextStyle(
                                      color: Memora.muted,
                                      fontSize: 13,
                                      height: 1.4))
                            ],
                          ])),
                      if (onTap != null && disclosure) ...[
                        const SizedBox(width: 8),
                        const Icon(CupertinoIcons.chevron_right,
                            color: Color(0xffa2a2a8), size: 16)
                      ],
                    ])))));
  }
}
