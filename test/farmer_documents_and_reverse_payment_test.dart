import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/data/models/contribution_model.dart';
import 'package:sagana/data/models/monthly_contribution_model.dart';
import 'package:sagana/presentation/widgets/monthly_contribution_widgets.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets(
    'showReverseMonthlyPaymentDialog requires at least 3 characters reason',
    (tester) async {
      final month = MonthlyContribution(
        farmerId: 'farmer-1',
        month: DateTime(2026, 11, 1),
        amountDue: 100,
        dueDate: DateTime(2026, 11, 15),
        paidAmount: 100,
        balance: 0,
        status: MonthlyContributionStatus.paid,
      );
      final payment = CapitalContributionEvent(
        id: 'evt-1',
        farmerId: 'farmer-1',
        amount: 100,
        source: 'member_payment',
        createdAt: DateTime(2026, 11, 10),
        contributionMonth: DateTime(2026, 11, 1),
        paymentDate: DateTime(2026, 11, 10),
      );

      String? result;
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showReverseMonthlyPaymentDialog(
                  context,
                  month,
                  payment,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Reverse Payment'), findsOneWidget);
      expect(find.text('₱100.00'), findsOneWidget);

      // Confirm button is disabled when reason is empty or < 3 chars.
      final confirmBtn = find.widgetWithText(ElevatedButton, 'Confirm Reversal');
      expect(tester.widget<ElevatedButton>(confirmBtn).onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'ab');
      await tester.pump();
      expect(tester.widget<ElevatedButton>(confirmBtn).onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Wrong farmer account');
      await tester.pump();
      expect(tester.widget<ElevatedButton>(confirmBtn).onPressed, isNotNull);

      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();
      expect(result, 'Wrong farmer account');
    },
  );

  test('MonthlyContributionSummary recalculates balance and overdue count after reversal', () {
    final beforeReversal = MonthlyContributionSummary.of([
      MonthlyContribution(
        farmerId: 'f1',
        month: DateTime(2026, 11, 1),
        amountDue: 100,
        dueDate: DateTime(2026, 11, 15),
        paidAmount: 100,
        balance: 0,
        status: MonthlyContributionStatus.paid,
      ),
    ]);
    expect(beforeReversal.totalPaid, 100);
    expect(beforeReversal.remaining, 0);
    expect(beforeReversal.monthsPaid, 1);
    expect(beforeReversal.monthsOverdue, 0);

    // After reversing November 2026 payment after Nov 15 due date:
    final afterReversal = MonthlyContributionSummary.of([
      MonthlyContribution(
        farmerId: 'f1',
        month: DateTime(2026, 11, 1),
        amountDue: 100,
        dueDate: DateTime(2026, 11, 15),
        paidAmount: 0,
        balance: 100,
        status: MonthlyContributionStatus.overdue,
      ),
    ]);
    expect(afterReversal.totalPaid, 0);
    expect(afterReversal.remaining, 100);
    expect(afterReversal.monthsPaid, 0);
    expect(afterReversal.monthsOverdue, 1);
  });
}
