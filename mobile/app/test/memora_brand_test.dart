import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:respeaker_app/src/core/l10n/app_localizations.dart';
import 'package:respeaker_app/src/features/auth/presentation/widgets/auth_brand_header.dart';

void main() {
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('platform product name on $platform', (tester) async {
      final expected =
          platform == TargetPlatform.iOS ? 'Memora Clip' : 'SenseCraft Voice';
      debugDefaultTargetPlatformOverride = platform;
      try {
        for (final language in ['en', 'zh']) {
          final l10n = AppLocalizations(Locale(language));
          expect(l10n.appTitle, expected);
          expect(l10n.privacyConsentBodyPrefix, contains(expected));
          expect(l10n.oauthPartnerProductName, expected);
          expect(l10n.shareAudioExportText, contains(expected));
          const title = 'My SenseCraft Voice title';
          final message = l10n.shareLinkText(title, 'https://example.org/');
          expect(message, startsWith(expected));
          expect(message, contains(title));
        }
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: AuthBrandHeader())),
        );
        expect(find.text(expected), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
