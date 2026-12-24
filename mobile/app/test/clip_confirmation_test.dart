import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/features/device/presentation/upload_widgets.dart';

import 'package:respeaker_app/src/features/device/presentation/wifi_transfer_controller.dart'
    show requestAnotherClipCode;

void main() {
  testWidgets('Code expiry survives keyboard dismissal and sheet teardown',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final inset = ValueNotifier<double>(302);
    addTearDown(inset.dispose);
    var closed = false;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: inset,
        child: child,
        builder: (context, bottom, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(viewInsets: EdgeInsets.only(bottom: bottom)),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await confirmClip(context, showNumberPad: true);
              closed = true;
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '012345');
    await tester.pump(const Duration(seconds: 60));
    expect(find.byKey(const ValueKey('clip-code-dot')), findsNothing);
    // A keyboard closing animation can momentarily cross the screen edge.
    for (final bottom in [118.0, 7.25, -0.125, 0.0]) {
      inset.value = bottom;
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('Code expired'), findsOneWidget);
    expect(closed, isFalse);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final upgrade in [false, true]) {
    final description = upgrade ? 'BLE Update' : 'Confirm code';

    testWidgets('$description requires exactly six digits and masks them',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 580);
      addTearDown(tester.view.reset);
      String? response;
      var finished = false;
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.45),
            viewInsets: const EdgeInsets.only(bottom: 250),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                response = await confirmClip(context, upgrade: upgrade);
                finished = true;
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.textContaining(description), findsOneWidget);
      final entry = find.byType(TextField);
      final field = tester.widget<TextField>(entry);
      expect(field.obscureText, isTrue);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.autocorrect, isFalse);
      expect(field.autofillHints, isNull);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      await tester.enterText(entry, 'a01x234');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(finished, isFalse);
      await tester.enterText(entry, '012345');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNotNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(finished, isTrue);
      expect(response, '012345');
      expect(tester.takeException(), isNull);

      finished = false;
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(finished, isTrue);
      expect(response, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  for (final isUpgrade in [true, false]) {
    testWidgets(
        'Clip code has one secure field, expires and renews ($isUpgrade)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      String? result;
      await tester.pumpWidget(MaterialApp(
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                viewInsets: const EdgeInsets.only(bottom: 300),
              ),
              child: child!),
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                      onPressed: () async {
                        result = await confirmClip(context,
                            upgrade: isUpgrade, action: 'Save Wi-Fi');
                      },
                      child: const Text('Open'))))));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      final dots = find.byKey(const ValueKey('clip-code-dot'));
      final confirm = find.byKey(const ValueKey('confirm-clip-code'));
      expect(find.text(isUpgrade ? 'Approve this update' : 'Save Wi-Fi'),
          findsOneWidget);
      expect(input, findsOneWidget);
      expect(tester.getBottomLeft(confirm).dy, lessThan(544));
      await tester.enterText(input, '1234567');
      await tester.pumpAndSettle();
      expect(dots, findsNWidgets(6));
      expect(result, isNull);
      await tester.enterText(input, '12345');
      await tester.pumpAndSettle();
      expect(dots, findsNWidgets(5));
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.enterText(input, '012345');
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(dots, findsNothing);
      expect(tester.widget<TextField>(input).enabled, isFalse);
      expect(find.textContaining('Code expired'), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(result, requestAnotherClipCode);
      result = null;
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(input, '01');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('refresh-clip-code')));
      await tester.pumpAndSettle();
      expect(result, requestAnotherClipCode);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'Device Hub fallback keypad edits a single secure field without auto-submit',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    String? response;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      response =
                          await confirmClip(context, showNumberPad: true);
                    },
                    child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final dots = find.byKey(const ValueKey('clip-code-dot'));
    final confirm = find.byKey(const ValueKey('confirm-clip-code'));
    expect(tester.getBottomLeft(confirm).dy, lessThan(844));
    for (final n in [0, 1, 1, -1, 2, 3, 4, 5, 7]) {
      await tester.tap(find.byKey(ValueKey('clip-key-$n')));
      await tester.pumpAndSettle();
    }
    expect(dots, findsNWidgets(6));
    expect(response, isNull);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(response, '012345');
  });
}
