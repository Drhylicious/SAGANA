import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:sagana/core/theme/app_theme.dart';
import 'package:sagana/presentation/widgets/shelf_life_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('ShelfLifeNote layout', () {
    testWidgets(
      'gives message full card width and places action below when action is provided',
      (tester) async {
        const message =
            'Past its shelf life: buyers cannot see or buy this listing. '
            'Check the produce and confirm it is still good (needs approval), '
            'or report it as rotten.';

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 340,
                  child: ShelfLifeNote(
                    icon: Icons.fact_check_outlined,
                    color: Colors.red,
                    text: message,
                    action: TextButton(
                      onPressed: () {},
                      child: const Text('Inspect in Manage Inventory'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final msgBox = tester.getRect(find.text(message));
        final actionBox = tester.getRect(
          find.text('Inspect in Manage Inventory'),
        );

        // Message should use the wide card area, not a narrow ~1-word column.
        expect(msgBox.width, greaterThan(220));
        // Action should sit below the message rather than beside it.
        expect(actionBox.top, greaterThanOrEqualTo(msgBox.bottom));
      },
    );
  });

  group('Rotten/Lost SQL contract', () {
    test(
      's06 cancels only unfulfilled orders and advises ordering a different product',
      () {
        final sql = File(
          'supabase_schema/supabase_schema_shelf_life_s06_rotten_sync_and_channels.sql',
        ).readAsStringSync();

        expect(
          sql,
          contains(
            "ord.status IN ('pending', 'approved', 'ready_for_pickup', 'out_for_delivery')",
          ),
        );
        expect(sql, contains('Please order a different product.'));
        expect(sql, isNot(contains('FROM cooperative_purchase_offers cpo')));
        expect(sql, contains('FROM cooperative_purchase_offers co'));
      },
    );

    test(
      'audit_fix_03 enforces Manager-only settings and audit_fix_04 preserves Delivered/Completed and Market Linking approval flow',
      () {
        final sql03 = File(
          'supabase_schema/supabase_schema_audit_fix_03_manager_only_settings_and_rotten_cancel.sql',
        ).readAsStringSync();
        final sql04 = File(
          'supabase_schema/supabase_schema_audit_fix_04_rotten_preserve_delivered_and_ml_approval.sql',
        ).readAsStringSync();

        // Manager-only enforcement for Cooperative Details, Delivery Settings, Capital Share Settings
        expect(sql03, contains('Only the Manager can change the Cooperative Details.'));
        expect(sql03, contains('Only the Manager can verify the cooperative contact number.'));
        expect(sql03, contains('Only the Manager can change the delivery fee rates.'));
        expect(sql03, contains('Only the Manager can switch Delivery on or off.'));
        expect(sql03, contains('Only the Manager can switch Pickup on or off.'));
        expect(sql03, contains('"capital_share_rates: manager update"'));

        // Delivered & Completed preserved for Marketplace Orders and Offer to Cooperative
        expect(
          sql04,
          contains(
            "AND ord.status IN ('pending', 'approved', 'ready_for_pickup', 'out_for_delivery')",
          ),
        );
        expect(
          sql04,
          contains("AND ord.status IN ('delivered', 'completed')"),
        );
        expect(
          sql04,
          contains("AND status IN ('pending', 'approved')"),
        );
        expect(sql04, contains("AND co.status = 'delivered'"));

        // Market Linking keeps Farmer Cancellation Request + Staff Approval flow
        expect(sql04, isNot(contains("set_config('sagana.ml_cancel_ok', '1', true)")));
        expect(
          sql04,
          contains('Submit a Market Linking cancellation request first'),
        );
        expect(sql04, contains('was marked as Rotten or Lost.'));
      },
    );

    test(
      'audit_fix_05 excludes fulfillment stages (ready_for_pickup, out_for_delivery) from Rotten/Lost cancellation',
      () {
        final sql05 = File(
          'supabase_schema/supabase_schema_audit_fix_05_rotten_exclude_fulfillment.sql',
        ).readAsStringSync();

        expect(sql05, contains("AND OLD.status IN ('pending', 'approved')"));
        expect(sql05, contains("AND ord.status IN ('pending', 'approved')"));
        expect(
          sql05,
          contains(
            "AND ord.status IN ('ready_for_pickup', 'out_for_delivery', 'delivered', 'completed')",
          ),
        );
        expect(
          sql05,
          contains(
            'This batch has orders already in fulfillment (Ready for Pickup or Out for Delivery)',
          ),
        );
      },
    );
  });
}
