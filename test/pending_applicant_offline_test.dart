import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sagana/data/services/connectivity_service.dart';
import 'package:sagana/data/services/hive_service.dart';
import 'package:sagana/data/services/offline_actions.dart';
import 'package:sagana/data/services/offline_cache.dart';
import 'package:sagana/data/services/offline_preload.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/fake_supabase.dart';
import 'support/test_storage_mocks.dart';

void _mockConnectivityOffline() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/connectivity'),
        (call) async => call.method == 'check' ? 'none' : null,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fakeHttp = FakeSupabaseHttp();

  setUpAll(() async {
    mockStorageChannels();
    mockConnectivityOnline();
    final dir = Directory.systemTemp.createTempSync('sagana_pending_offline');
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
    await Supabase.initialize(
      url: 'http://localhost:54321',
      publishableKey: 'test-key',
      httpClient: fakeHttp,
    );
  });

  tearDown(() async {
    for (final a in HiveService.getOfflineActions()) {
      await HiveService.removeOfflineAction(a.key);
    }
    mockConnectivityOnline();
    await ConnectivityService.instance.checkConnectivity();
  });

  group('Pending Applicant vs Approved Farmer offline services', () {
    test(
      'OfflineCache.load bypasses snapshot read/write for pending farmers, '
      'while caching for active farmers',
      () async {
        // Pending farmer: must never cache or serve stale cache offline.
        await HiveService.saveUserSession(
          userId: 'pending-u1',
          email: 'p@example.com',
          role: 'farmer',
        );
        await HiveService.saveMemberStatus('pending');

        var fetchCount = 0;
        final live = await OfflineCache.load(
          screen: 'test_crops_pending',
          fetch: () async {
            fetchCount++;
            return [
              {'name': 'Tomato'},
            ];
          },
        );
        expect(live, [
          {'name': 'Tomato'},
        ]);
        expect(fetchCount, 1);
        expect(
          HiveService.cacheBox.get('pending-u1::test_crops_pending'),
          isNull,
        );

        await expectLater(
          OfflineCache.load(
            screen: 'test_crops_pending',
            fetch: () async => throw http.ClientException('offline'),
          ),
          throwsA(isA<http.ClientException>()),
        );

        // Approved farmer: still caches and serves snapshot offline.
        await HiveService.saveUserSession(
          userId: 'active-u1',
          email: 'a@example.com',
          role: 'farmer',
        );
        await HiveService.saveMemberStatus('active');

        final activeLive = await OfflineCache.load(
          screen: 'test_crops_active',
          fetch: () async => [
            {'name': 'Ginger'},
          ],
        );
        expect(activeLive, [
          {'name': 'Ginger'},
        ]);
        expect(
          HiveService.cacheBox.get('active-u1::test_crops_active'),
          isNotNull,
        );

        final activeOffline = await OfflineCache.load(
          screen: 'test_crops_active',
          fetch: () async => throw http.ClientException('offline'),
        );
        expect(activeOffline, [
          {'name': 'Ginger'},
        ]);
      },
    );

    test(
      'OfflineActions.run blocks offline queueing for pending farmers, '
      'while allowing queueing for active farmers',
      () async {
        _mockConnectivityOffline();
        await ConnectivityService.instance.checkConnectivity();
        expect(ConnectivityService.instance.isOnline, isFalse);

        // Pending farmer: blocked even if queueWhenOffline is true.
        await HiveService.saveUserSession(
          userId: 'pending-u2',
          email: 'p2@example.com',
          role: 'farmer',
        );
        await HiveService.saveMemberStatus('pending');

        await expectLater(
          OfflineActions.run(
            kind: 'crop_add',
            payload: {'name': 'Okra'},
            queueWhenOffline: true,
            online: () async {},
          ),
          throwsA(isA<OfflineActionBlocked>()),
        );
        expect(HiveService.getOfflineActions(), isEmpty);

        // Approved farmer: queued as expected.
        await HiveService.saveUserSession(
          userId: 'active-u2',
          email: 'a2@example.com',
          role: 'farmer',
        );
        await HiveService.saveMemberStatus('active');

        final outcome = await OfflineActions.run(
          kind: 'crop_add',
          payload: {'name': 'Okra'},
          queueWhenOffline: true,
          online: () async {},
        );
        expect(outcome, SaveOutcome.queued);
        expect(HiveService.getOfflineActions(), hasLength(1));
      },
    );

    test('OfflinePreload.run does nothing for pending farmers', () async {
      fakeHttp.requests.clear();
      await HiveService.saveUserSession(
        userId: 'pending-u3',
        email: 'p3@example.com',
        role: 'farmer',
      );
      await HiveService.saveMemberStatus('pending');

      await OfflinePreload.run();
      expect(fakeHttp.requests, isEmpty);
    });
  });

  group('Pending Applicant screens & sync gating', () {
    test('PendingApplicantScreen keeps screens visible and relies on ConnectivityOverlay', () {
      final src = File(
        'lib/presentation/screens/farmer/pending_applicant_screen.dart',
      ).readAsStringSync();
      expect(src, isNot(contains('_PendingOfflineNotice')));
      expect(src, contains('ConnectivityService.instance.onConnectivityChanged'));

      final overlay = File(
        'lib/presentation/widgets/connectivity_overlay.dart',
      ).readAsStringSync();
      expect(overlay, contains("HiveService.getMemberStatus() == 'active'"));
      expect(overlay, contains('connectivityOfflinePending'));
      expect(overlay, contains('connectivityOnlinePending'));
    });

    test('PendingHomeView disables Review & Edit when offline', () {
      final src = File(
        'lib/presentation/widgets/pending_applicant_views.dart',
      ).readAsStringSync();
      expect(src, contains('isOnline && !isBusy ? onEditDetails : null'));
    });

    test('SyncService requires active status for farmer sync', () {
      final src = File('lib/data/services/sync_service.dart').readAsStringSync();
      expect(src, contains("HiveService.getMemberStatus() == 'active'"));
    });
  });
}
