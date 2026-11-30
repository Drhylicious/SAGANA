import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/core/theme/app_theme.dart';
import 'package:sagana/presentation/widgets/app_dropdown_field.dart';
import 'package:sagana/presentation/widgets/labeled_text_field.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
    theme: AppTheme.lightTheme,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: child)),
  );

  testWidgets('Inventory Unit and Unit Cost fields have identical box height and top edge', (tester) async {
    final ctrl = TextEditingController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      wrap(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: AppDropdownField<String>(
                key: const Key('inv_unit'),
                value: null,
                hintText: 'Unit',
                labelText: 'Unit *',
                items: const ['kg', 'sack'],
                itemLabel: (u) => u,
                onChanged: (_) {},
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: LabeledTextField(
                key: const Key('inv_cost'),
                controller: ctrl,
                label: 'Unit Cost *',
                hint: '0.00',
                prefixText: '₱ ',
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final unitBox = tester.getRect(find.descendant(
      of: find.byKey(const Key('inv_unit')),
      matching: find.byType(GestureDetector).first,
    ));
    final costBox = tester.getRect(find.descendant(
      of: find.byKey(const Key('inv_cost')),
      matching: find.byType(InputDecorator),
    ));

    // ignore: avoid_print
    print('Inventory Unit rect: $unitBox | Unit Cost rect: $costBox');
    expect(costBox.top, closeTo(unitBox.top, 0.5));
    expect(costBox.height, closeTo(unitBox.height, 0.5));
  });

  testWidgets('Price Management Price and Unit fields have identical box height and top edge', (tester) async {
    final ctrl = TextEditingController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      wrap(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Price (₱) *'),
                  const SizedBox(height: 6),
                  TextFormField(
                    key: const Key('price_input'),
                    controller: ctrl,
                    style: const TextStyle(fontSize: 16, height: 24 / 16),
                    decoration: const InputDecoration(
                      isDense: true,
                      constraints: BoxConstraints(minHeight: 56),
                      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      hintText: '0.00',
                      hintStyle: TextStyle(fontSize: 13, height: 24 / 13),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Unit *'),
                  const SizedBox(height: 6),
                  AppDropdownField<String>(
                    key: const Key('price_unit'),
                    value: 'kg',
                    hintText: 'Select unit',
                    fieldHeight: 54,
                    items: const ['kg', 'sack'],
                    itemLabel: (u) => u,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final priceBox = tester.getRect(find.descendant(
      of: find.byKey(const Key('price_input')),
      matching: find.byType(InputDecorator),
    ));
    final unitBox = tester.getRect(find.descendant(
      of: find.byKey(const Key('price_unit')),
      matching: find.byType(GestureDetector).first,
    ));

    // ignore: avoid_print
    print('Price rect: $priceBox | Unit rect: $unitBox');
    expect(priceBox.top, closeTo(unitBox.top, 0.5));
    expect(priceBox.height, closeTo(unitBox.height, 0.5));
  });
}

