import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/core/theme/app_theme.dart';
import 'package:sagana/data/services/hive_service.dart';
import 'package:sagana/presentation/screens/admin/crop_request_approval_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/fake_supabase.dart';
import 'support/ignore_font_errors.dart';
import 'support/test_storage_mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fakeHttp = FakeSupabaseHttp();

  setUpAll(() async {
    mockStorageChannels();
    mockConnectivityOnline();
    final dir = Directory.systemTemp.createTempSync('sagana_crop_req_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    await HiveService.init();
    await HiveService.saveUserSession(
      userId: 'admin-1',
      email: 'admin@example.com',
      role: 'admin',
    );
    await Supabase.initialize(
      url: 'http://localhost:54321',
      publishableKey: 'test-key',
      httpClient: fakeHttp,
    );
  });

  testWidgets(
    'CropRequestApprovalScreen shows Requests (n) and Approved (n) tabs, '
    'and approval modal has Approve only (no Storage Life, Notes, or Reject)',
    (tester) async {
      await runIgnoringFontErrors(() async {
        fakeHttp.on('GET /rest/v1/crop_requests', (req) {
          if (req.url.query.contains('status=eq.pending')) {
            return [
              {
                'id': 'req-1',
                'farmer_id': 'f-1',
                'requested_name': 'Corn',
                'category': 'Fruit',
                'crop_type': 'open_market',
                'shelf_life_days': 7,
                'status': 'pending',
                'created_at': '2026-11-27T10:00:00Z',
                'reviewed_at': null,
              },
            ];
          }
          if (req.url.query.contains('status=eq.approved')) {
            return [
              {
                'id': 'req-2',
                'farmer_id': 'f-1',
                'requested_name': 'Okra',
                'category': 'Vegetable',
                'crop_type': 'open_market',
                'shelf_life_days': 5,
                'status': 'approved',
                'created_at': '2026-11-26T10:00:00Z',
                'reviewed_at': '2026-11-26T12:00:00Z',
              },
              {
                'id': 'req-3',
                'farmer_id': 'f-1',
                'requested_name': 'Sitaw',
                'category': 'Vegetable',
                'crop_type': 'sp3_cooperative',
                'shelf_life_days': 4,
                'status': 'approved',
                'created_at': '2026-11-25T10:00:00Z',
                'reviewed_at': '2026-11-25T12:00:00Z',
              },
            ];
          }
          return [];
        });

        fakeHttp.on('GET /rest/v1/user_information', (_) {
          return [
            {'user_id': 'f-1', 'full_name': 'John Harold Revilloza'},
          ];
        });

        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: const CropRequestApprovalScreen(),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final l10n = AppLocalizations.of(
          tester.element(find.byType(CropRequestApprovalScreen)),
        );

        // Both tabs display counts with the new terminology.
        expect(find.text('Requests (1)'), findsOneWidget);
        expect(find.text('Approved (2)'), findsOneWidget);
        expect(find.text('Corn'), findsOneWidget);

        // Open approval modal.
        await tester.tap(find.text('Corn'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Market Type label (not Crop Type), Approve only, no Storage Life / Notes / Reject.
        expect(find.text(l10n.cropRequestCropTypeLabel), findsOneWidget);
        expect(find.text('Market Type'), findsOneWidget);
        expect(find.text('Crop Type *'), findsNothing);
        expect(find.text(l10n.farmerMgmtApproveAction), findsOneWidget);
        expect(find.text(l10n.commonReject), findsNothing);
        expect(find.byType(TextFormField), findsNothing);
        expect(find.textContaining('Notes'), findsNothing);
      });
    },
  );

  test(
    'CropManagementScreen and CropRepository scope duplicate checks by crop_type',
    () {
      final mgmt = File(
        'lib/presentation/screens/admin/crop_management_screen.dart',
      ).readAsStringSync();
      expect(mgmt, contains(".eq('crop_type', cropType)"));

      final repo = File(
        'lib/data/repositories/crop_repository.dart',
      ).readAsStringSync();
      expect(repo, contains("catalogQuery.eq('crop_type', cropType)"));
      expect(repo, contains("pendingQuery.eq('crop_type', cropType)"));
    },
  );
}
