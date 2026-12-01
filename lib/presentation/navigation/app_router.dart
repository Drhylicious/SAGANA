import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/animations/app_page_transitions.dart';
import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import '../../data/models/export_model.dart';
import '../../data/models/farmer_crop_model.dart';
import '../../data/models/farmer_market_rate_model.dart';
import '../../data/services/hive_service.dart';
import '../../data/services/auth_service.dart';
import '../../data/services/guest_mode_service.dart';
import '../../data/services/staff_permission_service.dart';
import '../../presentation/screens/auth/login_screen.dart';
import '../../presentation/screens/auth/welcome_screen.dart';
import '../../presentation/screens/shared/guest_screens.dart';
import '../../presentation/screens/auth/account_selection_screen.dart';
import '../../presentation/screens/auth/register_screen.dart';
import '../../presentation/screens/auth/reset_password_screen.dart';
import '../../presentation/screens/auth/force_password_change_screen.dart';
import '../../presentation/screens/farmer/create_listing_screen.dart';
import '../../presentation/screens/farmer/edit_listing_screen.dart';
import '../../presentation/screens/shared/listing_history_screen.dart';
import '../../presentation/screens/admin/listing_edit_request_screen.dart';
import '../../presentation/screens/farmer/crop_listing_screen.dart';
import '../../presentation/screens/farmer/crop_details_screen.dart';
import '../../presentation/screens/farmer/select_crop_screen.dart';
import '../../presentation/screens/farmer/view_market_screen.dart';
import '../../presentation/screens/farmer/market_rate_details_screen.dart';
import '../../presentation/screens/farmer/edit_farm_details_screen.dart';
import '../../presentation/screens/farmer/farmer_analytics_screen.dart';
import '../../presentation/screens/farmer/farmer_dashboard_screen.dart';
import '../../presentation/screens/farmer/farmer_notifications_screen.dart';
import '../../presentation/screens/farmer/farmer_profile_screen.dart';
import '../../presentation/screens/farmer/farmer_recent_activity_screen.dart';
import '../../presentation/screens/farmer/farmer_settings_screen.dart';
import '../../presentation/screens/farmer/farmer_transaction_history_screen.dart';
import '../../presentation/screens/farmer/farmer_edit_profile_screen.dart';
import '../../presentation/screens/farmer/harvest_entry_form_screen.dart';
import '../../presentation/screens/farmer/harvest_history_screen.dart';
import '../../presentation/screens/farmer/harvest_hub_screen.dart';
import '../../presentation/screens/farmer/farmer_listing_detail_screen.dart';
import '../../presentation/screens/farmer/farmer_orders_screen.dart';
import '../../presentation/screens/farmer/listing_success_screen.dart';
import '../../presentation/screens/farmer/manage_inventory_screen.dart';
import '../../presentation/screens/farmer/benefits_tracking_screen.dart';
import '../../presentation/screens/admin/capital_share_settings_screen.dart';
import '../../presentation/screens/admin/farmer_documents_screen.dart';
import '../../presentation/screens/farmer/my_expenses_screen.dart';
import '../../presentation/screens/farmer/my_listings_screen.dart';
import '../../data/models/marketplace_listing_model.dart';
import '../../presentation/screens/farmer/my_loans_screen.dart';
import '../../presentation/screens/farmer/my_restrictions_screen.dart';
import '../../presentation/screens/farmer/request_loan_screen.dart';
import '../../presentation/screens/farmer/my_loan_requests_screen.dart';
import '../../presentation/screens/farmer/my_loan_history_screen.dart';
import '../../presentation/screens/farmer/my_payment_history_screen.dart';
import '../../presentation/screens/admin/loan_requests_screen.dart';
import '../../presentation/screens/farmer/my_programs_screen.dart';
import '../../presentation/screens/farmer/received_items_screen.dart';
import '../../presentation/screens/farmer/browse_programs_screen.dart';
import '../../presentation/screens/farmer/program_details_screen.dart';
import '../../data/models/farmer_profile_model.dart';
import '../../data/models/program_model.dart';
import '../../data/models/program_enrollment_request_model.dart';
import '../../presentation/screens/farmer/my_market_linking_screen.dart';
import '../../presentation/screens/farmer/pending_applicant_screen.dart';
import '../../presentation/screens/farmer/pending_review_details_screen.dart';
import '../../presentation/screens/admin/admin_dashboard_screen.dart';
import '../../presentation/screens/admin/add_new_member_screen.dart';
import '../../presentation/screens/admin/admin_activity_screen.dart';
import '../../presentation/screens/admin/admin_profile_screen.dart';
import '../../presentation/screens/shared/about_sagana_screen.dart';
import '../../presentation/screens/shared/about_cooperative_screen.dart';
import '../../presentation/screens/shared/privacy_policy_screen.dart';
import '../../presentation/screens/shared/terms_of_use_screen.dart';
import '../../presentation/screens/admin/admin_settings_screen.dart';
import '../../presentation/screens/admin/admin_edit_profile_screen.dart';
import '../../presentation/screens/admin/create_officer_account_screen.dart';
import '../../presentation/screens/admin/manage_accounts_screen.dart';
import '../../presentation/screens/admin/staff_accountability_screen.dart';
import '../../presentation/screens/admin/crop_management_screen.dart';
import '../../presentation/screens/admin/crop_request_approval_screen.dart';
import '../../presentation/screens/admin/program_products_screen.dart';
import '../../presentation/screens/admin/loan_item_management_screen.dart';
import '../../presentation/screens/admin/program_management_screen.dart';
import '../../presentation/screens/admin/program_enrollment_requests_screen.dart';
import '../../presentation/screens/admin/admin_inventory_screen.dart';
import '../../presentation/screens/admin/farmer_details_screen.dart';
import '../../presentation/screens/admin/loan_dashboard_screen.dart';
import '../../presentation/screens/admin/farmer_management_screen.dart';
import '../../presentation/screens/admin/issue_new_loan_screen.dart';
import '../../presentation/screens/admin/notification_broadcast_screen.dart';
import '../../presentation/screens/admin/all_listings_screen.dart';
import '../../presentation/screens/admin/pending_approvals_screen.dart';
import '../../presentation/screens/admin/price_management_screen.dart';
import '../../presentation/screens/admin/supply_chain_screen.dart';
import '../../presentation/screens/admin/market_linking_screen.dart';
import '../../presentation/screens/admin/da_amad_enrollment_screen.dart';
import '../../presentation/screens/admin/listing_review_screen.dart';
import '../../presentation/screens/admin/operational_reports_screen.dart';
import '../../presentation/screens/admin/record_payment_screen.dart';
import '../../presentation/screens/admin/harvest_report_screen.dart';
import '../../presentation/screens/admin/sales_report_screen.dart';
import '../../presentation/screens/admin/member_contribution_report_screen.dart';
import '../../presentation/screens/admin/export_center_screen.dart';
import '../../presentation/screens/admin/report_history_screen.dart';
import '../../presentation/screens/admin/admin_notifications_screen.dart';
import '../../presentation/screens/admin/cooperative_stock_report_screen.dart';
import '../../presentation/screens/admin/expense_report_screen.dart';
import '../../presentation/screens/admin/loan_report_screen.dart';
import '../../presentation/screens/admin/loan_history_screen.dart';
import '../../presentation/screens/admin/loan_details_screen.dart';
import '../../presentation/screens/admin/analytics_dashboard_screen.dart';
import '../../presentation/screens/admin/admin_calendar_screen.dart';
import '../../presentation/screens/admin/admin_route_placeholder_screen.dart';
import '../../presentation/screens/admin/broadcast_history_screen.dart';
import '../../presentation/screens/admin/farmer_harvest_history_screen.dart';
import '../../presentation/screens/admin/marketplace_dashboard_screen.dart';
import '../../presentation/screens/admin/offer_to_cooperative_screen.dart';
import '../../presentation/screens/shared/coop_offer_negotiation_screen.dart';
import '../../presentation/screens/farmer/farmer_coop_offers_screen.dart';
import '../../presentation/screens/admin/buyer_management_screen.dart';
import '../../presentation/screens/admin/buyer_details_screen.dart';
import '../../presentation/screens/admin/buyer_order_history_screen.dart';
import '../../presentation/screens/admin/order_management_screen.dart';
import '../../presentation/screens/admin/admin_order_detail_screen.dart'
    as admin_order_detail;
import '../../presentation/screens/admin/admin_program_order_detail_screen.dart';
import '../../presentation/screens/admin/cooperative_details_screen.dart';
import '../../presentation/screens/admin/delivery_settings_screen.dart';
import '../../presentation/screens/farmer/cooperative_product_details_screen.dart';
import '../../presentation/screens/farmer/farmer_program_order_detail_screen.dart';
import '../../data/models/cooperative_product_model.dart';
import '../../presentation/screens/buyer/marketplace_browse_screen.dart';
import '../../presentation/screens/buyer/listing_details_screen.dart';
import '../../presentation/screens/buyer/cart_screen.dart';
import '../../presentation/screens/buyer/cart_checkout_result_screen.dart';
import '../../data/models/cart_item_model.dart';
import '../../presentation/screens/buyer/order_success_screen.dart';
import '../../presentation/screens/buyer/my_orders_screen.dart';
import '../../presentation/screens/buyer/order_detail_screen.dart';
import '../../presentation/screens/buyer/price_monitoring_screen.dart';
import '../../presentation/screens/buyer/buyer_account_screen.dart';
import '../../presentation/screens/buyer/buyer_edit_profile_screen.dart';
import '../../presentation/screens/buyer/buyer_settings_screen.dart';
import '../../presentation/screens/buyer/my_addresses_screen.dart';
import '../../presentation/screens/buyer/add_edit_address_screen.dart';
import '../../presentation/screens/buyer/checkout_screen.dart';
import '../../data/models/buyer_address_model.dart';
import '../../presentation/screens/buyer/buyer_recent_activity_screen.dart';
import '../../presentation/screens/buyer/buyer_notifications_screen.dart';
import '../../presentation/screens/splash_screen.dart';
import '../../presentation/shell/admin_shell_screen.dart';
import '../../presentation/shell/buyer_shell_screen.dart';
import '../../presentation/shell/farmer_shell_screen.dart';
import '../../routes/app_routes.dart';

class AppRouter {
  AppRouter._();

  static final rootNavigatorKey = GlobalKey<NavigatorState>();
  static final homeNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'home');
  static final harvestNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'harvest',
  );
  static final marketNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'market',
  );
  static final analyticsNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'analytics',
  );
  static final profileNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'profile',
  );

  // ── Admin branch keys ──────────────────────────────────────────────────────
  static final adminDashboardKey = GlobalKey<NavigatorState>(
    debugLabel: 'adminDashboard',
  );
  static final adminFarmersKey = GlobalKey<NavigatorState>(
    debugLabel: 'adminFarmers',
  );
  static final adminListingsKey = GlobalKey<NavigatorState>(
    debugLabel: 'adminListings',
  );
  static final adminLoansKey = GlobalKey<NavigatorState>(
    debugLabel: 'adminLoans',
  );
  static final adminReportsKey = GlobalKey<NavigatorState>(
    debugLabel: 'adminReports',
  );

  // ── Buyer branch keys ──────────────────────────────────────────────────────
  static final buyerBrowseKey = GlobalKey<NavigatorState>(
    debugLabel: 'buyerBrowse',
  );
  static final buyerOrdersKey = GlobalKey<NavigatorState>(
    debugLabel: 'buyerOrders',
  );
  static final buyerPricesKey = GlobalKey<NavigatorState>(
    debugLabel: 'buyerPrices',
  );
  static final buyerAccountKey = GlobalKey<NavigatorState>(
    debugLabel: 'buyerAccount',
  );

  // Tracks whether this app instance has completed its first redirect
  // check yet. Resets to false on every fresh app boot (cold load or
  // browser refresh, since that reboots the whole Dart runtime), so each
  // reload is forced through splash exactly once, then stays true for
  // the rest of that session.
  static bool _hasBootstrapped = false;

  // Screens a signed-out visitor may open. Guest Mode is read-only: it gets the
  // public Welcome/auth screens, the shared Support & Info pages, and only the
  // tab screens (plus public listing details) of the mode it is exploring.
  static const _publicPaths = {
    AppRoutes.splash,
    AppRoutes.welcome,
    AppRoutes.login,
    AppRoutes.register,
    AppRoutes.registerFarmer,
    AppRoutes.registerBuyer,
    AppRoutes.resetPasswordCallback,
    AppRoutes.aboutSagana,
    AppRoutes.aboutCooperative,
    AppRoutes.privacyPolicy,
    AppRoutes.termsOfUse,
  };
  static const _guestBuyerPaths = {
    AppRoutes.marketplaceBrowse,
    AppRoutes.listingDetails,
    AppRoutes.myOrders,
    AppRoutes.priceMonitoring,
    AppRoutes.buyerAccount,
  };
  static const _guestFarmerPaths = {
    AppRoutes.farmerDashboard,
    AppRoutes.harvestHub,
    AppRoutes.myListings,
    AppRoutes.farmerAnalytics,
    AppRoutes.farmerProfile,
    AppRoutes.farmerMarketplaceListingDetail,
  };

  /// Screens only the Manager opens, whatever permissions an Officer holds:
  /// the staff accountability history and the
  /// creation of Officer accounts (an Officer can create Farmer accounts only).
  static const _managerOnlyPaths = <String>{
    AppRoutes.staffAccountability,
    AppRoutes.createOfficerAccount,
  };

  @visibleForTesting
  static Set<String> get managerOnlyPaths => _managerOnlyPaths;

  /// Screens that only exist to make a change, and the module whose Manage
  /// access they need.
  static const _manageOnlyPaths = <String, StaffModule>{
    AppRoutes.addNewMember: StaffModule.members,
    AppRoutes.issueNewLoan: StaffModule.loans,
    AppRoutes.recordPayment: StaffModule.loans,
  };

  @visibleForTesting
  static Map<String, StaffModule> get manageOnlyPaths => _manageOnlyPaths;

  @visibleForTesting
  static bool isGuestAllowed(String path) {
    if (_publicPaths.contains(path)) return true;
    switch (GuestModeService.instance.role) {
      case GuestRole.buyer:
        return _guestBuyerPaths.contains(path);
      case GuestRole.farmer:
        return _guestFarmerPaths.contains(path);
      case null:
        return false;
    }
  }

  static GoRouter create({List<NavigatorObserver> observers = const []}) {
    return GoRouter(
      navigatorKey: rootNavigatorKey,
      observers: observers,
      initialLocation: AppRoutes.splash,
      redirect: (context, state) {
        final path = state.matchedLocation;

        // Force the first navigation check of every fresh app boot (cold
        // load AND browser refresh) through splash first, regardless of
        // whatever URL is currently in the address bar. `initialLocation`
        // alone doesn't cover this on web — a refresh already has a URL
        // in the address bar, so GoRouter parses that directly and skips
        // `initialLocation` entirely. Splash's own `_navigate()` then
        // decides the real destination exactly as it already does.
        // `_hasBootstrapped` resets naturally on every hard reload (the
        // whole Dart app reboots), but stays true for the rest of the
        // session so in-app navigation isn't repeatedly bounced back.
        if (!_hasBootstrapped) {
          _hasBootstrapped = true;
          // reset-password is exempted: it's always hit as a cold boot
          // (a fresh tab opened from the email link), so without this
          // exemption every password-reset click would get bounced to
          // splash before the app ever saw Supabase's code/error query
          // params — silently breaking the whole flow.
          if (path != AppRoutes.splash &&
              path != AppRoutes.resetPasswordCallback) {
            return AppRoutes.splash;
          }
        }

        // No signed-in session: only the public screens and, while exploring as
        // a guest, that mode's own read-only screens are reachable. Staff
        // (Manager/Officer) screens and every other private screen go to Welcome.
        // A signed-in user never sees Welcome; Splash sends them to their role.
        final signedIn = AuthService.isLoggedIn || HiveService.isLoggedIn();
        if (!signedIn) {
          return isGuestAllowed(path)
              ? null
              : (HiveService.getRememberMe()
                    ? AppRoutes.login
                    : AppRoutes.welcome);
        }
        if (path == AppRoutes.welcome) return AppRoutes.splash;

        // Forced password change after an admin-issued temporary password
        // (see AccountManagementRepository.resetUserPassword). Applies to
        // every role, unlike the farmer-pending check below, so it's
        // checked first rather than nested inside that role-scoped gate.
        final isAuthPath =
            path == AppRoutes.login ||
            path == AppRoutes.register ||
            path == AppRoutes.registerFarmer ||
            path == AppRoutes.registerBuyer ||
            path == AppRoutes.resetPasswordCallback ||
            path == AppRoutes.forcePasswordChange;
        if (!isAuthPath && HiveService.getMustChangePassword()) {
          return AppRoutes.forcePasswordChange;
        }

        // An Officer opens every Manager screen, Members included: what an
        // Officer may DO in each module is set per module (View Only or
        // Manage, see StaffPermissions) and enforced by the database, so the
        // router does not wall off screens. The exceptions are the Manager-only
        // screens listed above. Redirects to the
        // dashboard rather than splash — the person is legitimately logged in,
        // just hit a wall on one screen.
        final cachedRole = HiveService.getUserRole();
        // Cross-role isolation: prevent signed-in accounts from opening another
        // role's route prefix directly.
        if (cachedRole == AppConstants.roleBuyer) {
          if (path.startsWith('/admin/') || path.startsWith('/farmer/')) {
            return AppRoutes.marketplaceBrowse;
          }
        } else if (cachedRole == AppConstants.roleFarmer) {
          if (path.startsWith('/admin/') || path.startsWith('/buyer/')) {
            return AppRoutes.farmerDashboard;
          }
        } else if (cachedRole == AppConstants.roleAdmin ||
            cachedRole == 'officer') {
          if (path.startsWith('/farmer/') || path.startsWith('/buyer/')) {
            return AppRoutes.adminDashboard;
          }
        }

        if (cachedRole == 'officer') {
          if (_managerOnlyPaths.contains(path)) {
            return AppRoutes.adminDashboard;
          }
          // Screens that exist only to make a change are closed to an Officer
          // who has View Only in that module (the screens that mix viewing and
          // acting disable their own buttons instead).
          final needed = _manageOnlyPaths[path];
          if (needed != null && !StaffPermissions.instance.canManage(needed)) {
            return AppRoutes.adminDashboard;
          }
        }

        // Only enforce for farmer paths (not auth, admin, buyer, or pending paths)
        final isFarmerPath =
            path.startsWith('/farmer/') && !path.startsWith('/farmer/pending');
        if (!isFarmerPath) return null;

        // Check cached membership status — synchronous, works offline.
        // The Pending Applicant screen holds every pre-active farmer state
        // (Issue 5): draft (not yet submitted), pending (under review),
        // rejected (can resubmit), and approved-but-not-yet-acknowledged
        // (Decision D7). Inactive is derived and never gates.
        final cachedStatus = HiveService.getMemberStatus();

        if (cachedRole == AppConstants.roleFarmer) {
          const held = {'draft', 'pending', 'rejected'};
          if (held.contains(cachedStatus) ||
              (cachedStatus == 'active' &&
                  HiveService.getPendingAcknowledgement())) {
            return AppRoutes.pendingHome;
          }
        }
        return null;
      },
      routes: [
        GoRoute(
          path: AppRoutes.splash,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: const SplashScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.welcome,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: const WelcomeScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.login,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: const LoginScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.register,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AccountSelectionScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.registerFarmer,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const RegisterScreen(role: AppConstants.roleFarmer),
          ),
        ),
        GoRoute(
          path: AppRoutes.registerBuyer,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const RegisterScreen(role: AppConstants.roleBuyer),
          ),
        ),
        GoRoute(
          path: AppRoutes.resetPasswordCallback,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: ResetPasswordScreen(
              email: s.uri.queryParameters['email'] ?? '',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.forcePasswordChange,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: const ForcePasswordChangeScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerHarvestHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: AdminFarmerHarvestHistoryScreen(
              farmerId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerLoanHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: MyLoanHistoryScreen(
              farmerId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerPaymentHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: MyPaymentHistoryScreen(
              farmerId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerSettings,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerSettingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerEditProfile,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerEditProfileScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.editFarmDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const EditFarmDetailsScreen(),
          ),
        ),
        // ─── Profile secondary screens — pushed above the shell (Phase 1.1) ──
        // Previously nested under the farmerProfile branch, which kept the
        // bottom nav visible. Moved to rootNavigatorKey to match the pattern
        // already used above for Settings/Edit Profile/Edit Farm Details.
        GoRoute(
          path: AppRoutes.myLoans,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyLoansScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myLoanHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyLoanHistoryScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myRestrictions,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyRestrictionsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myPaymentHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyPaymentHistoryScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myLoanRequests,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyLoanRequestsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.requestLoan,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const RequestLoanScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myExpenses,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyExpensesScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.benefitsTracking,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BenefitsTrackingScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myPrograms,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BrowseProgramsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.receivedItems,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ReceivedItemsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myProgramsEnrolled,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyProgramsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.programDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: ProgramDetailsScreen(
                entry: extra?['entry'] as MyProgramEntry?,
                program: extra?['program'] as CooperativeProgram?,
                existingRequest:
                    extra?['existingRequest'] as ProgramEnrollmentRequest?,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.myMarketLinking,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyMarketLinkingScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myTransactionHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerTransactionHistoryScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerMyOrders,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerOrdersScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerOrderDetail,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.farmerMyOrders,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: OrderDetailScreen(
              orderId: s.extra as String,
              isFarmerContext: true,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.harvestEntryForm,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: HarvestEntryFormScreen(
              // prefer GoRouter extra when available; may be null
              crop: s.extra as FarmerCropModel?,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.selectCropForHarvest,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const SelectCropScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.cropDetails,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is FarmerCropModel ? null : AppRoutes.cropListing,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: CropDetailsScreen(crop: s.extra as FarmerCropModel),
          ),
        ),
        GoRoute(
          path: AppRoutes.cropListing,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CropListingScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.harvestHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: HarvestHistoryScreen(initialCropFilter: s.extra as String?),
          ),
        ),
        GoRoute(
          path: AppRoutes.manageInventory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            // A shelf-life notification passes the batch to check.
            child: ManageInventoryScreen(
              checkBatchId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.createListing,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: CreateListingScreen(initialArg: s.extra),
          ),
        ),
        GoRoute(
          path: AppRoutes.listingSuccess,
          parentNavigatorKey: rootNavigatorKey,
          // The success screen shows the listing it was handed; without it
          // there is nothing to show, so send the user to their listings.
          redirect: (context, state) {
            final extra = state.extra;
            if (extra is ListingSuccessArgs ||
                extra is MarketplaceListingModel) {
              return null;
            }
            return AppRoutes.myListings;
          },
          pageBuilder: (c, s) => AppPageTransitions.scaleIn(
            key: s.pageKey,
            child: ListingSuccessScreen(initialArg: s.extra),
          ),
        ),
        GoRoute(
          path: AppRoutes.myListingDetail,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is MarketplaceListingModel
                  ? null
                  : AppRoutes.myListings,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: FarmerListingDetailScreen(
              listing: s.extra as MarketplaceListingModel,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerListingHistory,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is Map && (state.extra as Map)['listingId'] is String
                  ? null
                  : AppRoutes.myListings,
          pageBuilder: (c, s) {
            final extra = s.extra as Map;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: ListingHistoryScreen(
                listingId: extra['listingId'] as String,
                title: extra['title'] as String?,
                staffView: false,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.editListing,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is MarketplaceListingModel
                  ? null
                  : AppRoutes.myListings,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: EditListingScreen(
              listing: s.extra as MarketplaceListingModel,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerNotifications,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerNotificationsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.viewMarket,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ViewMarketScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.marketRateDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: MarketRateDetailsScreen(
              rate: s.extra as FarmerMarketRateModel?,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminNotifications,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminNotificationsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.broadcastHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BroadcastHistoryScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminCalendar,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminCalendarScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminActivityLog,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminActivityScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminInventory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: AdminInventoryScreen(
              initialCategoryFilter: s.extra as String?,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.cropManagement,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CropManagementScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.cropRequestApproval,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CropRequestApprovalScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.programMembers,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            final program = extra?['program'] as CooperativeProgram?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: program == null
                  ? const ProgramManagementScreen()
                  : ProgramMembersScreen(program: program),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.programProducts,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: ProgramProductsScreen(
                programId: extra?['programId'] as String? ?? '',
                programName: extra?['programName'] as String? ?? 'Program',
                memberDiscountPercent:
                    (extra?['discount'] as num?)?.toDouble() ?? 0,
                justCreated: extra?['justCreated'] as bool? ?? false,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.programEnrollmentRequests,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ProgramEnrollmentRequestsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.programManagement,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ProgramManagementScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.loanItemManagement,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const LoanItemManagementScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.priceManagement,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            // Crop Management's "Set Price" passes the crop to price.
            child: PriceManagementScreen(
              initialCropId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.supplyChain,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.fadeThrough(
            key: s.pageKey,
            child: const SupplyChainScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.announcementDashboard,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: NotificationBroadcastScreen(
                initialBuyerId: extra?['buyerId'] as String?,
                initialBuyerName: extra?['buyerName'] as String?,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.salesReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const SalesReportScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.coopStockReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CooperativeStockReportScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.memberContributionReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MemberContributionReportScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.exportCenter,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: ExportCenterScreen(args: s.extra as ExportCenterArgs?),
          ),
        ),
        GoRoute(
          path: AppRoutes.reportHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ReportHistoryScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.harvestReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: HarvestReportScreen(initialTabIndex: s.extra == 1 ? 1 : 0),
          ),
        ),
        GoRoute(
          path: AppRoutes.expenseReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ExpenseReportScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.loanReport,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const LoanReportScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminAnalytics,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AnalyticsDashboardScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            // The Farmer comes from the address (?id=…&tab=…), which
            // survives a browser reload; a plain id passed as "extra" is still
            // accepted.
            child: FarmerDetailsScreen(
              farmerId:
                  s.uri.queryParameters['id'] ??
                  (s.extra is String ? s.extra as String : ''),
              initialTab:
                  int.tryParse(s.uri.queryParameters['tab'] ?? '') ?? 0,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerDocuments,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: FarmerDocumentsScreen(
              farmerId:
                  s.uri.queryParameters['id'] ??
                  (s.extra is String ? s.extra as String : ''),
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.listingEditRequest,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.pendingApprovals,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: ListingEditRequestScreen(requestId: s.extra as String),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminListingHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: ListingHistoryScreen(
                listingId: extra['listingId'] as String,
                title: extra['title'] as String?,
                staffView: true,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.listingReview,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            // extra is either a raw listing-id String (every existing
            // caller — Pending Review, Dashboard shortcuts, Activity feed)
            // or a {'listingId', 'readOnly'} map (All Listings, which
            // must never show approve/reject/request-changes actions —
            // see M-marketplace-2).
            final extra = s.extra;
            String listingId = '';
            bool readOnly = false;
            if (extra is String) {
              listingId = extra;
            } else if (extra is Map) {
              listingId = extra['listingId'] as String? ?? '';
              readOnly = extra['readOnly'] as bool? ?? false;
            }
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: ListingReviewScreen(
                listingId: listingId,
                readOnly: readOnly,
              ),
            );
          },
        ),
        // Above-shell (parentNavigatorKey: rootNavigatorKey) — kept for
        // navigation from Dashboard's "pending listings" urgent action and
        // any existing deep links, now that these live nested under
        // adminMarketplace within the Listings shell branch.
        GoRoute(
          path: AppRoutes
              .pendingApprovals, // '/admin/listings/pending' — kept for backward compat
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const PendingApprovalsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.allListings, // '/admin/listings/all'
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AllListingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerManagement,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BuyerManagementScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: BuyerDetailsScreen(
              buyerId: s.extra is String ? s.extra as String : '',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminOrders,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: OrderManagementScreen(
                buyerId: extra?['buyerId'] as String?,
                buyerName: extra?['buyerName'] as String?,
                initialFilter: extra?['filter'] as String?,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.adminOrderDetail,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            // extra is either a raw order-id String (Order Management —
            // fully actionable) or a {'orderId', 'readOnly'} map (Buyer
            // Order History — never actionable, see M-marketplace-4).
            final extra = s.extra;
            String orderId = '';
            bool readOnly = false;
            if (extra is String) {
              orderId = extra;
            } else if (extra is Map) {
              orderId = extra['orderId'] as String? ?? '';
              readOnly = extra['readOnly'] as bool? ?? false;
            }
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: admin_order_detail.OrderDetailScreen(
                orderId: orderId,
                readOnly: readOnly,
              ),
            );
          },
        ),
        // Purchase Requests no longer exist: Cooperative orders are in Marketplace > Orders. An
        // old notification that still points here lands on that list.
        GoRoute(
          path: '/admin/programs/purchases',
          redirect: (context, state) => AppRoutes.adminOrders,
        ),
        GoRoute(
          path: AppRoutes.adminCooperativeDetails,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CooperativeDetailsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminDeliverySettings,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const DeliverySettingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminProgramOrderDetail,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: AdminProgramOrderDetailScreen(
              orderId: s.extra is String ? s.extra as String : '',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerOrderHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>?;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: BuyerOrderHistoryScreen(
                buyerId: extra?['buyerId'] as String? ?? '',
                buyerName: extra?['buyerName'] as String?,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.offerToCooperative,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const OfferToCooperativeScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.offerDetail,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: CoopOfferNegotiationScreen(
              offerId: s.extra as String? ?? '',
              isFarmer: false,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerCoopOffers,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerCoopOffersScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerCoopOfferDetail,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: CoopOfferNegotiationScreen(
              offerId: s.extra as String? ?? '',
              isFarmer: true,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.addNewMember,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AddNewMemberScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.marketLinking,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MarketLinkingScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.daAmadEnrollment,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const DaAmadEnrollmentScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.issueNewLoan,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: IssueNewLoanScreen(
              initialFarmerId: s.extra is String ? s.extra as String : null,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.recordPayment,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) {
            final extra = s.extra;
            final String? loanId = extra is String ? extra : null;
            final String? farmerId = extra is Map
                ? extra['farmerId'] as String?
                : null;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: RecordPaymentScreen(
                loanId: loanId,
                initialFarmerId: farmerId,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.loanDetails,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.loanDashboard,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: LoanDetailsScreen(loanId: s.extra as String),
          ),
        ),
        GoRoute(
          path: AppRoutes.loanRequests,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const LoanRequestsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.loanHistory,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: LoanHistoryScreen(initialStatusFilter: s.extra as String?),
          ),
        ),
        GoRoute(
          path: AppRoutes.capitalShareSettings,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CapitalShareSettingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerRecentActivity,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const FarmerRecentActivityScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.createOfficerAccount,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CreateOfficerAccountScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.staffAccountability,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const StaffAccountabilityScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.manageFarmerAccounts,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: ManageAccountsScreen(
              initialTab: s.uri.queryParameters['tab'] ?? 'farmer',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.manageOfficerAccounts,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ManageAccountsScreen(initialTab: 'officer'),
          ),
        ),
        GoRoute(
          path: AppRoutes.manageAdminAccounts,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const ManageAccountsScreen(initialTab: 'admin'),
          ),
        ),
        GoRoute(
          path: AppRoutes.memberPrograms,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: AdminRoutePlaceholderScreen(
              routeName: AppRoutes.memberPrograms,
              label: AppLocalizations.of(c).enhMemberPrograms,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminProfile,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminProfileScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminSettings,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminSettingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.adminEditProfile,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AdminEditProfileScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.pendingHome,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => NoTransitionPage(
            key: s.pageKey,
            child: const PendingApplicantScreen(initialTab: 0),
          ),
        ),
        GoRoute(
          path: AppRoutes.pendingNotifications,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => NoTransitionPage(
            key: s.pageKey,
            child: const PendingApplicantScreen(initialTab: 1),
          ),
        ),
        GoRoute(
          path: AppRoutes.pendingProfile,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => NoTransitionPage(
            key: s.pageKey,
            child: const PendingApplicantScreen(initialTab: 2),
          ),
        ),
        GoRoute(
          path: AppRoutes.pendingReview,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const PendingReviewDetailsScreen(),
          ),
        ),
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) =>
              FarmerShellScreen(navigationShell: navigationShell),
          branches: [
            StatefulShellBranch(
              navigatorKey: homeNavigatorKey,
              routes: [
                GoRoute(
                  path: AppRoutes.farmerDashboard,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const FarmerDashboardScreen(),
                    ),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: harvestNavigatorKey,
              routes: [
                GoRoute(
                  path: AppRoutes.harvestHub,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(signedIn: () => const HarvestHubScreen()),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: marketNavigatorKey,
              routes: [
                GoRoute(
                  path: AppRoutes.myListings,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(signedIn: () => const MyListingsScreen()),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: analyticsNavigatorKey,
              routes: [
                GoRoute(
                  path: AppRoutes.farmerAnalytics,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const FarmerAnalyticsScreen(),
                    ),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: profileNavigatorKey,
              routes: [
                GoRoute(
                  path: AppRoutes.farmerProfile,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const FarmerProfileScreen(),
                      guest: (role) => GuestProfileScreen(role: role),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        // ─── Buyer — pushed routes (above shell) ─────────────────────────────
        GoRoute(
          path: AppRoutes.listingDetails,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.marketplaceBrowse,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: ListingDetailsScreen(listingId: s.extra as String),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerCart,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CartScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.cartCheckoutResult,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) {
            // If the in-memory checkout result was lost (e.g. a web reload
            // or a deep link straight to this URL), there's nothing
            // meaningful to render — send the buyer to their orders list
            // instead of crashing on the unguarded extra cast.
            final extra = state.extra;
            if (extra is! Map<String, dynamic> ||
                extra['succeeded'] is! List<(CartItemModel, String)> ||
                extra['failed'] is! List<(CartItemModel, String)>) {
              return AppRoutes.myOrders;
            }
            return null;
          },
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: CartCheckoutResultScreen(
                succeeded: extra['succeeded'] as List<(CartItemModel, String)>,
                failed: extra['failed'] as List<(CartItemModel, String)>,
                fulfillmentMethod: extra['fulfillmentMethod'] as String?,
                deliveryAddress: extra['deliveryAddress'] as String?,
                deliveryContactNumber:
                    extra['deliveryContactNumber'] as String?,
                deliveryRecipientName:
                    extra['deliveryRecipientName'] as String?,
                deliveryLabel: extra['deliveryLabel'] as String?,
                deliveryNotes: extra['deliveryNotes'] as String?,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.orderSuccess,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is List<String> ? null : AppRoutes.myOrders,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: OrderSuccessScreen(orderIds: s.extra as List<String>),
          ),
        ),
        GoRoute(
          path: AppRoutes.checkout,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) {
            final extra = state.extra;
            if (extra is! Map<String, dynamic> ||
                extra['items'] is! List<CartItemModel> ||
                extra['isCartCheckout'] is! bool) {
              return AppRoutes.buyerCart;
            }
            return null;
          },
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: CheckoutScreen(
                items: extra['items'] as List<CartItemModel>,
                isCartCheckout: extra['isCartCheckout'] as bool,
              ),
            );
          },
        ),

        // ─── Farmer Marketplace tab (Phase 9) — farmer-as-buyer reuses the
        // exact Buyer screens above; only isFarmerContext differs, which
        // controls the self-purchase guard and each screen's "next step"
        // destinations. ──────────────────────────────────────────────────
        GoRoute(
          path: AppRoutes.farmerMarketplaceListingDetail,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.myListings,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: ListingDetailsScreen(
              listingId: s.extra as String,
              isFarmerContext: true,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerProgramOrderDetail,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: FarmerProgramOrderDetailScreen(
              orderId: s.extra is String ? s.extra as String : '',
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerCooperativeProduct,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: CooperativeProductDetailsScreen(
              product: s.extra as CooperativeProduct,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerMarketplaceCart,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const CartScreen(isFarmerContext: true),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerMarketplaceCartResult,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) {
            final extra = state.extra;
            if (extra is! Map<String, dynamic> ||
                extra['succeeded'] is! List<(CartItemModel, String)> ||
                extra['failed'] is! List<(CartItemModel, String)>) {
              return AppRoutes.myListings;
            }
            return null;
          },
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: CartCheckoutResultScreen(
                succeeded: extra['succeeded'] as List<(CartItemModel, String)>,
                failed: extra['failed'] as List<(CartItemModel, String)>,
                fulfillmentMethod: extra['fulfillmentMethod'] as String?,
                deliveryAddress: extra['deliveryAddress'] as String?,
                deliveryContactNumber:
                    extra['deliveryContactNumber'] as String?,
                deliveryRecipientName:
                    extra['deliveryRecipientName'] as String?,
                deliveryLabel: extra['deliveryLabel'] as String?,
                deliveryNotes: extra['deliveryNotes'] as String?,
                isFarmerContext: true,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.farmerMarketplaceOrderSuccess,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is List<String> ? null : AppRoutes.farmerMyOrders,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: OrderSuccessScreen(
              orderIds: s.extra as List<String>,
              isFarmerContext: true,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.farmerMarketplaceCheckout,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) {
            final extra = state.extra;
            if (extra is! Map<String, dynamic> ||
                extra['items'] is! List<CartItemModel> ||
                extra['isCartCheckout'] is! bool) {
              return AppRoutes.farmerMarketplaceCart;
            }
            return null;
          },
          pageBuilder: (c, s) {
            final extra = s.extra as Map<String, dynamic>;
            return AppPageTransitions.slideForward(
              key: s.pageKey,
              child: CheckoutScreen(
                items: extra['items'] as List<CartItemModel>,
                isCartCheckout: extra['isCartCheckout'] as bool,
                isFarmerContext: true,
              ),
            );
          },
        ),

        GoRoute(
          path: AppRoutes.orderDetail,
          parentNavigatorKey: rootNavigatorKey,
          redirect: (context, state) =>
              state.extra is String ? null : AppRoutes.myOrders,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: OrderDetailScreen(orderId: s.extra as String),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerEditProfile,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BuyerEditProfileScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.myAddresses,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const MyAddressesScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.addEditAddress,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: AddEditAddressScreen(
              existing: s.extra as BuyerAddressModel?,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerSettings,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BuyerSettingsScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerRecentActivity,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BuyerRecentActivityScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.buyerNotifications,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const BuyerNotificationsScreen(),
          ),
        ),
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) =>
              AdminShellScreen(navigationShell: navigationShell),
          branches: [
            StatefulShellBranch(
              navigatorKey: adminDashboardKey,
              routes: [
                GoRoute(
                  path: AppRoutes.adminDashboard,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: const AdminDashboardScreen(),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: adminFarmersKey,
              routes: [
                GoRoute(
                  path: AppRoutes.farmerManagement,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: const FarmerManagementScreen(),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: adminListingsKey,
              routes: [
                // New dashboard as shell root
                GoRoute(
                  path: AppRoutes.adminMarketplace,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: const MarketplaceDashboardScreen(),
                  ),
                  routes: [
                    // Nested so they stay within the Listings shell branch
                    GoRoute(
                      path: 'pending', // resolves to /admin/marketplace/pending
                      pageBuilder: (c, s) => AppPageTransitions.slideForward(
                        key: s.pageKey,
                        child: const PendingApprovalsScreen(),
                      ),
                    ),
                    GoRoute(
                      path: 'all', // resolves to /admin/marketplace/all
                      pageBuilder: (c, s) => AppPageTransitions.slideForward(
                        key: s.pageKey,
                        child: const AllListingsScreen(),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: adminLoansKey,
              routes: [
                GoRoute(
                  path: AppRoutes.loanDashboard,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: const LoanDashboardScreen(),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: adminReportsKey,
              routes: [
                GoRoute(
                  path: AppRoutes.operationalReports,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: const OperationalReportsScreen(),
                  ),
                ),
              ],
            ),
          ],
        ),
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) =>
              BuyerShellScreen(navigationShell: navigationShell),
          branches: [
            StatefulShellBranch(
              navigatorKey: buyerBrowseKey,
              routes: [
                GoRoute(
                  path: AppRoutes.marketplaceBrowse,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const MarketplaceBrowseScreen(),
                    ),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: buyerOrdersKey,
              routes: [
                GoRoute(
                  path: AppRoutes.myOrders,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => MyOrdersScreen(
                        initialTabIndex: s.extra is int ? s.extra as int : null,
                      ),
                      guest: (_) => const GuestOrdersScreen(),
                    ),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: buyerPricesKey,
              routes: [
                GoRoute(
                  path: AppRoutes.priceMonitoring,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const PriceMonitoringScreen(),
                    ),
                  ),
                ),
              ],
            ),
            StatefulShellBranch(
              navigatorKey: buyerAccountKey,
              routes: [
                GoRoute(
                  path: AppRoutes.buyerAccount,
                  pageBuilder: (c, s) => NoTransitionPage(
                    key: s.pageKey,
                    child: GuestAware(
                      signedIn: () => const BuyerAccountScreen(),
                      guest: (role) => GuestProfileScreen(role: role),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),

        // ─── Support & Info — shared across all roles (Admin Profile &
        // Settings Phase 7). Reachable from the Navigation Drawer on
        // every role's primary screens; top-level so they push above
        // whichever shell is currently active. ───────────────────────
        GoRoute(
          path: AppRoutes.aboutSagana,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AboutSaganaScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.aboutCooperative,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const AboutCooperativeScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.privacyPolicy,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const PrivacyPolicyScreen(),
          ),
        ),
        GoRoute(
          path: AppRoutes.termsOfUse,
          parentNavigatorKey: rootNavigatorKey,
          pageBuilder: (c, s) => AppPageTransitions.slideForward(
            key: s.pageKey,
            child: const TermsOfUseScreen(),
          ),
        ),
      ],
      errorBuilder: (context, state) =>
          _ComingSoonScreen(routeName: state.uri.path),
    );
  }
}

class _ComingSoonScreen extends StatelessWidget {
  final String routeName;
  const _ComingSoonScreen({required this.routeName});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.construction_rounded,
                size: 56,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                l10n.comingSoon,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.comingSoonMessage(routeName),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
