import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/core/l10n/app_localizations.dart';
import 'package:sagana/core/utils/notification_navigation.dart';
import 'package:sagana/data/models/buyer_activity_model.dart';
import 'package:sagana/data/models/notification_model.dart';
import 'package:sagana/presentation/widgets/buyer_activity_card.dart';
import 'package:sagana/routes/app_routes.dart';

NotificationModel _notif({
  NotificationType type = NotificationType.system,
  String title = 'Notice',
  String? routeOnTap,
  String? routeExtra,
}) =>
    NotificationModel(
      id: 'n1',
      userId: 'u1',
      type: type,
      title: title,
      body: 'Body',
      isRead: false,
      createdAt: DateTime(2026, 11, 26, 10, 0),
      routeOnTap: routeOnTap,
      routeExtra: routeExtra,
    );

void main() {
  group('resolveNotificationTarget', () {
    test('uses stored routeOnTap and routeExtra when present', () {
      final target = resolveNotificationTarget(
        _notif(
          type: NotificationType.order,
          routeOnTap: AppRoutes.orderDetail,
          routeExtra: 'order-123',
        ),
        role: 'buyer',
      );
      expect(target.route, AppRoutes.orderDetail);
      expect(target.extra, 'order-123');
    });

    test('resolves fallback route for staff when routeOnTap is null', () {
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.cropRequest, title: 'New crop request'),
          role: 'admin',
        ).route,
        AppRoutes.cropRequestApproval,
      );
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.system, title: 'BOD Meeting in 3 days'),
          role: 'officer',
        ).route,
        AppRoutes.adminCalendar,
      );
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.loanOverdue, title: 'Overdue loan'),
          role: 'admin',
        ).route,
        AppRoutes.loanDashboard,
      );
    });

    test('resolves fallback route for farmer when routeOnTap is null', () {
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.cooperativeOffer, title: 'New cooperative offer'),
          role: 'farmer',
        ).route,
        AppRoutes.farmerCoopOffers,
      );
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.system, title: 'Monthly contribution reminder'),
          role: 'farmer',
        ).route,
        AppRoutes.benefitsTracking,
      );
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.price, title: 'Price Update: Palay'),
          role: 'farmer',
        ).route,
        AppRoutes.viewMarket,
      );
    });

    test('resolves fallback route for buyer when routeOnTap is null', () {
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.order, title: 'Order Approved', routeExtra: 'ord-1'),
          role: 'buyer',
        ),
        (route: AppRoutes.orderDetail, extra: 'ord-1'),
      );
      expect(
        resolveNotificationTarget(
          _notif(type: NotificationType.price, title: 'Price Update: Corn'),
          role: 'buyer',
        ).route,
        AppRoutes.priceMonitoring,
      );
    });
  });

  group('Tagalog localization', () {
    test('new and updated Tagalog keys are non-empty and translated', () {
      final tl = lookupAppLocalizations(const Locale('tl'));
      expect(tl.progTabRottenLost(3), 'Sira/Nawala (3)');
      expect(tl.priceModeFixed, 'Takdang Presyo');
      expect(tl.supportLblManager, 'Tagapamahala');
      expect(tl.supportLblOfficer, 'Opisyal');
    });
  });

  group('Activity date grouping', () {
    test('groupBuyerActivityByDate converts UTC timestamps to local date', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final utcNow = DateTime.now().toUtc();
      final items = [
        BuyerActivityItem(
          id: '1',
          type: BuyerActivityType.order,
          title: 'Order Placed',
          subtitle: 'Corn',
          timestamp: utcNow,
        ),
      ];
      final grouped = groupBuyerActivityByDate(items, en);
      expect(grouped.containsKey(en.buyerActivityToday), isTrue);
    });
  });
}
