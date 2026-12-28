import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:linxr/l10n/app_strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppStrings', () {
    test('supports all declared languages cleanly', () {
      final expectedCodes = {'en', 'zh', 'ja', 'es', 'fr', 'de', 'pt', 'it'};
      expect(LocaleController.supportedCodes, equals(expectedCodes));
      expect(
        kSupportedLanguages.map((o) => o.code).toSet(),
        equals({'system', ...expectedCodes}),
      );

      for (final code in expectedCodes) {
        final s = AppStrings.forCode(code);
        expect(s.navHome, isNotEmpty, reason: '$code navHome');
        expect(s.navSettings, isNotEmpty, reason: '$code navSettings');
        expect(s.virtualDesktop, isNotEmpty, reason: '$code virtualDesktop');
        expect(s.language, isNotEmpty, reason: '$code language');
        expect(s.failedStartDesktop('timeout'), contains('timeout'),
            reason: '$code failedStartDesktop');
        expect(s.failedStartDesktop('timeout').contains('{reason}'), isFalse,
            reason: '$code failedStartDesktop placeholder replaced');
      }
    });

    test('falls back to English for unknown language codes', () {
      final en = AppStrings.forCode('en');
      final unknown = AppStrings.forCode('xx');
      expect(unknown.navHome, equals(en.navHome));
      expect(unknown.language, equals(en.language));
    });
  });

  group('LocaleController', () {
    test('persists language changes and exposes materialLocale', () async {
      final ctrl = LocaleController();
      expect(ctrl.selectedCode, equals('system'));
      expect(ctrl.materialLocale, isNull);

      await ctrl.setLanguage('zh');
      expect(ctrl.selectedCode, equals('zh'));
      expect(ctrl.effectiveCode, equals('zh'));
      expect(ctrl.materialLocale, equals(const Locale('zh', 'CN')));
      expect(ctrl.s.navSettings, isNot(equals(AppStrings.forCode('en').navSettings)));

      await ctrl.setLanguage('ja');
      expect(ctrl.effectiveCode, equals('ja'));
      expect(ctrl.materialLocale, equals(const Locale('ja')));

      await ctrl.setLanguage('es');
      expect(ctrl.effectiveCode, equals('es'));
      expect(ctrl.materialLocale, equals(const Locale('es')));

      await ctrl.setLanguage('system');
      expect(ctrl.selectedCode, equals('system'));
      expect(ctrl.materialLocale, isNull);

      await ctrl.setLanguage('invalid_code');
      expect(ctrl.selectedCode, equals('system'));
    });

    test('loads previously saved language from SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({'app_language': 'fr'});
      final ctrl = LocaleController();
      // Allow _load() microtask to finish.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(ctrl.selectedCode, equals('fr'));
      expect(ctrl.effectiveCode, equals('fr'));
      expect(ctrl.materialLocale, equals(const Locale('fr')));
    });
  });
}
