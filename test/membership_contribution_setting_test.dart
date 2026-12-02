import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/data/repositories/capital_share_rates_repository.dart';
import 'package:sagana/presentation/widgets/farmer_application_steps.dart';

import 'support/ignore_font_errors.dart';

void main() {
  group('CapitalShareRatesRepository contribution helpers', () {
    test('parseContributionAmount accepts valid positive peso amounts', () {
      expect(CapitalShareRatesRepository.parseContributionAmount('100'), 100.0);
      expect(
        CapitalShareRatesRepository.parseContributionAmount('150.50'),
        150.50,
      );
      expect(
        CapitalShareRatesRepository.parseContributionAmount('100000'),
        100000.0,
      );
      expect(CapitalShareRatesRepository.parseContributionAmount('0'), isNull);
      expect(CapitalShareRatesRepository.parseContributionAmount('-10'), isNull);
      expect(
        CapitalShareRatesRepository.parseContributionAmount('100001'),
        isNull,
      );
      expect(CapitalShareRatesRepository.parseContributionAmount(''), isNull);
    });

    test('formatPesoAmount formats whole pesos cleanly and keeps centavos', () {
      expect(CapitalShareRatesRepository.formatPesoAmount(100), '100');
      expect(CapitalShareRatesRepository.formatPesoAmount(250.0), '250');
      expect(CapitalShareRatesRepository.formatPesoAmount(175.5), '175.50');
    });
  });

  group('MembershipAgreementStepSection dynamic contribution amount', () {
    Widget wrap(Locale locale, double amount) {
      return MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: MembershipAgreementStepSection(
              agreedBylaws: false,
              agreedOrientation: false,
              agreedCapitalFee: false,
              monthlyContributionAmount: amount,
              onBylawsChanged: (_) {},
              onOrientationChanged: (_) {},
              onCapitalFeeChanged: (_) {},
            ),
          ),
        ),
      );
    }

    testWidgets('shows configured amount in English and Tagalog', (
      tester,
    ) async {
      await runIgnoringFontErrors(() async {
        await tester.pumpWidget(wrap(const Locale('en'), 150));
        await tester.pumpAndSettle();
        expect(find.textContaining('₱150 monthly contribution'), findsOneWidget);

        await tester.pumpWidget(wrap(const Locale('tl'), 175.5));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('₱175.50 na buwanang kontribusyon'),
          findsOneWidget,
        );
      });
    });
  });
}
