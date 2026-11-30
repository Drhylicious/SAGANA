import 'dart:async';
import '../../../core/theme/sagana_colors.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import '../../../core/constants/app_constants.dart';
import '../../widgets/top_bar_spacer.dart';
import '../../widgets/map_attribution_links.dart';
import '../../../core/constants/osm_config.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/l10n/localized_labels.dart';
import '../../../data/models/farmer_profile_model.dart';
import '../../../data/models/dashboard_summary_model.dart';
import '../../../data/repositories/farmer_profile_repository.dart';
import '../../../data/models/loan_request_model.dart';
import '../../../data/repositories/dashboard_repository.dart';
import '../../../data/repositories/loan_repository.dart';
import '../../../data/repositories/market_linking_repository.dart';
import '../../../data/repositories/notification_repository.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/hive_service.dart';
import '../../../data/services/sync_service.dart';
import '../../widgets/app_toast.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../core/utils/navigation_utils.dart';
import '../../../routes/app_routes.dart';
import '../../../data/services/profile_state_service.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/skeleton.dart';
import '../../../data/services/feature_restriction_service.dart';

class FarmerProfileScreen extends StatefulWidget {
  const FarmerProfileScreen({super.key});

  @override
  State<FarmerProfileScreen> createState() => _FarmerProfileScreenState();
}

class _FarmerProfileScreenState extends State<FarmerProfileScreen> {
  final _repo = FarmerProfileRepository();
  final _notifRepo = NotificationRepository();
  final _marketLinkingRepo = MarketLinkingRepository();
  final _dashboardRepo = DashboardRepository();

  final _loanRepo = LoanRepository();

  FarmerProfileModel? _profile;
  double _outstandingLoans = 0;
  int _pendingLoanRequests = 0;
  double _monthExpenses = 0;
  // Annual Yield / Annual Earnings for [_selectedYear]. Each year is computed on
  // its own from the records dated in that year (DashboardRepository.
  // fetchAnnualSummary), so a new year starts at zero and earlier years stay
  // viewable with the arrows.
  late int _selectedYear = DateTime.now().year;
  AnnualFarmSummary? _annual;
  bool _annualLoading = false;
  int _unsyncedCount = 0;
  int _unreadCount = 0;
  int _programCount = 0;
  // Non-crop items the cooperative gave this Farmer (tools, livestock, supplies).
  int _receivedItemCount = 0;
  int _marketLinkingCount = 0;
  // DA-AMAD Market Linking row: where this farmer stands, for its subtitle.
  DaAmadEnrollmentStatus? _enrollmentStatus;
  bool _enrollmentAcknowledged = true;
  int _activeMarketLinkingRequests = 0;
  bool _hasGinger = false;
  bool _isLoading = true;
  bool _farmDetailsExpanded = true;
  bool _isOnline = true;
  StreamSubscription<bool>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    AppEventService.instance.addListener(_onDataChanged);
    FarmerProfileStateService.instance.addListener(_onProfileStateChanged);
    AppTheme.applySystemOverlay(context);
    _isOnline = ConnectivityService.instance.isOnline;
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((online) {
          if (mounted) setState(() => _isOnline = online);
        });
    _loadData();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    AppEventService.instance.removeListener(_onDataChanged);
    FarmerProfileStateService.instance.removeListener(_onProfileStateChanged);
    super.dispose();
  }

  void _onProfileStateChanged() {
    final latest = FarmerProfileStateService.instance.profile;
    if (latest != null && mounted) {
      setState(() => _profile = latest);
    }
  }

  void _onDataChanged() {
    if (mounted) _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    // What the Farmer is restricted from, for the My Restrictions row below.
    unawaited(FeatureRestrictionService.instance.refresh());
    final results = await Future.wait([
      _repo.fetchProfile(),
      _repo.fetchOutstandingLoans(),
      _repo.fetchThisMonthExpenses(),
      _notifRepo.fetchUnreadCount(),
      _repo.fetchMyProgramCount(),
      _marketLinkingRepo.fetchMySubmissionCount(),
      _marketLinkingRepo.fetchHasGingerCrop(),
      _dashboardRepo.fetchAnnualSummary(_selectedYear),
      _loanRepo.fetchMyLoanRequests(),
      _marketLinkingRepo.fetchMyEnrollment(),
      _marketLinkingRepo.fetchMyActiveRequestCount(),
      _repo.fetchMyReceivedItems(),
    ]);
    if (!mounted) return;
    setState(() {
      _receivedItemCount = (results[11] as List).length;
      _profile = results[0] as FarmerProfileModel?;
      _outstandingLoans = results[1] as double;
      _monthExpenses = results[2] as double;
      _unreadCount = results[3] as int;
      _programCount = results[4] as int;
      // "DA-AMAD Market Linking" shows for anyone who's ever submitted a
      // Ginger sale OR currently grows Ginger — the latter so a farmer who
      // hasn't touched Market Linking yet can still discover the
      // enrollment flow, not just farmers with existing submission history.
      _marketLinkingCount = (results[5] as int) > 0 || (results[6] as bool)
          ? 1
          : 0;
      _annual = results[7] as AnnualFarmSummary;
      _pendingLoanRequests = (results[8] as List<LoanRequestModel>)
          .where((r) => r.isPending)
          .length;
      final enrollment = results[9] as DaAmadEnrollmentModel?;
      _enrollmentStatus = enrollment?.status;
      _enrollmentAcknowledged = enrollment?.acknowledgedAt != null;
      _activeMarketLinkingRequests = results[10] as int;
      _hasGinger = results[6] as bool;
      _unsyncedCount = HiveService.getUnsyncedCount();
      _isLoading = false;
    });

    if (_profile != null) {
      FarmerProfileStateService.instance.updateProfile(_profile!);
    }
  }

  // The DA-AMAD row says where this farmer stands, instead of one generic line:
  // not enrolled yet (the opportunity), waiting for the review, turned down
  // (and may re-apply), or enrolled (with the requests in progress). The status
  // is the real enrollment status, never assumed.
  String _marketLinkingSubtitle(AppLocalizations l10n) {
    switch (_enrollmentStatus) {
      case null:
        // No application on record. A farmer who only has older requests (they
        // were in Market Linking before applications existed) just sees them.
        return _marketLinkingCount > 0 && !_hasGinger
            ? l10n.profileMlkSubtitleDefault
            : l10n.profileMlkSubtitleJoin;
      case DaAmadEnrollmentStatus.pending:
        return l10n.profileMlkSubtitlePending;
      case DaAmadEnrollmentStatus.rejected:
        return l10n.profileMlkSubtitleDeclined;
      case DaAmadEnrollmentStatus.approved:
        if (!_enrollmentAcknowledged) return l10n.profileMlkSubtitleApproved;
        return _activeMarketLinkingRequests > 0
            ? l10n.profileMlkSubtitleActive(_activeMarketLinkingRequests)
            : l10n.profileMlkSubtitleEnrolled;
    }
  }

  // Only the Annual Yield / Annual Earnings tiles change when another year is
  // chosen, so only they reload (the rest of the screen stays as it is).
  Future<void> _selectYear(int year) async {
    if (year == _selectedYear ||
        year > DateTime.now().year ||
        year < _kFirstYear) {
      return;
    }
    setState(() {
      _selectedYear = year;
      _annualLoading = true;
    });
    final annual = await _dashboardRepo.fetchAnnualSummary(year);
    if (!mounted || year != _selectedYear) return;
    setState(() {
      _annual = annual;
      _annualLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.saganaColors.scaffoldBackground,
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Column(
                  children: [
                    const TopBarSpacer(height: 64),
                    CachedDataNotice(
                      screen: 'profile_user_info',
                      otherScreens: const [
                        'profile_farmer',
                        'profile_crops',
                        'profile_capital_balance',
                        'profile_account_status',
                      ],
                      isOnline: _isOnline,
                      offlineMessage: AppLocalizations.of(
                        context,
                      ).offlineFarmerBody,
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        color: Theme.of(context).colorScheme.primary,
                        onRefresh: _loadData,
                        child: _isLoading
                            ? const Padding(
                                padding: EdgeInsets.all(16),
                                child: SkeletonList(),
                              )
                            : _profile == null
                            ? _ProfileLoadError(
                                onRetry: _loadData,
                                isOnline: _isOnline,
                              )
                            : ListView(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  16,
                                  20,
                                  5,
                                ),
                                children: [
                                  _ProfileHeaderCard(
                                    profile: _profile!,
                                    unsyncedCount: _unsyncedCount,
                                    onSyncTap: () async {
                                      final isOnline = await ConnectivityService
                                          .instance
                                          .checkConnectivity();
                                      if (!context.mounted) return;
                                      if (!isOnline) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              AppLocalizations.of(
                                                context,
                                              ).enhNoInternetConnectionRecordsWillSyncAutomaticallyOnce,
                                            ),
                                          ),
                                        );
                                        return;
                                      }
                                      ScaffoldMessenger.of(
                                        context,
                                      ).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            AppLocalizations.of(
                                              context,
                                            ).enhSyncingRecords,
                                          ),
                                        ),
                                      );
                                      // No explicit _loadData() call here anymore —
                                      // SyncService.syncPending() now broadcasts via
                                      // AppEventService.notify() on completion,
                                      // which this screen already listens for
                                      // (_onDataChanged). Calling both was a
                                      // redundant double-fetch (Final Verification,
                                      // item 2).
                                      await SyncService.syncPending();
                                      final failed =
                                          SyncService.failedRecordCount;
                                      if (context.mounted && failed > 0) {
                                        PostActionFeedback.error(
                                          context,
                                          AppLocalizations.of(
                                            context,
                                          ).syncRecordsFailed(failed),
                                        );
                                      }
                                    },
                                  ),
                                  const SizedBox(height: 14),
                                  _FarmDetailsSection(
                                    profile: _profile!,
                                    expanded: _farmDetailsExpanded,
                                    onToggle: () => setState(
                                      () => _farmDetailsExpanded =
                                          !_farmDetailsExpanded,
                                    ),
                                    onEdit: () => context.pushRoute(
                                      AppRoutes.editFarmDetails,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  _AnnualStatsRow(
                                    year: _selectedYear,
                                    summary: _annual,
                                    isLoading: _isLoading || _annualLoading,
                                    onYearChanged: _selectYear,
                                  ),
                                  const SizedBox(height: 20),
                                  // Only shown while at least one restriction is in force.
                                  AnimatedBuilder(
                                    animation: FeatureRestrictionService.instance,
                                    builder: (context, _) {
                                      final active = FeatureRestrictionService
                                          .instance
                                          .restrictions;
                                      if (active.isEmpty) {
                                        return const SizedBox.shrink();
                                      }
                                      final l10n = AppLocalizations.of(context);
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 20),
                                        child: _RecordRow(
                                          icon: Icons.lock_outline_rounded,
                                          title: l10n.myRestrictionsTitle,
                                          subtitle: active
                                              .map((r) => r.feature.label(l10n))
                                              .join(', '),
                                          onTap: () => context.pushRoute(
                                            AppRoutes.myRestrictions,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                  _FarmRecordsSection(
                                    outstandingLoans: _outstandingLoans,
                                    pendingLoanRequests: _pendingLoanRequests,
                                    monthExpenses: _monthExpenses,
                                    onLoansTap: () =>
                                        context.pushRoute(AppRoutes.myLoans),
                                    onExpensesTap: () =>
                                        context.pushRoute(AppRoutes.myExpenses),
                                    onTransactionHistoryTap: () =>
                                        context.pushRoute(
                                          AppRoutes.myTransactionHistory,
                                        ),
                                    onMyOrdersTap: () => context.pushRoute(
                                      AppRoutes.farmerMyOrders,
                                    ),
                                    onCoopOffersTap: () => context.pushRoute(
                                      AppRoutes.farmerCoopOffers,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  const _CooperativeBenefitsHeader(),
                                  _RecordRow(
                                    icon: Icons.volunteer_activism_rounded,
                                    title: AppLocalizations.of(
                                      context,
                                    ).farmerDetailsTabPrograms,
                                    subtitle: AppLocalizations.of(context)
                                        .enhActiveProgram(
                                          (_programCount).toString(),
                                          (_programCount == 1 ? '' : 's')
                                              .toString(),
                                        ),
                                    onTap: () =>
                                        context.pushRoute(AppRoutes.myPrograms),
                                  ),
                                  const SizedBox(height: 8),
                                  _RecordRow(
                                    icon: Icons.inventory_2_outlined,
                                    title: AppLocalizations.of(
                                      context,
                                    ).receivedItemsTitle,
                                    subtitle: AppLocalizations.of(context)
                                        .receivedItemsRowSubtitle(
                                          _receivedItemCount,
                                        ),
                                    onTap: () => context.pushRoute(
                                      AppRoutes.receivedItems,
                                    ),
                                  ),
                                  if (_marketLinkingCount > 0) ...[
                                    const SizedBox(height: 8),
                                    _RecordRow(
                                      icon: Icons.eco_rounded,
                                      title: AppLocalizations.of(
                                        context,
                                      ).sellingTypeDaAmadMarketLinking,
                                      subtitle: _marketLinkingSubtitle(
                                        AppLocalizations.of(context),
                                      ),
                                      onTap: () => context.pushRoute(
                                        AppRoutes.myMarketLinking,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  _RecordRow(
                                    icon: Icons.groups_outlined,
                                    title: AppLocalizations.of(
                                      context,
                                    ).benefitsTrackingTitle,
                                    subtitle: AppLocalizations.of(context)
                                        .enhCapitalShares(
                                          (_profile!.capitalShares
                                                  .toStringAsFixed(2))
                                              .toString(),
                                        ),
                                    onTap: () => context.pushRoute(
                                      AppRoutes.benefitsTracking,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FarmerTopBar(
                    title: AppLocalizations.of(context).navProfile,
                    profilePhotoUrl: _profile?.profilePhotoUrl,
                    unreadCount: _unreadCount,
                    hideProfileAvatar: true,
                    onProfileTap: () {},
                    onNotificationTap: () =>
                        context.pushRoute(AppRoutes.farmerNotifications),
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
}

// ─────────────────────────────────────────────────────────────────────────────
// Profile Header Card
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileHeaderCard extends StatelessWidget {
  final FarmerProfileModel profile;
  final int unsyncedCount;
  final VoidCallback onSyncTap;

  const _ProfileHeaderCard({
    required this.profile,
    required this.unsyncedCount,
    required this.onSyncTap,
  });

  @override
  Widget build(BuildContext context) {
    // Account standing is coordinated with the Admin Members module —
    // accountStatus is the raw user_roles.status value Admin's own
    // suspend/reactivate RPCs write, not a Farmer-side concept. 'inactive'
    // (a login-recency derivation) is deliberately never surfaced here,
    // per the existing rule that it's an Admin-facing indicator only —
    // anything other than a manual suspension displays as Active.
    final isSuspended = profile.accountStatus == 'suspended';
    // "Farmer Member" is a distinct concept from account standing —
    // farmer_profiles.is_verified, set once by Admin after SP3 membership
    // verification. Shown only for verified members, independent of
    // whether the account is currently active or suspended.
    final isApprovedMember = profile.isVerified;
    final cs = Theme.of(context).colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppConstants.radiusXl),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                cs.surface.withValues(alpha: 0.92),
                cs.primary.withValues(alpha: 0.08),
              ],
            ),
            borderRadius: BorderRadius.circular(AppConstants.radiusXl),
            border: Border.all(
              color: AppConstants.primaryGreen.withValues(alpha: 0.14),
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF455A64).withValues(alpha: 0.06),
                blurRadius: 16,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // A slim brand-accent bar along the top edge — enough to
              // read as "SAGANA" without turning the card into a banner.
              Container(
                height: 4,
                decoration: BoxDecoration(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppConstants.radiusXl),
                  ),
                  gradient: LinearGradient(
                    colors: [
                      AppConstants.primaryGreen,
                      AppConstants.primaryGreen.withValues(alpha: 0.35),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Status badge in its own full-width row, right-aligned
                    // — "upper-right of the header," not squeezed in beside
                    // the name (that approach forced long names into an
                    // ugly mid-word wrap/truncation, since the badge was
                    // eating into the name's available width). This way the
                    // avatar+name row below gets the entire card width to
                    // itself. Exactly one badge now — Active vs. Suspended
                    // is a single account-status fact, not two things to
                    // show at once.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _StatusBadge(
                          label: isSuspended
                              ? AppLocalizations.of(
                                  context,
                                ).buyerMgmtSuspendedBadge
                              : AppLocalizations.of(
                                  context,
                                ).farmerMgmtActiveBadge,
                          color: isSuspended
                              ? AppConstants.errorRed
                              : AppConstants.successGreen,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Not editable here — per design, the avatar can
                        // only be changed via Edit Profile, which has its
                        // own working photo picker. No onTap/badge means no
                        // affordance suggesting this is tappable.
                        ProfileAvatar(
                          photoUrl: profile.profilePhotoUrl,
                          displayName: profile.fullName,
                          radius: 40,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                profile.fullName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.poppins(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurface,
                                ),
                              ),
                              // Only shown for verified members — a
                              // distinct fact from account standing above,
                              // never implied by it.
                              if (isApprovedMember) ...[
                                const SizedBox(height: 2),
                                Text(
                                  AppLocalizations.of(context).enhFarmerMember,
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ],
                              // Contact info — email if set, else phone,
                              // both if both are set, nothing if neither
                              // is. contactEmail (the farmer's own entered
                              // address), never the synthetic
                              // username@sagana.local auth address.
                              if ((profile.contactEmail?.isNotEmpty ?? false) ||
                                  (profile.phoneNumber?.isNotEmpty ??
                                      false)) ...[
                                const SizedBox(height: 10),
                                if (profile.contactEmail?.isNotEmpty ?? false)
                                  _ContactLine(
                                    icon: Icons.email_outlined,
                                    text: profile.contactEmail!,
                                  ),
                                if (profile.phoneNumber?.isNotEmpty ??
                                    false) ...[
                                  const SizedBox(height: 3),
                                  _ContactLine(
                                    icon: Icons.phone_outlined,
                                    text: profile.phoneNumber!,
                                  ),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // Sync status
                    if (unsyncedCount > 0)
                      GestureDetector(
                        onTap: onSyncTap,
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppConstants.warningAmber.withValues(
                              alpha: 0.08,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusMd,
                            ),
                            border: Border.all(
                              color: AppConstants.warningAmber.withValues(
                                alpha: 0.25,
                              ),
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(child: Row(
                                children: [
                                  const Icon(
                                    Icons.sync_problem_rounded,
                                    size: 18,
                                    color: AppConstants.warningAmber,
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(child: Text(
                                    AppLocalizations.of(
                                      context,
                                    ).enhUnsyncedRecord(
                                      (unsyncedCount).toString(),
                                      (unsyncedCount == 1 ? '' : 's')
                                          .toString(),
                                    ),
                                    style: GoogleFonts.poppins(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: AppConstants.warningAmber,
                                    ),
                                  )),
                                ],
                              )),
                              Flexible(child: Text(
                                AppLocalizations.of(context).enhSYNCNOW,
                                style: GoogleFonts.inter(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: AppConstants.warningAmber,
                                ),
                              )),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// A "boxed" status indicator (small rounded-rect, not a full pill) —
// referencing the style Admin already uses for member status, per the
// requested redesign, without copying Admin's card layout itself.
class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  const _StatusBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          color: color,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _ContactLine extends StatelessWidget {
  final IconData icon;
  final String text;
  const _ContactLine({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          icon,
          size: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Farm Details Section
// ─────────────────────────────────────────────────────────────────────────────

class _FarmDetailsSection extends StatelessWidget {
  final FarmerProfileModel profile;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onEdit;

  const _FarmDetailsSection({
    required this.profile,
    required this.expanded,
    required this.onToggle,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: Colors.white.withValues(alpha: 0.50)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF455A64).withValues(alpha: 0.05),
            blurRadius: 10,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        child: Column(
          children: [
            InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.agriculture_rounded,
                          color: Theme.of(context).colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            AppLocalizations.of(context).editFarmDetails,
                            style: GoogleFonts.poppins(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        if (!profile.hasCoordinates) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppConstants.errorRed,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    ),
                    Icon(
                      expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _DetailField(
                            label: AppLocalizations.of(
                              context,
                            ).memberProfileFarmName,
                            value:
                                profile.farmName ??
                                AppLocalizations.of(context).pendingNotSet,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _DetailField(
                            label: AppLocalizations.of(context).enhLandArea,
                            value: profile.landAreaHectares != null
                                ? '${profile.landAreaHectares!.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')} ha'
                                : AppLocalizations.of(context).pendingNotSet,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: _DetailField(
                            label: AppLocalizations.of(context).enhYearsFarming,
                            value: profile.yearsFarming != null
                                ? '${profile.yearsFarming}'
                                : AppLocalizations.of(context).pendingNotSet,
                          ),
                        ),
                      ],
                    ),
                    if (profile.farmOwnershipType != null &&
                        profile.farmOwnershipType!.trim().isNotEmpty) ...[
                      const SizedBox(height: 14),
                      _DetailField(
                        label: AppLocalizations.of(
                          context,
                        ).memberProfileOwnership,
                        value: localizeBuiltinLabel(
                          AppLocalizations.of(context),
                          profile.farmOwnershipType!,
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    // farm_location (legacy duplicate of farm_address) has
                    // been dropped from the schema — farmAddress is now
                    // the sole source for this field (Phase 4 cleanup).
                    _DetailField(
                      label: AppLocalizations.of(
                        context,
                      ).farmLocationSectionTitle,
                      value: (profile.farmAddress?.isNotEmpty ?? false)
                          ? profile.farmAddress!
                          : AppLocalizations.of(context).pendingNotSet,
                      icon: Icons.pin_drop_outlined,
                    ),
                    if (profile.hasCoordinates) ...[
                      const SizedBox(height: 14),
                      Text(
                        AppLocalizations.of(context).enhLOCATIONPREVIEW,
                        style: GoogleFonts.inter(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.outline,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 170,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusMd,
                          ),
                          border: Border.all(
                            color: Theme.of(
                              context,
                            ).colorScheme.outline.withValues(alpha: 0.30),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: fm.FlutterMap(
                          options: fm.MapOptions(
                            initialCenter: LatLng(
                              profile.farmLatitude!,
                              profile.farmLongitude!,
                            ),
                            initialZoom: 15,
                            interactionOptions: const fm.InteractionOptions(
                              flags: fm.InteractiveFlag.none,
                            ),
                          ),
                          children: [
                            fm.TileLayer(
                              urlTemplate:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.sp3coop.sagana',
                              tileProvider: fm.NetworkTileProvider(
                                headers: {'User-Agent': kOsmTileUserAgent},
                              ),
                              // flutter_map cancels in-flight tile requests
                              // for tiles that go out of view (e.g. the
                              // screen is closed mid-fetch) — expected, not
                              // a real failure. Without this it surfaces as
                              // a noisy "EXCEPTION CAUGHT BY IMAGE RESOURCE
                              // SERVICE" log.
                              errorTileCallback: (tile, error, stackTrace) {},
                            ),
                            fm.MarkerLayer(
                              markers: [
                                fm.Marker(
                                  point: LatLng(
                                    profile.farmLatitude!,
                                    profile.farmLongitude!,
                                  ),
                                  width: 36,
                                  height: 36,
                                  alignment: Alignment.topCenter,
                                  child: Icon(
                                    Icons.location_on,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    size: 36,
                                  ),
                                ),
                              ],
                            ),
                            const OsmMapAttribution(),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      AppLocalizations.of(context).enhPRIMARYCROPS,
                      style: GoogleFonts.inter(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.outline,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    profile.primaryCrops.isEmpty
                        ? Text(
                            AppLocalizations.of(context).addMemberNoCropsYet,
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.outline,
                            ),
                          )
                        : Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: profile.primaryCrops
                                .map(
                                  (crop) => Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: context.adaptiveSurface(
                                        const Color(0xFFD5ECF8),
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        AppConstants.radiusMd,
                                      ),
                                    ),
                                    child: Text(
                                      crop,
                                      style: GoogleFonts.poppins(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.primary,
                                      ),
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                    const SizedBox(height: 14),
                    Align(
                      alignment: Alignment.centerRight,
                      child: GestureDetector(
                        onTap: onEdit,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: AppConstants.primaryGreen.withValues(
                                alpha: 0.40,
                              ),
                            ),
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusMd,
                            ),
                          ),
                          child: Text(
                            AppLocalizations.of(context).editFarmDetails,
                            style: GoogleFonts.poppins(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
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

class _DetailField extends StatelessWidget {
  final String label;
  final String value;
  final IconData? icon;

  const _DetailField({required this.label, required this.value, this.icon});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: GoogleFonts.inter(
            fontSize: 9,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.outline,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                value,
                style: GoogleFonts.inter(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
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
// Annual Stats Row — relocated from the Farmer Home tab (Final
// Verification round). Same DashboardRepository.fetchSummary() figures
// Home itself used, just displayed here now instead — not a second,
// independent computation of "this year's yield/earnings".
// ─────────────────────────────────────────────────────────────────────────────

/// The first year of the cooperative's records in SAGANA. The year shown is always the current one; the
/// arrows appear only once there is an earlier year to go back to (from 2027).
const int _kFirstYear = 2026;

class _AnnualStatsRow extends StatelessWidget {
  final int year;
  final AnnualFarmSummary? summary;
  final bool isLoading;
  final ValueChanged<int> onYearChanged;

  const _AnnualStatsRow({
    required this.year,
    required this.summary,
    required this.isLoading,
    required this.onYearChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final currentYear = DateTime.now().year;
    final s = summary;
    final ready = !isLoading && s != null && s.year == year;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Text(
                  l10n.profileAnnualSummary,
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
            _YearStepper(
              year: year,
              showArrows: currentYear > _kFirstYear,
              canGoBack: year > _kFirstYear,
              canGoForward: year < currentYear,
              onChanged: onYearChanged,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _AnnualStatTile(
                icon: Icons.eco_rounded,
                color: AppConstants.primaryGreen,
                label: l10n.farmerDashAnnualYield(year),
                value: ready ? s.yieldText : '—',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _AnnualStatTile(
                icon: Icons.payments_rounded,
                color: AppConstants.buyerBlue,
                label: l10n.farmerDashAnnualEarnings(year),
                value: ready
                    ? '₱${NumberFormat('#,##0.00').format(s.earnings)}'
                    : '—',
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            l10n.profileAnnualHint(year),
            style: GoogleFonts.inter(
              fontSize: 10.5,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// ‹ 2026 › — step through the years. The future is not selectable.
class _YearStepper extends StatelessWidget {
  final int year;
  // False while there is only one year (no arrows, no future or past years).
  final bool showArrows;
  final bool canGoBack;
  final bool canGoForward;
  final ValueChanged<int> onChanged;

  const _YearStepper({
    required this.year,
    required this.showArrows,
    required this.canGoBack,
    required this.canGoForward,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (!showArrows) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          '$year',
          style: GoogleFonts.poppins(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      );
    }
    Widget arrow(IconData icon, String tooltip, bool enabled, int target) =>
        IconButton(
          onPressed: enabled ? () => onChanged(target) : null,
          tooltip: tooltip,
          icon: Icon(icon, size: 20),
          visualDensity: VisualDensity.compact,
          color: Theme.of(context).colorScheme.primary,
          disabledColor: Theme.of(
            context,
          ).colorScheme.outline.withValues(alpha: 0.4),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        arrow(
          Icons.chevron_left_rounded,
          l10n.profileAnnualPrevYear,
          canGoBack,
          year - 1,
        ),
        Text(
          '$year',
          style: GoogleFonts.poppins(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        arrow(
          Icons.chevron_right_rounded,
          l10n.profileAnnualNextYear,
          canGoForward,
          year + 1,
        ),
      ],
    );
  }
}

class _AnnualStatTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;

  const _AnnualStatTile({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppConstants.radiusSm),
            ),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
              fontSize: 10,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Farm Records Section
// ─────────────────────────────────────────────────────────────────────────────

class _FarmRecordsSection extends StatelessWidget {
  final double outstandingLoans;
  final int pendingLoanRequests;
  final double monthExpenses;
  final VoidCallback onLoansTap;
  final VoidCallback onExpensesTap;
  final VoidCallback onTransactionHistoryTap;
  final VoidCallback onMyOrdersTap;
  final VoidCallback onCoopOffersTap;

  const _FarmRecordsSection({
    required this.outstandingLoans,
    required this.pendingLoanRequests,
    required this.monthExpenses,
    required this.onLoansTap,
    required this.onExpensesTap,
    required this.onTransactionHistoryTap,
    required this.onMyOrdersTap,
    required this.onCoopOffersTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final money = NumberFormat('#,##0.00');
    // Input Loans: what is owed, plus any request still waiting for a decision.
    final loanBase = outstandingLoans > 0
        ? l10n.profileLoansOutstanding(money.format(outstandingLoans))
        : l10n.profileLoansNone;
    final loanSubtitle = pendingLoanRequests > 0
        ? '$loanBase · ${l10n.profileLoansPending(pendingLoanRequests)}'
        : loanBase;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 10),
          child: Text(
            AppLocalizations.of(context).enhFarmRecords,
            style: GoogleFonts.poppins(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        _RecordRow(
          icon: Icons.eco_outlined,
          title: AppLocalizations.of(context).enhInputLoans,
          subtitle: loanSubtitle,
          onTap: onLoansTap,
        ),
        const SizedBox(height: 8),
        _RecordRow(
          icon: Icons.receipt_outlined,
          title: AppLocalizations.of(context).farmerDetailsTabExpenses,
          subtitle: l10n.profileExpensesSubtitle(money.format(monthExpenses)),
          onTap: onExpensesTap,
        ),
        const SizedBox(height: 8),
        _RecordRow(
          icon: Icons.receipt_long_outlined,
          title: AppLocalizations.of(context).adminInvTransactionHistoryTitle,
          subtitle: l10n.profileTransactionsSubtitle,
          onTap: onTransactionHistoryTap,
        ),
        const SizedBox(height: 8),
        _RecordRow(
          icon: Icons.handshake_outlined,
          title: l10n.coopMyOffersTitle,
          subtitle: l10n.coopProfileRowSubtitle,
          onTap: onCoopOffersTap,
        ),
        const SizedBox(height: 8),
        _RecordRow(
          icon: Icons.shopping_bag_outlined,
          title: AppLocalizations.of(context).buyerNavOrders,
          subtitle: l10n.profileOrdersSubtitle,
          onTap: onMyOrdersTap,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Cooperative Benefits Section
// ─────────────────────────────────────────────────────────────────────────────

class _CooperativeBenefitsHeader extends StatelessWidget {
  const _CooperativeBenefitsHeader();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 10),
      child: Text(
        AppLocalizations.of(context).enhCooperativeBenefits,
        style: GoogleFonts.poppins(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }
}

// Icon rendering intentionally has no per-row color — a single neutral
// tone for every row, matching farmer_bottom_nav.dart's established
// "simple, non-colorful" icon convention instead of the previous
// per-item rainbow of tinted circular backgrounds.
class _RecordRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _RecordRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppConstants.radiusLg),
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: context.saganaColors.cardBackground.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(AppConstants.radiusLg),
            border: Border.all(color: Colors.white.withValues(alpha: 0.50)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF455A64).withValues(alpha: 0.05),
                blurRadius: 8,
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.outline.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  color: Theme.of(context).colorScheme.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: Theme.of(context).colorScheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Market Linking Entry Card
// ─────────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────────
// Settings Shortcut Row  (replaces the old Support & Info / Sign Out block)
// ─────────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────────
// Profile Load Error
// ─────────────────────────────────────────────────────────────────────────────

class _ProfileLoadError extends StatelessWidget {
  final VoidCallback onRetry;
  // Distinguishes "you're offline" from a genuine load failure — same
  // underlying _profile == null result either way (fetchProfile() collapses
  // both cases), but the message/icon shown now reflects which one it
  // actually is, using connectivity state at render time. No caching of a
  // last-known profile added here — that's a separate, larger decision.
  final bool isOnline;
  const _ProfileLoadError({required this.onRetry, required this.isOnline});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isOnline ? Icons.error_outline_rounded : Icons.wifi_off_rounded,
              size: 40,
              color: Theme.of(
                context,
              ).colorScheme.outline.withValues(alpha: 0.60),
            ),
            const SizedBox(height: 12),
            Text(
              isOnline
                  ? AppLocalizations.of(context).couldNotLoadProfile
                  : AppLocalizations.of(context).youAreOffline,
              style: GoogleFonts.poppins(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            if (!isOnline) ...[
              const SizedBox(height: 4),
              Text(
                AppLocalizations.of(context).profileWillLoadWhenOnline,
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextButton(
              onPressed: onRetry,
              child: Text(
                AppLocalizations.of(context).retry,
                style: GoogleFonts.poppins(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
