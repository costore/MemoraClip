import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// iOS uses system typography and locally bundled artwork, including offline.
abstract final class Memora {
  static const ink = Color(0xff19191b);
  static const muted = Color(0xff67676d);
  static const background = Color(0xfff5f5f7);
  static const blue = Color(0xff0066cc);
  static const recording = Color(0xffe52f34);
  static const green = Color(0xff228650);
  static const rule = Color(0xffe7e7eb);

  static ThemeData light() {
    final base = ThemeData(
      platform: TargetPlatform.iOS,
      brightness: Brightness.light,
      useMaterial3: true,
      colorScheme: const ColorScheme.light(
        primary: blue,
        onPrimary: Colors.white,
        secondary: blue,
        surface: Colors.white,
        surfaceTint: Colors.transparent,
        onSurface: ink,
        error: recording,
      ),
    );
    return base.copyWith(
      cupertinoOverrideTheme: const CupertinoThemeData(primaryColor: blue),
      scaffoldBackgroundColor: background,
      splashFactory: NoSplash.splashFactory,
      dividerColor: rule,
      dividerTheme: const DividerThemeData(color: rule, thickness: .6),
      appBarTheme: const AppBarTheme(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        foregroundColor: ink,
        titleTextStyle:
            TextStyle(fontSize: 17, color: ink, fontWeight: FontWeight.w600),
      ),
      filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: const StadiumBorder(),
        backgroundColor: ink,
        foregroundColor: Colors.white,
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      )),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 48),
        side: const BorderSide(color: rule),
        backgroundColor: background,
        foregroundColor: ink,
        shape: const StadiumBorder(),
      )),
      switchTheme: SwitchThemeData(
          trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? green : null,
      )),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: background,
        border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(14)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
      ),
    );
  }
}

/// A static product photograph. No microphone samples or levels come over BLE.
class ClipPortrait extends StatelessWidget {
  const ClipPortrait({super.key, required this.size, this.shadow = true});
  final double size;
  final bool shadow;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
          child: SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          // The original product image has a neutral #eee studio backdrop.
          // Lift only the near-white range to blend it with surrounding paper.
          Positioned.fill(
              child: ColorFiltered(
            colorFilter: const ColorFilter.matrix(<double>[
              1.085,
              0,
              0,
              0,
              -1,
              0,
              1.085,
              0,
              0,
              -1,
              0,
              0,
              1.085,
              0,
              -1,
              0,
              0,
              0,
              1,
              0,
            ]),
            child: Image.asset('assets/product/clip.webp',
                fit: BoxFit.cover, filterQuality: FilterQuality.high),
          )),
          if (shadow)
            Positioned(
              bottom: size * .053,
              width: size * .61,
              height: size * .066,
              child: const DecoratedBox(
                  decoration: BoxDecoration(
                borderRadius: BorderRadius.all(Radius.elliptical(150, 22)),
                boxShadow: [
                  BoxShadow(
                      blurRadius: 20,
                      spreadRadius: -4,
                      color: Color(0x380d1118))
                ],
              )),
            ),
        ]),
      ));
}

class MemoraMark extends StatelessWidget {
  const MemoraMark({super.key, this.size = 26, this.color = Memora.ink});
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
          child: SizedBox.square(
        dimension: size,
        child:
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          for (final length in const [.22, .48, .79, .45, .93, .60, .28])
            Container(
                width: size * .091,
                height: size * length,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(size))),
        ]),
      ));
}
