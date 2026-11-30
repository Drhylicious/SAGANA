import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/animations/staggered_entrance.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/l10n/system_notification_text.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/activity_navigation.dart';
import '../../../core/utils/notification_navigation.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/navigation_utils.dart';
import '../../../data/models/dashboard_summary_model.dart';
import '../../../data/models/farmer_market_rate_model.dart';
import '../../../data/models/loan_model.dart';
import '../../../data/models/marketplace_listing_model.dart';
import '../../../data/models/notification_model.dart';
import '../../../data/repositories/dashboard_repository.dart';
import '../../../data/repositories/farmer_market_rates_repository.dart';
import '../../../data/repositories/loan_repository.dart';
import '../../../data/repositories/listing_repository.dart';
import '../../../data/repositories/notification_repository.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/app_settings_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/profile_state_service.dart';
import '../../../data/services/sync_service.dart';
import '../../../data/guest/guest_farmer_sample_data.dart';
import '../../../data/services/guest_mode_service.dart';
import '../../widgets/top_bar_spacer.dart';
import '../../widgets/guest_prompt.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/sync_status_card.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/congratulations_approval_dialog.dart';

// Shared compact-number formatter — kg and currency figures on Home all
// use the same "1.2k" shorthand above 1000; kept as one definition rather
// than each card computing its own identical copy.
String _formatCompact(double v) {
  if (v >= 1000) {
    return '${(v / 1000).toStringAsFixed(1)}k';
  }
  return v.toStringAsFixed(0);
}

class FarmerDashboardScreen extends StatefulWidget {
  const FarmerDashboardScreen({super.key});

  @override
  State<FarmerDashboardScreen> createState() => _FarmerDashboardScreenState();
}

class _FarmerDashboardScreenState extends State<FarmerDashboardScreen> {
  final _dashRepo = DashboardRepository();
  final _loanRepo = LoanRepository();
  final _listingRepo = ListingRepository();
  final _notifRepo = NotificationRepository();
  final _marketRatesRepo = FarmerMarketRatesRepository();
  final _profileState = FarmerProfileStateService.instance;

  DashboardSummaryModel _summary = DashboardSummaryModel.empty;
  List<FarmerMarketRateModel> _marketRates = [];
  List<ActivityItem> _activity = [];
  List<PriorityItem> _priorityItems = [];
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _isOnline = true;
  String _loadedLocale = '';
  StreamSubscription<bool>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _loadedLocale = AppSettingsService.instance.locale.languageCode;
    AppSettingsService.instance.addListener(_onSettingsChanged);
    AppEventService.instance.addListener(_onHarvestRecorded);
    _profileState.addListener(_onProfileStateChanged);
    _loadData();
    _listenConnectivity();
    // One-time welcome for a newly onboarded Farmer; the database decides.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowWelcomeCongratulations(context, role: 'farmer');
    });
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    AppSettingsService.instance.removeListener(_onSettingsChanged);
    AppEventService.instance.removeListener(_onHarvestRecorded);
    _profileState.removeListener(_onProfileStateChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    final code = AppSettingsService.instance.locale.languageCode;
    if (code == _loadedLocale) return;
    _loadedLocale = code;
    if (mounted) _loadData();
  }

  void _onHarvestRecorded() {
    if (mounted) _loadData();
  }

  void _onProfileStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppTheme.applySystemOverlay(context);
  }

  void _listenConnectivity() {
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((online) {
          if (mounted) setState(() => _isOnline = online);
        });
    _isOnline = ConnectivityService.instance.isOnline;
  }

  /// Explore as Farmer: made-up figures, no repository or database call.
  Future<void> _loadGuestData() async {
    setState(() => _isLoading = true);
    // initState calls this before the first build; wait one frame so the
    // localization lookup below is allowed.
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _summary = GuestFarmerSampleData.summary;
      _marketRates = GuestFarmerSampleData.marketRates;
      _activity = GuestFarmerSampleData.activity(l10n);
      _priorityItems = [
        PriorityItem(
          title: l10n.farmerDashLoanDueInDaysTitleOther(3),
          subtitle: l10n.farmerDashLoanDueSoonSubtitle(
            'SAMPLE',
            '1500',
            DateFormat(
              'MMM d',
              l10n.localeName,
            ).format(DateTime.now().add(const Duration(days: 3))),
          ),
          icon: Icons.event_repeat_rounded,
          severity: PrioritySeverity.warning,
          onTap: () => context.promptFarmer(
            (l) => l.guestPriorityTitle,
            (l) => l.guestPriorityMessage,
            icon: Icons.flag_outlined,
          ),
        ),
      ];
      _isLoading = false;
    });
  }

  Future<void> _loadData() async {
    if (GuestModeService.active) return _loadGuestData();
    setState(() {
      _isLoading = true;
      _loadFailed = false;
    });
    try {
      final results = await Future.wait([
        _dashRepo.fetchSummary(),
        _marketRatesRepo.fetchMarketRates(limit: 10),
        _dashRepo.fetchActivity(limit: 5),
        _loanRepo.fetchLoans(),
        _listingRepo.fetchListings(),
        _notifRepo.fetchNotifications(),
      ]);
      await _profileState.refresh();
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);

      final summary = results[0] as DashboardSummaryModel;
      final activity = results[2] as List<ActivityItem>;
      final loans = results[3] as List<LoanModel>;
      final listings = results[4] as List<MarketplaceListingModel>;
      final notifications = results[5] as List<NotificationModel>;

      setState(() {
        _summary = summary;
        _marketRates = results[1] as List<FarmerMarketRateModel>;
        _activity = activity;
        _priorityItems = _buildPriorityItems(
          l10n: l10n,
          loans: loans,
          listings: listings,
          unsyncedCount: summary.unsyncedCount,
          notifications: notifications,
        );
        _isLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadFailed = true;
          _isLoading = false;
        });
      }
    }
  }

  /// Calendar-day difference to [target], ignoring time-of-day on both
  /// sides — a plain `.difference(DateTime.now()).inDays` would truncate
  /// toward zero and under-count by one whenever "now" has already moved
  /// past midnight (e.g. a payment 5 calendar-days away, checked at 3pm,
  /// is really 4.x Duration-days away and would misreport as "in 4 days").
  int _daysUntil(DateTime target) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final targetDay = DateTime(target.year, target.month, target.day);
    return targetDay.difference(today).inDays;
  }

  /// Ranked by urgency: overdue loan → listing needs changes →
  /// loan due soon → unsynced records → recent cooperative announcement.
  List<PriorityItem> _buildPriorityItems({
    required AppLocalizations l10n,
    required List<LoanModel> loans,
    required List<MarketplaceListingModel> listings,
    required int unsyncedCount,
    required List<NotificationModel> notifications,
  }) {
    final items = <PriorityItem>[];
    final now = DateTime.now();
    final dueSoonCutoff = now.add(const Duration(days: 7));

    for (final loan in loans.where((l) => l.isOverdue)) {
      items.add(
        PriorityItem(
          title: l10n.farmerDashLoanOverdueTitle,
          subtitle: l10n.farmerDashLoanOverdueSubtitle(
            loan.referenceNo,
            loan.monthlyPayment.toStringAsFixed(0),
          ),
          icon: Icons.warning_amber_rounded,
          severity: PrioritySeverity.critical,
          onTap: () => context.pushRoute(AppRoutes.myLoans),
        ),
      );
    }

    for (final listing in listings.where(
      (l) => l.status == 'changes_required' || l.priceUpdateRequired,
    )) {
      items.add(
        PriorityItem(
          title: listing.priceUpdateRequired
              ? l10n.farmerDashListingPriceUpdateTitle
              : l10n.farmerDashListingChangesTitle,
          subtitle: l10n.farmerDashListingChangesSubtitle(listing.cropName),
          icon: Icons.edit_note_rounded,
          severity: PrioritySeverity.warning,
          onTap: () => context.pushRoute(
            AppRoutes.myListingDetail,
            extra: listing,
          ),
        ),
      );
    }

    for (final loan in loans.where(
      (l) => l.isActive && !l.isOverdue && l.nextPaymentDate != null,
    )) {
      if (loan.nextPaymentDate!.isBefore(dueSoonCutoff)) {
        final daysUntil = _daysUntil(loan.nextPaymentDate!);
        final title = daysUntil <= 0
            ? l10n.farmerDashLoanDueTodayTitle
            : daysUntil == 1
            ? l10n.farmerDashLoanDueInDaysTitleOne(daysUntil)
            : l10n.farmerDashLoanDueInDaysTitleOther(daysUntil);
        items.add(
          PriorityItem(
            title: title,
            subtitle: l10n.farmerDashLoanDueSoonSubtitle(
              loan.referenceNo,
              loan.monthlyPayment.toStringAsFixed(0),
              DateFormat(
                'MMM d',
                l10n.localeName,
              ).format(loan.nextPaymentDate!),
            ),
            icon: Icons.event_repeat_rounded,
            severity: PrioritySeverity.warning,
            onTap: () => context.pushRoute(AppRoutes.myLoans),
          ),
        );
      }
    }

    if (unsyncedCount > 0) {
      items.add(
        PriorityItem(
          title: unsyncedCount == 1
              ? l10n.farmerDashUnsyncedCountOne(unsyncedCount)
              : l10n.farmerDashUnsyncedCountOther(unsyncedCount),
          subtitle: l10n.farmerDashTapToSync,
          icon: Icons.sync_rounded,
          severity: PrioritySeverity.warning,
          onTap: _handleSync,
        ),
      );
    }

    final recentBroadcast = notifications
        .where(
          (n) =>
              n.type == NotificationType.system &&
              n.isUnread &&
              now.difference(n.createdAt).inDays <= 5,
        )
        .firstOrNull;
    if (recentBroadcast != null) {
      items.add(
        PriorityItem(
          title: localizedNotificationTitle(l10n, recentBroadcast.title),
          subtitle: localizedNotificationBody(
            l10n,
            recentBroadcast.title,
            recentBroadcast.body,
          ),
          icon: Icons.campaign_outlined,
          severity: PrioritySeverity.info,
          onTap: () async {
            final target = resolveNotificationTarget(
              recentBroadcast,
              role: 'farmer',
            );
            await _notifRepo.markAsRead(recentBroadcast.id);
            AppEventService.instance.notify();
            if (!mounted) return;
            if (target.route == AppRoutes.farmerDashboard) {
              await context.pushRoute(AppRoutes.farmerNotifications);
            } else {
              openNotification(context, recentBroadcast, role: 'farmer');
            }
          },
        ),
      );
    }

    return items;
  }

  bool _isSyncingManual = false;

  /// Runs after a manual Sync. Only log to Recent Activity when at least one
  /// queued record actually synced to the server.
  Future<void> _handleSyncCompleted(int queuedBefore) async {
    final syncedCount = queuedBefore - SyncService.queuedCount;
    if (queuedBefore > 0 && syncedCount > 0) {
      await _dashRepo.logSyncCompleted();
    }
    await _loadData();
  }

  /// Priority-banner entry point. The Sync card runs its own sync and reports
  /// back through _handleSyncCompleted.
  Future<void> _handleSync() async {
    if (_isSyncingManual) return;
    final online = await ConnectivityService.instance.checkConnectivity();
    if (!online) {
      if (mounted) {
        PostActionFeedback.error(
          context,
          AppLocalizations.of(context).errOffline,
        );
      }
      return;
    }
    _isSyncingManual = true;
    try {
      final queuedBefore = SyncService.queuedCount;
      await SyncService.syncPending();
      final failed = SyncService.failedRecordCount;
      if (mounted && failed > 0) {
        PostActionFeedback.error(
          context,
          AppLocalizations.of(context).syncRecordsFailed(failed),
        );
      }
      await _handleSyncCompleted(queuedBefore);
    } finally {
      _isSyncingManual = false;
    }
  }

  String _greeting(AppLocalizations l10n) {
    final hour = DateTime.now().hour;
    if (hour < 12) return l10n.greetingMorning;
    if (hour < 18) return l10n.greetingAfternoon;
    return l10n.greetingEvening;
  }

  String _firstName(AppLocalizations l10n) {
    if (GuestModeService.active) return l10n.guestName;
    final name = _profileState.fullName ?? l10n.defaultFarmerName;
    return name.split(' ').first;
  }

  String get _formattedDate {
    return DateFormat(
      'EEEE, MMMM d, yyyy',
      AppLocalizations.of(context).localeName,
    ).format(DateTime.now());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Column(
                  children: [
                    Expanded(
                      child: RefreshIndicator(
                        color: Theme.of(context).colorScheme.primary,
                        onRefresh: _loadData,
                        child: CustomScrollView(
                          slivers: [
                            const SliverToBoxAdapter(
                              child: TopBarSpacer(height: 72),
                            ),
                            SliverToBoxAdapter(
                              child: CachedDataNotice(
                                screen: DashboardRepository.activityCacheScreen(
                                  limit: 5,
                                ),
                                otherScreens:
                                    DashboardRepository.summaryCacheScreens(),
                                isOnline: _isOnline,
                                offlineMessage: l10n.farmerDashOfflineBanner,
                              ),
                            ),

                            if (GuestModeService.active)
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
                                  child: GuestSampleBanner(),
                                ),
                              ),

                            // Welcome
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  16,
                                  20,
                                  0,
                                ),
                                child: StaggeredEntrance(
                                  index: 0,
                                  child: _WelcomeSection(
                                    greeting: _greeting(l10n),
                                    firstName: _firstName(l10n),
                                    date: _formattedDate,
                                    isLoading: _isLoading,
                                  ),
                                ),
                              ),
                            ),

                            if (_loadFailed && !_isLoading)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    14,
                                    20,
                                    0,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    decoration: flatCardDecoration(
                                      context,
                                    ).copyWith(
                                      color: AppConstants.errorRed
                                          .withValues(alpha: 0.08),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.error_outline_rounded,
                                          color: AppConstants.errorRed,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            l10n.farmerDashLoadError,
                                            style: GoogleFonts.inter(
                                              fontSize: 12,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.onSurface,
                                            ),
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: _loadData,
                                          child: Text(l10n.retry),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                            // Priority section — "Today's Priorities" header +
                            // count badge shown only when there's something to
                            // act on, mirroring Admin Dashboard's Priorities card.
                            // The All Clear state keeps its own self-contained
                            // positive framing instead, with no header above it.
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  20,
                                  20,
                                  0,
                                ),
                                child: StaggeredEntrance(
                                  index: 1,
                                  child: _isLoading
                                      ? const SkeletonBlock(
                                          width: double.infinity,
                                          height: 72,
                                        )
                                      : Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            if (_priorityItems.isNotEmpty) ...[
                                              _PriorityHeader(
                                                count: _priorityItems.length,
                                                l10n: l10n,
                                              ),
                                              const SizedBox(height: 10),
                                            ],
                                            PriorityCard(
                                              items: _priorityItems,
                                              allClearTitle:
                                                  l10n.dashboardAllClearTitle,
                                              allClearMessage:
                                                  l10n.dashboardAllClearMessage,
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                            ),

                            // KPI cards. Monthly Earnings aggregates Marketplace
                            // (orders) + Offer to Cooperative
                            // (member_sales_transactions) + Informal Sales
                            // (informal_sales) + Market Linking
                            // (market_linking_programs, completed rounds) — see
                            // DashboardRepository.fetchSummary(). Earnings Goal is
                            // Admin-configurable (farmer_dashboard_settings),
                            // never hardcoded.
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  20,
                                  20,
                                  0,
                                ),
                                child: _KpiSection(
                                  summary: _summary,
                                  isLoading: _isLoading,
                                  onSyncCompleted: _handleSyncCompleted,
                                ),
                              ),
                            ),

                            // Annual Yield / Annual Earnings moved to the Farmer
                            // Profile tab (as a KPI row above Farm Records) — no
                            // longer shown here. Market Rates' own top padding
                            // (20, matching every other section gap on this
                            // screen) now provides the spacing directly below
                            // the Monthly KPI section, so removing this block
                            // doesn't leave an uneven gap.

                            // Market Rates carousel — replaces the ticker
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  20,
                                  20,
                                  0,
                                ),
                                child: _MarketRatesCarousel(
                                  rates: _marketRates,
                                  isLoading: _isLoading,
                                  onViewMarket: () => GuestModeService.active
                                      ? _promptMarketRates()
                                      : context.pushRoute(AppRoutes.viewMarket),
                                  onTapRate: (rate) => GuestModeService.active
                                      ? _promptMarketRates()
                                      : context.pushRoute(
                                          AppRoutes.marketRateDetails,
                                          extra: rate,
                                        ),
                                ),
                              ),
                            ),

                            // Recent activity — loan-due entries excluded (now in Priority)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  28,
                                  20,
                                  20,
                                ),
                                child: _RecentActivitySection(
                                  items: _activity,
                                  isLoading: _isLoading,
                                  onViewAll: () => GuestModeService.active
                                      ? context.promptFarmer(
                                          (l) => l.guestActivityTitle,
                                          (l) => l.guestActivityMessage,
                                          icon: Icons.history_rounded,
                                        )
                                      : context.pushRoute(
                                          AppRoutes.farmerRecentActivity,
                                        ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                // Top bar — now with unread badge
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FarmerTopBar(
                    title: l10n.navHome,
                    unreadCount: 0,
                    hideProfileAvatar: true,
                    onProfileTap: () => context.goTab(AppRoutes.farmerProfile),
                    onNotificationTap: () => GuestModeService.active
                        ? context.promptFarmer(
                            (l) => l.guestNotificationsTitle,
                            (l) => l.guestNotificationsMessage,
                            icon: Icons.notifications_none_rounded,
                          )
                        : context.pushRoute(AppRoutes.farmerNotifications),
                    enableMenu: true,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _promptMarketRates() => context.promptFarmer(
    (l) => l.guestMarketRatesTitle,
    (l) => l.guestMarketRatesMessage,
    icon: Icons.trending_up_rounded,
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Welcome Section
// ─────────────────────────────────────────────────────────────────────────────

class _WelcomeSection extends StatelessWidget {
  final String greeting;
  final String firstName;
  final String date;
  final bool isLoading;

  const _WelcomeSection({
    required this.greeting,
    required this.firstName,
    required this.date,
    required this.isLoading,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        isLoading
            ? const SkeletonBlock(width: 200, height: 28)
            : Text(
                '$greeting, $firstName!',
                style: GoogleFonts.poppins(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                  letterSpacing: -0.3,
                ),
              ),
        const SizedBox(height: 4),
        Row(
          children: [
            Icon(
              Icons.calendar_today_outlined,
              size: 14,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                date,
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Priority Header — "Today's Priorities" + count badge, mirroring Admin
// Dashboard's Priorities card header. Shown only when there's at least one
// item; the All Clear state has its own self-contained framing instead.
// ─────────────────────────────────────────────────────────────────────────────

class _PriorityHeader extends StatelessWidget {
  final int count;
  final AppLocalizations l10n;

  const _PriorityHeader({required this.count, required this.l10n});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: const BoxDecoration(
            color: AppConstants.warningAmber,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            l10n.farmerDashTodaysPriorities,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: AppConstants.warningAmber.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            count == 1
                ? l10n.farmerDashItemCountOne(count)
                : l10n.farmerDashItemCountOther(count),
            style: GoogleFonts.poppins(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: AppConstants.warningAmber,
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared section header — icon (optional) + label, matching Admin
// Dashboard's _SectionHeader treatment so Home's section titles read
// consistently with the rest of the app.
// ─────────────────────────────────────────────────────────────────────────────

class _FarmerSectionHeader extends StatelessWidget {
  final String label;
  final IconData? icon;

  const _FarmerSectionHeader({required this.label, this.icon});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// KPI Section
// ─────────────────────────────────────────────────────────────────────────────

class _KpiSection extends StatelessWidget {
  final DashboardSummaryModel summary;
  final bool isLoading;
  final void Function(int queuedBefore) onSyncCompleted;

  const _KpiSection({
    required this.summary,
    required this.isLoading,
    required this.onSyncCompleted,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _YieldCard(summary: summary, isLoading: isLoading),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _EarningsCard(summary: summary, isLoading: isLoading),
            ),
          ],
        ),
        // Syncing saved records needs an account; a guest has none to sync.
        if (!GuestModeService.active) ...[
          const SizedBox(height: 12),
          SyncStatusCard(onSyncCompleted: onSyncCompleted),
        ],
      ],
    );
  }
}

class _YieldCard extends StatelessWidget {
  final DashboardSummaryModel summary;
  final bool isLoading;

  const _YieldCard({required this.summary, required this.isLoading});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(AppConstants.spacingGutter),
      decoration: flatCardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.farmerDashMonthlyYield,
            style: GoogleFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          isLoading
              ? const SkeletonBlock(width: 80, height: 24)
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      _formatCompact(summary.monthlyYieldKg),
                      style: GoogleFonts.poppins(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Flexible(child: Text(
                      l10n.farmerDashKgUnit,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    )),
                  ],
                ),
          const SizedBox(height: 10),
          isLoading
              ? const SkeletonBlock(width: 90, height: 14)
              : Row(
                  children: [
                    Icon(
                      summary.yieldTrendUp
                          ? Icons.trending_up_rounded
                          : Icons.trending_down_rounded,
                      size: 16,
                      color: summary.yieldTrendUp
                          ? AppConstants.successGreen
                          : AppConstants.errorRed,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        l10n.farmerDashVsLastMonth(
                          summary.yieldChangePercent.abs().toStringAsFixed(0),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 10,
                          color: summary.yieldTrendUp
                              ? AppConstants.successGreen
                              : AppConstants.errorRed,
                        ),
                      ),
                    ),
                  ],
                ),
        ],
      ),
    );
  }
}

class _EarningsCard extends StatelessWidget {
  final DashboardSummaryModel summary;
  final bool isLoading;

  const _EarningsCard({required this.summary, required this.isLoading});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(AppConstants.spacingGutter),
      decoration: flatCardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Label gets the card's full width on its own line — previously
          // shared a row with the Goal badge, which forced it to truncate
          // to "Total Ear…" on narrower devices. The badge now pairs with
          // the amount below instead, where there's room for both.
          Text(
            l10n.farmerDashTotalEarnings,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Shrinks to fit beside the Goal badge instead of truncating to
              // "₱18..." on a narrow phone.
              Expanded(
                child: isLoading
                    ? const SkeletonBlock(width: 90, height: 24)
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '₱${_formatCompact(summary.monthlyEarnings)}',
                          maxLines: 1,
                          style: GoogleFonts.poppins(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.secondaryContainer,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 6),
              isLoading
                  ? const SkeletonBlock(width: 44, height: 16)
                  : Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppConstants.amber.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        l10n.farmerDashGoalPercent(
                          '${summary.earningsGoalPercent}',
                        ),
                        style: GoogleFonts.poppins(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.amber,
                        ),
                      ),
                    ),
            ],
          ),
          const SizedBox(height: 10),
          isLoading
              ? const SkeletonBlock(width: double.infinity, height: 6)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: summary.earningsProgressPercent,
                    minHeight: 6,
                    backgroundColor: AppConstants.amber.withValues(alpha: 0.15),
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppConstants.secondaryContainer,
                    ),
                  ),
                ),
          const SizedBox(height: 4),
          isLoading
              ? const SkeletonBlock(width: 72, height: 12)
              : Text(
                  '₱${_formatCompact(summary.monthlyEarnings)} / ₱${_formatCompact(summary.earningsGoal)}',
                  style: GoogleFonts.inter(
                    fontSize: 9,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.right,
                ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Market Rates Carousel
// ─────────────────────────────────────────────────────────────────────────────

class _MarketRatesCarousel extends StatelessWidget {
  final List<FarmerMarketRateModel> rates;
  final bool isLoading;
  final VoidCallback onViewMarket;
  final ValueChanged<FarmerMarketRateModel> onTapRate;

  const _MarketRatesCarousel({
    required this.rates,
    required this.isLoading,
    required this.onViewMarket,
    required this.onTapRate,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _FarmerSectionHeader(
                label: l10n.farmerDashMarketRates,
                icon: Icons.storefront_outlined,
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: onViewMarket,
              behavior: HitTestBehavior.opaque,
              // 48 px tap height (the Android guideline); the text looks the same.
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Center(
                  child: Text(
                    l10n.farmerDashViewMarket,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (isLoading)
          const SkeletonBlock(width: double.infinity, height: 188)
        else if (rates.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            decoration: flatCardDecoration(context),
            child: Row(
              children: [
                Icon(
                  Icons.storefront_outlined,
                  size: 16,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.farmerDashNoMarketPrices,
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          SizedBox(
            height: 200,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: rates.length,
              itemBuilder: (context, index) {
                // Deliberately sized so the next card visibly peeks at the
                // screen edge — the scrollability affordance the old ticker
                // never had.
                return Padding(
                  padding: EdgeInsets.only(
                    right: index == rates.length - 1 ? 0 : 10,
                  ),
                  child: _MarketRateCard(
                    rate: rates[index],
                    onTap: () => onTapRate(rates[index]),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _MarketRateCard extends StatelessWidget {
  final FarmerMarketRateModel rate;
  final VoidCallback onTap;

  const _MarketRateCard({required this.rate, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final color = MarketTypeDisplay.color(context, rate.priceType);
    final imageUrl = rate.cropImageUrl;
    final hasImage = imageUrl != null && imageUrl.isNotEmpty;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 168,
        decoration: BoxDecoration(
          color: context.saganaColors.cardBackground.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(AppConstants.radiusLg),
          border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF455A64).withValues(alpha: 0.05),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Image fills the card's upper portion — crop identity comes
            // first, price is read once you know what it is. Mirrors Admin
            // Price Management's _PriceCard treatment, adapted to this
            // carousel's fixed card width instead of a grid.
            SizedBox(
              height: 84,
              width: double.infinity,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  hasImage
                      ? Image.network(
                          imageUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: color.withValues(alpha: 0.12),
                            child: Icon(
                              Icons.eco_rounded,
                              size: 28,
                              color: color,
                            ),
                          ),
                        )
                      : Container(
                          color: color.withValues(alpha: 0.12),
                          child: Icon(
                            Icons.eco_rounded,
                            size: 28,
                            color: color,
                          ),
                        ),
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        MarketTypeDisplay.label(l10n, rate.priceType),
                        style: GoogleFonts.inter(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    rate.cropName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  // One line, always: a Reference Price Range
                  // ("₱50.00–₱80.00/kg") is longer than one price and used to
                  // wrap onto a second line, which overflowed this fixed-height
                  // card. It now shrinks to fit the card's width instead.
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      rate.formattedPrice,
                      maxLines: 1,
                      softWrap: false,
                      style: GoogleFonts.poppins(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.priceUpdatedPrefix(
                      AppUtils.formatRelativeTime(rate.recordedAt, l10n),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Recent Activity
// ─────────────────────────────────────────────────────────────────────────────

class _RecentActivitySection extends StatelessWidget {
  final List<ActivityItem> items;
  final bool isLoading;
  final VoidCallback onViewAll;

  const _RecentActivitySection({
    required this.items,
    required this.isLoading,
    required this.onViewAll,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _FarmerSectionHeader(label: l10n.recentActivity)),
            const SizedBox(width: 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onViewAll,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    l10n.farmerDashActivityViewAll,
                    style: GoogleFonts.poppins(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (isLoading)
          Container(
            padding: const EdgeInsets.all(AppConstants.spacingGutter),
            decoration: flatCardDecoration(context),
            child: Column(
              children: List.generate(
                3,
                (_) => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: SkeletonBlock(width: double.infinity, height: 48),
                ),
              ),
            ),
          )
        else if (items.isEmpty)
          Container(
            padding: const EdgeInsets.all(AppConstants.spacingGutter),
            decoration: flatCardDecoration(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: [
                  Icon(
                    Icons.inbox_outlined,
                    size: 40,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.farmerDashActivityEmpty,
                    style: GoogleFonts.inter(
                      fontSize: 14,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: flatCardDecoration(context),
            child: Column(
              children: items
                  .asMap()
                  .entries
                  .map(
                    (e) => Column(
                      children: [
                        _ActivityTile(item: e.value),
                        if (e.key < items.length - 1)
                          Divider(
                            height: 1,
                            color: Theme.of(
                              context,
                            ).colorScheme.outline.withValues(alpha: 0.08),
                          ),
                      ],
                    ),
                  )
                  .toList(),
            ),
          ),
      ],
    );
  }
}

class _ActivityTile extends StatelessWidget {
  final ActivityItem item;
  const _ActivityTile({required this.item});

  @override
  Widget build(BuildContext context) {
    // Tapping a record opens the screen that shows it.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => openFarmerActivity(context, item),
      child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          _ActivityIcon(type: item.type, isAlert: item.isAlert),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                Text(
                  item.subtitle,
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    color: item.isAlert
                        ? AppConstants.errorRed
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (item.valueLabel != null)
                Text(
                  item.valueLabel!,
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: item.isAlert
                        ? AppConstants.errorRed
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              if (item.statusLabel != null)
                Text(
                  item.statusLabel!,
                  style: GoogleFonts.inter(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: item.isAlert
                        ? AppConstants.errorRed.withValues(alpha: 0.70)
                        : AppConstants.successGreen,
                  ),
                ),
            ],
          ),
        ],
      ),
      ),
    );
  }
}

class _ActivityIcon extends StatelessWidget {
  final ActivityType type;
  final bool isAlert;

  const _ActivityIcon({required this.type, required this.isAlert});

  @override
  Widget build(BuildContext context) {
    IconData icon;
    Color bg;
    Color fg;

    switch (type) {
      case ActivityType.harvest:
        icon = Icons.eco_rounded;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.listing:
        icon = Icons.storefront_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.orderPlaced:
        icon = Icons.shopping_cart_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.cropRequest:
        icon = Icons.local_florist_outlined;
        bg = (isAlert ? AppConstants.errorRed : AppConstants.primaryGreen)
            .withValues(alpha: 0.10);
        fg = isAlert
            ? AppConstants.errorRed
            : Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.cropAdded:
        icon = Icons.grass_rounded;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.informalSale:
        icon = Icons.sell_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.cropPhotoUpdated:
        icon = Icons.photo_camera_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.cooperativeOffer:
        icon = Icons.groups_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.marketLinkingEnrollment:
        icon = Icons.handshake_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.gingerBatchSubmission:
        icon = Icons.outbox_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.profile:
        icon = Icons.person_outline_rounded;
        bg = Theme.of(context).colorScheme.outline.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.outline;
        break;
      case ActivityType.addressUpdated:
        icon = Icons.location_on_outlined;
        bg = Theme.of(context).colorScheme.outline.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.outline;
        break;
      case ActivityType.expenseAdded:
        icon = Icons.receipt_long_outlined;
        bg = Theme.of(context).colorScheme.outline.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.outline;
        break;
      case ActivityType.programEnrollment:
        icon = Icons.assignment_turned_in_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.programPurchase:
        icon = Icons.shopping_bag_outlined;
        bg = AppConstants.successGreen.withValues(alpha: 0.10);
        fg = AppConstants.successGreen;
        break;
      case ActivityType.capitalReinvestment:
        icon = Icons.savings_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.listingEditRequested:
        icon = Icons.edit_note_rounded;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.quantityAdjusted:
        icon = Icons.inventory_2_outlined;
        bg = AppConstants.amber.withValues(alpha: 0.10);
        fg = AppConstants.amber;
        break;
      case ActivityType.shelfLifeChecked:
        icon = Icons.fact_check_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.produceRotten:
        icon = Icons.delete_outline_rounded;
        bg = AppConstants.errorRed.withValues(alpha: 0.10);
        fg = AppConstants.errorRed;
        break;
      case ActivityType.loanRequested:
        icon = Icons.account_balance_wallet_outlined;
        bg = AppConstants.primaryGreen.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.primary;
        break;
      case ActivityType.assistanceRequested:
        icon = Icons.support_agent_outlined;
        bg = AppConstants.amber.withValues(alpha: 0.10);
        fg = AppConstants.amber;
        break;
      case ActivityType.syncCompleted:
        icon = Icons.sync_rounded;
        bg = Theme.of(context).colorScheme.outline.withValues(alpha: 0.10);
        fg = Theme.of(context).colorScheme.outline;
        break;
    }

    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, size: 22, color: fg),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared Helpers
// ─────────────────────────────────────────────────────────────────────────────
