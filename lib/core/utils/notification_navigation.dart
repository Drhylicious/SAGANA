import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/notification_model.dart';
import '../../routes/app_routes.dart';

/// Destination for a tapped notification: a GoRouter path and optional extra.
typedef NotificationTarget = ({String route, Object? extra});

/// Resolves where tapping [n] should navigate for [role]
/// (`'admin'`, `'officer'`, `'farmer'`, or `'buyer'`).
///
/// Uses the stored [NotificationModel.routeOnTap] when present, and falls back
/// to [NotificationModel.type] and [NotificationModel.title] so every
/// notification—including legacy rows or broadcasts without `route_on_tap`—
/// navigates to the relevant screen.
NotificationTarget resolveNotificationTarget(
  NotificationModel n, {
  required String role,
}) {
  final rawRoute = n.routeOnTap?.trim();
  if (rawRoute != null && rawRoute.isNotEmpty) {
    return (route: rawRoute, extra: n.routeExtra);
  }

  final title = n.title.toLowerCase();
  final isStaff = role == 'admin' || role == 'officer';

  if (isStaff) {
    return _resolveStaffTarget(n.type, title, n.routeExtra);
  }
  if (role == 'buyer') {
    return _resolveBuyerTarget(n.type, title, n.routeExtra);
  }
  return _resolveFarmerTarget(n.type, title, n.routeExtra);
}

const Set<String> _shellBranchRoots = {
  AppRoutes.adminDashboard,
  AppRoutes.farmerManagement,
  AppRoutes.adminMarketplace,
  AppRoutes.loanDashboard,
  AppRoutes.operationalReports,
  AppRoutes.farmerDashboard,
  AppRoutes.harvestHub,
  AppRoutes.myListings,
  AppRoutes.farmerAnalytics,
  AppRoutes.farmerProfile,
  AppRoutes.marketplaceBrowse,
  AppRoutes.myOrders,
  AppRoutes.priceMonitoring,
  AppRoutes.buyerAccount,
};

/// Marks nothing (caller handles read state); navigates to the resolved target.
void openNotification(
  BuildContext context,
  NotificationModel n, {
  required String role,
}) {
  final target = resolveNotificationTarget(n, role: role);
  if (_shellBranchRoots.contains(target.route)) {
    if (target.extra != null) {
      context.go(target.route, extra: target.extra);
    } else {
      context.go(target.route);
    }
    return;
  }
  if (target.extra != null) {
    context.push(target.route, extra: target.extra);
  } else {
    context.push(target.route);
  }
}

NotificationTarget _resolveStaffTarget(
  NotificationType type,
  String title,
  String? extra,
) {
  switch (type) {
    case NotificationType.order:
      return extra != null && extra.isNotEmpty
          ? (route: AppRoutes.adminOrderDetail, extra: extra)
          : (route: AppRoutes.adminOrders, extra: null);
    case NotificationType.listing:
    case NotificationType.listingSubmitted:
      if (title.contains('market linking') || title.contains('ginger')) {
        return (route: AppRoutes.marketLinking, extra: null);
      }
      return (route: AppRoutes.pendingApprovals, extra: null);
    case NotificationType.loan:
    case NotificationType.loanOverdue:
      if (title.contains('request')) {
        return (route: AppRoutes.loanRequests, extra: null);
      }
      if (extra != null && extra.isNotEmpty) {
        return (route: AppRoutes.loanDetails, extra: extra);
      }
      return (route: AppRoutes.loanDashboard, extra: null);
    case NotificationType.price:
      return (route: AppRoutes.priceManagement, extra: null);
    case NotificationType.cropRequest:
      return (route: AppRoutes.cropRequestApproval, extra: null);
    case NotificationType.cooperativeOffer:
      return extra != null && extra.isNotEmpty
          ? (route: AppRoutes.offerDetail, extra: extra)
          : (route: AppRoutes.offerToCooperative, extra: null);
    case NotificationType.program:
      if (title.contains('enrollment')) {
        return (route: AppRoutes.programEnrollmentRequests, extra: null);
      }
      if (title.contains('assistance')) {
        return (route: AppRoutes.loanRequests, extra: null);
      }
      return (route: AppRoutes.programManagement, extra: null);
    case NotificationType.capital:
      return (route: AppRoutes.memberContributionReport, extra: null);
    case NotificationType.memberPending:
    case NotificationType.memberRegistered:
    case NotificationType.memberUpdated:
    case NotificationType.memberApproved:
    case NotificationType.memberRejected:
      return (route: AppRoutes.farmerManagement, extra: null);
    case NotificationType.lowStock:
    case NotificationType.stockDepleted:
      return (route: AppRoutes.adminInventory, extra: null);
    case NotificationType.sync:
      return (route: AppRoutes.adminDashboard, extra: null);
    case NotificationType.system:
      if (title.contains('bod meeting')) {
        return (route: AppRoutes.adminCalendar, extra: null);
      }
      if (title.contains('monthly contribution')) {
        return (route: AppRoutes.memberContributionReport, extra: null);
      }
      if (title.contains('market linking') || title.contains('ginger')) {
        return (route: AppRoutes.marketLinking, extra: null);
      }
      if (title.contains('buyer')) {
        return (route: AppRoutes.buyerManagement, extra: null);
      }
      if (title.contains('order')) {
        return (route: AppRoutes.adminOrders, extra: null);
      }
      if (title.contains('listing')) {
        return (route: AppRoutes.pendingApprovals, extra: null);
      }
      if (title.contains('loan')) {
        return (route: AppRoutes.loanDashboard, extra: null);
      }
      if (title.contains('assistance')) {
        return (route: AppRoutes.loanRequests, extra: null);
      }
      if (title.contains('program') || title.contains('outcome')) {
        return (route: AppRoutes.programManagement, extra: null);
      }
      if (title.contains('shelf-life') || title.contains('stock')) {
        return (route: AppRoutes.adminInventory, extra: null);
      }
      if (title.contains('price')) {
        return (route: AppRoutes.priceManagement, extra: null);
      }
      return (route: AppRoutes.adminDashboard, extra: null);
  }
}

NotificationTarget _resolveFarmerTarget(
  NotificationType type,
  String title,
  String? extra,
) {
  switch (type) {
    case NotificationType.order:
      return extra != null && extra.isNotEmpty
          ? (route: AppRoutes.farmerOrderDetail, extra: extra)
          : (route: AppRoutes.farmerMyOrders, extra: null);
    case NotificationType.listing:
    case NotificationType.listingSubmitted:
      return (route: AppRoutes.myListings, extra: null);
    case NotificationType.loan:
    case NotificationType.loanOverdue:
      if (title.contains('request') || title.contains('referral')) {
        return (route: AppRoutes.myLoanRequests, extra: null);
      }
      return (route: AppRoutes.myLoans, extra: null);
    case NotificationType.price:
      return (route: AppRoutes.viewMarket, extra: null);
    case NotificationType.cropRequest:
      return (route: AppRoutes.cropListing, extra: null);
    case NotificationType.cooperativeOffer:
      return extra != null && extra.isNotEmpty
          ? (route: AppRoutes.farmerCoopOfferDetail, extra: extra)
          : (route: AppRoutes.farmerCoopOffers, extra: null);
    case NotificationType.program:
      if (title.contains('purchase')) {
        return (route: AppRoutes.farmerMyOrders, extra: null);
      }
      return (route: AppRoutes.myProgramsEnrolled, extra: null);
    case NotificationType.capital:
      return (route: AppRoutes.benefitsTracking, extra: null);
    case NotificationType.sync:
      return (route: AppRoutes.farmerDashboard, extra: null);
    case NotificationType.memberPending:
    case NotificationType.memberRegistered:
    case NotificationType.memberUpdated:
    case NotificationType.memberApproved:
    case NotificationType.memberRejected:
    case NotificationType.lowStock:
    case NotificationType.stockDepleted:
    case NotificationType.system:
      if (title.contains('monthly contribution')) {
        return (route: AppRoutes.benefitsTracking, extra: null);
      }
      if (title.contains('market linking') ||
          title.contains('ginger') ||
          title.contains('join request') ||
          title.contains('cancellation')) {
        return (route: AppRoutes.myMarketLinking, extra: null);
      }
      if (title.contains('harvest')) {
        return (route: AppRoutes.harvestHistory, extra: null);
      }
      if (title.contains('check your') || title.contains('shelf')) {
        return (route: AppRoutes.manageInventory, extra: extra);
      }
      if (title.contains('restrict')) {
        return (route: AppRoutes.myRestrictions, extra: null);
      }
      if (title.contains('order') || title.contains('purchase')) {
        return (route: AppRoutes.farmerMyOrders, extra: null);
      }
      if (title.contains('listing')) {
        return (route: AppRoutes.myListings, extra: null);
      }
      if (title.contains('loan')) {
        return (route: AppRoutes.myLoans, extra: null);
      }
      if (title.contains('program') ||
          title.contains('assistance') ||
          title.contains('distribution') ||
          title.contains('return') ||
          title.contains('outcome')) {
        return (route: AppRoutes.myProgramsEnrolled, extra: null);
      }
      return (route: AppRoutes.farmerDashboard, extra: null);
  }
}

NotificationTarget _resolveBuyerTarget(
  NotificationType type,
  String title,
  String? extra,
) {
  switch (type) {
    case NotificationType.order:
      return extra != null && extra.isNotEmpty
          ? (route: AppRoutes.orderDetail, extra: extra)
          : (route: AppRoutes.myOrders, extra: null);
    case NotificationType.price:
      return (route: AppRoutes.priceMonitoring, extra: null);
    case NotificationType.listing:
    case NotificationType.listingSubmitted:
      return (route: AppRoutes.marketplaceBrowse, extra: null);
    case NotificationType.loan:
    case NotificationType.sync:
    case NotificationType.system:
    case NotificationType.loanOverdue:
    case NotificationType.memberPending:
    case NotificationType.memberRegistered:
    case NotificationType.memberUpdated:
    case NotificationType.memberApproved:
    case NotificationType.memberRejected:
    case NotificationType.lowStock:
    case NotificationType.stockDepleted:
    case NotificationType.cropRequest:
    case NotificationType.cooperativeOffer:
    case NotificationType.program:
    case NotificationType.capital:
      if (title.contains('order')) {
        return extra != null && extra.isNotEmpty
            ? (route: AppRoutes.orderDetail, extra: extra)
            : (route: AppRoutes.myOrders, extra: null);
      }
      if (title.contains('price')) {
        return (route: AppRoutes.priceMonitoring, extra: null);
      }
      if (title.contains('account') || title.contains('profile')) {
        return (route: AppRoutes.buyerAccount, extra: null);
      }
      return (route: AppRoutes.marketplaceBrowse, extra: null);
  }
}
