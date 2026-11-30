import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/presentation/widgets/fixed_farmer_address_fields.dart';

Widget _host(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('shows the five fixed values, locked, and three editable fields', (
    tester,
  ) async {
    final street = TextEditingController();
    final building = TextEditingController();
    final houseNo = TextEditingController();
    addTearDown(street.dispose);
    addTearDown(building.dispose);
    addTearDown(houseNo.dispose);

    await tester.pumpWidget(
      _host(
        FixedFarmerAddressFields(
          streetController: street,
          buildingController: building,
          houseNoController: houseNo,
        ),
      ),
    );

    // Prefilled the moment the step opens.
    for (final value in [
      'MIMAROPA Region',
      'Marinduque',
      'Torrijos',
      'Payanas',
      '4903',
    ]) {
      expect(find.text(value), findsOneWidget, reason: '$value is prefilled');
    }

    // The five fixed area values are locked summary chips (not editable inputs);
    // only the three street/building/house-no fields below them accept text.
    for (final key in ['region', 'province', 'city', 'barangay', 'postal']) {
      expect(
        find.byKey(ValueKey('fixed-address-$key')),
        findsOneWidget,
        reason: 'locked summary chip for $key',
      );
    }
    final fields = tester.widgetList<EditableText>(find.byType(EditableText));
    expect(fields.length, 3);
    expect(fields.map((f) => f.readOnly), everyElement(isFalse));

    // The editable ones take input.
    await tester.enterText(find.byType(TextFormField).at(0), 'Rizal Street');
    await tester.enterText(find.byType(TextFormField).at(2), '12');
    expect(street.text, 'Rizal Street');
    expect(houseNo.text, '12');
  });

  testWidgets('street and house number are required, building is not', (
    tester,
  ) async {
    final formKey = GlobalKey<FormState>();
    final street = TextEditingController();
    final building = TextEditingController();
    final houseNo = TextEditingController();
    addTearDown(street.dispose);
    addTearDown(building.dispose);
    addTearDown(houseNo.dispose);

    await tester.pumpWidget(
      _host(
        Form(
          key: formKey,
          child: FixedFarmerAddressFields(
            streetController: street,
            buildingController: building,
            houseNoController: houseNo,
          ),
        ),
      ),
    );

    expect(formKey.currentState!.validate(), isFalse);
    await tester.pump();
    // Two "required" messages: street and house number. Not building.
    expect(find.text('This field is required.'), findsNWidgets(2));

    street.text = 'Rizal Street';
    houseNo.text = '12';
    expect(formKey.currentState!.validate(), isTrue);
  });
}
