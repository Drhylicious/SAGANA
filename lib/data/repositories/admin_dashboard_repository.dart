import 'package:flutter/foundation.dart' show debugPrint;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/offline_cache.dart';
import '../models/admin_reports_model.dart' show ReportPeriod, ReportPeriodExt;
import 'completed_order_dates.dart';
import '../models/admin_dashboard_model.dart';
import '../repositories/admin_loan_repository.dart';
import 'admin_reports_repository.dart';
import 'supply_chain_repository.dart';
import '../../core/utils/bod_schedule_utils.dart';
import '../../core/utils/quantity_utils.dart';
import '../../routes/app_routes.dart';
import 'farmer_lookup.dart';
import '../../core/l10n/localized_labels.dart';
import '../../core/utils/app_utils.dart';

// ─────────────────────────────────────────────────────────────────────────────
// AdminDashboardRepository
//
// Two distinct inventory domains are queried in this file — not
// interchangeable, and neither is a migration target for the other:
//   - cooperative_inventory: coop-owned agricultural inputs (fertilizer,
//     feeds, etc.), used by fetchKpiSummary(), fetchDashboardPriorities(),
//     and fetchManagementModuleBadges().
// ─────────────────────────────────────────────────────────────────────────────

class AdminDashboardRepository {
  final SupabaseClient _client = Supabase.instance.client;

  // Consolidated low-stock threshold — single source of truth for the three
  // sites below (fetchKpiSummary, fetchDashboardPriorities,
  // fetchManagementModuleBadges). Uses the more inclusive of the two
  // conditions previously duplicated across the file. Fixed per Phase 5,
  // item 5.2.
  bool _isLowStock(num onHand, num? reorderLevel) {
    final reorder = reorderLevel?.toDouble() ?? 0;
    return onHand.toDouble() <= reorder || onHand.toDouble() <= 0;
  }

  // ─── Phase 5, item 5.1 — shared per-load-cycle query cache ────────────────
  // fetchKpiSummary(), fetchDashboardPriorities(), fetchManagementModuleBadges(),
  // and fetchCoopPerformance() are all called concurrently via Future.wait in
  // admin_dashboard_screen.dart's _loadAll(), and several of them previously
  // queried cooperative_inventory, marketplace_listings (pending_review), and
  // user_roles (role=farmer) independently for identical filters. These three
  // cached Futures ensure exactly one round-trip per table per load cycle.
  // Caching the Future itself (not just the resolved value) is required for
  // correctness under Future.wait's concurrent execution: Dart's `??=` is a
  // single synchronous expression, so whichever method reaches it first
  // populates the field before any other method can race it — every other
  // caller then awaits that same in-flight Future rather than starting a
  // second query.
  //
  // clearDashboardCache() must be called once at the very start of every
  // fresh load cycle (see admin_dashboard_screen.dart's _loadAll()) —
  // otherwise a pull-to-refresh would silently reuse stale data.
  Future<List<Map<String, dynamic>>>? _inventoryRowsCache;
  Future<List<Map<String, dynamic>>>? _pendingListingRowsCache;
  Future<List<Map<String, dynamic>>>? _farmerRoleRowsCache;

  /// Every OfflineCache key the dashboard writes, for the screen notice.
  static List<String> cacheScreens() => [
    'admin_dash_inventory',
    'admin_dash_pending_listings',
    'admin_dash_farmer_roles',
    'admin_dash__kpiLoanDataAsOf_1',
    'admin_dash__kpiRevenueThisMonth_1',
    'admin_dash_fetchAdminFirstName_1',
    'admin_dash_fetchCoopPerformance_1b',
    'admin_dash_fetchCoopPerformance_3c',
    'admin_dash_fetchCoopPerformance_4c',
    'admin_dash_fetchCoopPerformance_5c',
    'admin_dash_fetchDashboardPriorities_1',
    'admin_dash_fetchDashboardPriorities_2',
    'admin_dash_fetchManagementModuleBadges_1',
    'admin_dash_fetchManagementModuleBadges_2',
    'admin_dash_fetchManagementModuleBadges_3',
    'admin_dash_fetchManagementModuleBadges_4',
    'admin_dash_fetchManagementModuleBadges_5',
  ];

  void clearDashboardCache() {
    _inventoryRowsCache = null;
    _pendingListingRowsCache = null;
    _farmerRoleRowsCache = null;
  }

  Future<List<Map<String, dynamic>>> _fetchActiveInventoryRows() {
    return _inventoryRowsCache ??= OfflineCache.load(
      screen: 'admin_dash_inventory',
      fetch: () => _client
          .from('cooperative_inventory')
          .select(
            'id, item_name, category, unit, quantity_on_hand, reorder_level',
          )
          .eq('is_active', true),
    );
  }

  Future<List<Map<String, dynamic>>> _fetchPendingListingRows() {
    return _pendingListingRowsCache ??= OfflineCache.load(
      screen: 'admin_dash_pending_listings',
      // New listings waiting for approval PLUS Farmer edit requests for
      // published listings: both are waiting on a Manager / Officer decision.
      fetch: () async {
        final listings = await _client
            .from('marketplace_listings')
            .select('id')
            .eq('status', 'pending_review');
        var edits = <Map<String, dynamic>>[];
        try {
          edits = List<Map<String, dynamic>>.from(
            await _client
                .from('listing_edit_requests')
                .select('id')
                .eq('status', 'pending'),
          );
        } catch (_) {
          // The edit-request table is not there yet: count the listings alone.
        }
        return [...listings, ...edits];
      },
    );
  }

  Future<List<Map<String, dynamic>>> _fetchFarmerRoleRows() {
    return _farmerRoleRowsCache ??= OfflineCache.load(
      screen: 'admin_dash_farmer_roles',
      fetch: () => _client
          .from('user_roles')
          .select('user_id, status')
          .eq('role', 'farmer'),
    );
  }

  // ─── KPI Summary ──────────────────────────────────────────────────────────

  Future<AdminKpiSummary> fetchKpiSummary() async {
    // Each block is independent (members, inventory, listings, revenue,
    // overdue loans, loan-maintenance timestamp), so they run concurrently
    // instead of one after another. Each helper keeps its own try/catch and
    // falls back to the same defaults as before.
    final membersF = _kpiMembers();
    final inventoryF = _kpiInventory();
    final listingsF = _kpiPendingListings();
    final revenueF = _kpiRevenueThisMonth();
    final overdueF = _kpiOverdueLoans();
    final asOfF = _kpiLoanDataAsOf();

    final members = await membersF;
    final inventory = await inventoryF;
    final pendingListings = await listingsF;
    final totalRevenue = await revenueF;
    final overdueLoans = await overdueF;
    final loanDataAsOf = await asOfF;

    return AdminKpiSummary(
      activeMembers: members.active,
      totalMembersTarget: members.failed ? 52 : members.total,
      pendingMembers: members.pending,
      totalStockKg: inventory.totalStockKg,
      activeInventoryItems: inventory.activeItems,
      lowStockAlertCount: inventory.lowStock,
      pendingListings: pendingListings,
      totalRevenueThisMonth: totalRevenue,
      overdueLoans: overdueLoans,
      loanDataAsOf: loanDataAsOf,
    );
  }

  Future<({int total, int pending, int active, bool failed})>
  _kpiMembers() async {
    int total = 0;
    int pending = 0;
    int active = 0;
    try {
      // Same rule as the Members tab: a draft is not a member yet, and an
      // active member is a farmer role whose status is 'active' — the same
      // status the Members badges, filter chips and Cooperative card use.
      final allFarmerRows = await _fetchFarmerRoleRows();
      total = allFarmerRows.where((r) => r['status'] != 'draft').length;
      pending = allFarmerRows.where((r) => r['status'] == 'pending').length;
      active = allFarmerRows.where((r) => r['status'] == 'active').length;
      return (total: total, pending: pending, active: active, failed: false);
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/members: $e');
      return (total: total, pending: pending, active: active, failed: true);
    }
  }

  Future<({double totalStockKg, int activeItems, int lowStock})>
  _kpiInventory() async {
    try {
      final rows = await _fetchActiveInventoryRows();
      final totalStockKg = rows.fold<double>(
        0,
        (sum, r) => sum + (r['quantity_on_hand'] as num).toDouble(),
      );
      final lowStock = rows
          .where(
            (r) => _isLowStock(
              r['quantity_on_hand'] as num,
              r['reorder_level'] as num?,
            ),
          )
          .length;
      return (
        totalStockKg: totalStockKg,
        activeItems: rows.length,
        lowStock: lowStock,
      );
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/inventory: $e');
      return (totalStockKg: 0.0, activeItems: 0, lowStock: 0);
    }
  }

  Future<int> _kpiPendingListings() async {
    try {
      final rows = await _fetchPendingListingRows();
      return rows.length;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/listings: $e');
      return 0;
    }
  }

  Future<double> _kpiRevenueThisMonth() async {
    try {
      final now = DateTime.now();
      final monthStart = DateTime(now.year, now.month, 1);
      final rows = await OfflineCache.load(
        screen: 'admin_dash__kpiRevenueThisMonth_1',
        // A completed order counts on the day the buyer confirmed receipt (see
        // CompletedOrderDates), the same day the Sales Report uses.
        fetch: () => CompletedOrderDates.withFallback((withReceivedAt) {
          final base = _client
              .from('orders')
              .select(withReceivedAt ? 'total_price, created_at, received_at' : 'total_price, created_at')
              .eq('status', 'completed');
          return withReceivedAt
              ? base.or(CompletedOrderDates.window(monthStart, null)!)
              : base.gte('created_at', monthStart.toIso8601String());
        }),
      );
      final marketTotal = rows.fold<double>(
        0,
        (s, r) => s + ((r['total_price'] as num?)?.toDouble() ?? 0),
      );
      // Include completed Cooperative Product Sales this month so Dashboard
      // monthly revenue matches Operational Reports.
      double coopProductTotal = 0;
      try {
        final ppRows = await OfflineCache.load(
          screen: 'admin_dash__kpiCoopProductRevThisMonth',
          fetch: () => _client
              .from('program_product_purchases')
              .select('total_amount, completed_at, requested_at')
              .eq('status', 'completed')
              .gte('requested_at', monthStart.toUtc().toIso8601String()),
        );
        for (final r in ppRows) {
          final ts = DateTime.tryParse(
            (r['completed_at'] ?? r['requested_at']) as String? ?? '',
          )?.toLocal();
          if (ts != null && !ts.isBefore(monthStart)) {
            coopProductTotal += ((r['total_amount'] as num?)?.toDouble() ?? 0);
          }
        }
      } catch (_) {}
      return marketTotal + coopProductTotal;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/revenue: $e');
      return 0;
    }
  }

  Future<int> _kpiOverdueLoans() async {
    try {
      // Single source of truth for loan counts — delegates to the Loan
      // module's own dashboard stats rather than re-querying farmer_loans.
      final loanStats = await AdminLoanRepository().fetchDashboardStats();
      return loanStats.overdueLoansCount;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/loans: $e');
      return 0;
    }
  }

  Future<DateTime?> _kpiLoanDataAsOf() async {
    try {
      // When run_daily_loan_maintenance() last confirmed a run, so the UI can
      // flag a stale Overdue figure. RLS-restricted to admins; an Officer
      // session gets a caught exception here, treated as "no warning".
      final rowRows = await OfflineCache.load(
        screen: 'admin_dash__kpiLoanDataAsOf_1',
        fetch: () => _client
            .from('loan_policy_settings')
            .select('last_maintenance_run_at')
            .eq('id', 1)
            .limit(1),
      );
      final row = rowRows.isEmpty ? null : rowRows.first;
      final raw = row?['last_maintenance_run_at'] as String?;
      return raw != null ? DateTime.parse(raw) : null;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchKpiSummary/loanDataAsOf: $e');
      return null;
    }
  }

  // ─── Dashboard Priorities (Dynamic Hero Card) ──────────────────────────────
  // Returns ordered list of items for the "Today's Priorities" hero card.
  // Items are sorted: critical first, then warning, then info.
  // BOD countdown is included only when meeting is ≤ 7 days away.

  Future<List<DashboardPriority>> fetchDashboardPriorities() async {
    final List<DashboardPriority> priorities = [];
    final now = DateTime.now();
    final bodDate = BodSchedule.upcoming();
    // Calendar-day difference, ignoring time-of-day on both sides — a plain
    // `.difference(now).inDays` undercounts by one for most of the day,
    // since `now` carries a time-of-day component while bodDate is always
    // midnight (e.g. checked at 3pm, a target 6 calendar-days away is only
    // ~5.6 Duration-days away, and .inDays truncates that to 5). Same
    // normalization already applied on the Farmer side (Farmer Home's
    // priority card, My Input Loans' BOD badge) so both sides count
    // "days until" the same way.
    final today = DateTime(now.year, now.month, now.day);
    final bodDay = DateTime(bodDate.year, bodDate.month, bodDate.day);
    final daysUntilBod = bodDay.difference(today).inDays;

    // BOD countdown — only when within 7 days
    if (daysUntilBod <= 7) {
      int farmersWithLoans = 0;
      try {
        // Single source of truth — see AdminLoanRepository.fetchDashboardStats().
        farmersWithLoans = (await AdminLoanRepository().fetchDashboardStats())
            .farmersOutstandingCount;
      } catch (e) {
        debugPrint(
          '[AdminDashboardRepository] fetchDashboardPriorities/bodLoans: $e',
        );
      }

      priorities.add(
        DashboardPriority(
          id: 'bod',
          level: DashboardPriorityLevel.warning,
          label: daysUntilBod == 0
              ? currentL10n().dlBodToday
              : currentL10n().dlBodInDays(daysUntilBod),
          value: currentL10n().dlFarmersWithLoans(farmersWithLoans),
          route: AppRoutes.loanDashboard,
          useGo: true, // switch to Loans tab
        ),
      );
    }

    // Overdue loans — always critical
    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchDashboardPriorities_2',
        fetch: () =>
            _client.from('farmer_loans').select('id').eq('status', 'overdue'),
      );
      if (rows.isNotEmpty) {
        priorities.add(
          DashboardPriority(
            id: 'overdue_loans',
            level: DashboardPriorityLevel.critical,
            label: currentL10n().dlOverdueLoans(rows.length),
            value: currentL10n().dlImmediateAttention,
            route: AppRoutes.loanDashboard,
            useGo: true,
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchDashboardPriorities/overdueLoans: $e',
      );
    }

    // Pending listings
    try {
      final rows = await _fetchPendingListingRows();
      if (rows.isNotEmpty) {
        priorities.add(
          DashboardPriority(
            id: 'pending_listings',
            level: DashboardPriorityLevel.warning,
            label: currentL10n().dlListingsAwaiting(rows.length),
            value: currentL10n().dlFarmersWaitingReview,
            route: AppRoutes.pendingApprovals,
            // AppRoutes.pendingApprovals is a root-navigator push route, not a
            // shell branch — MarketplaceDashboardScreen already pushes this same
            // route for its own "Pending Review" action. useGo:true previously
            // navigated outside the shell, dropping the bottom nav. Fixed per
            // Phase 1, item 1.2.
            useGo: false, // push above shell
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchDashboardPriorities/pendingListings: $e',
      );
    }

    // Low stock — cooperative-owned stock only, per the Inventory
    // architecture decision (inventory_batches is farmer-owned, a
    // different domain — this priority is specifically about the
    // co-op's own input stock running low).
    try {
      final rows = await _fetchActiveInventoryRows();
      final lowItems = rows
          .where(
            (r) => _isLowStock(
              r['quantity_on_hand'] as num,
              r['reorder_level'] as num?,
            ),
          )
          .toList();
      if (lowItems.isNotEmpty) {
        final names = lowItems
            .map((r) => r['item_name'] as String)
            .take(2)
            .join(', ');
        priorities.add(
          DashboardPriority(
            id: 'low_stock',
            level: DashboardPriorityLevel.warning,
            label: currentL10n().dlItemsLowStock(lowItems.length),
            value: names,
            route: AppRoutes.adminInventory,
            useGo: false, // push above shell
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchDashboardPriorities/lowStock: $e',
      );
    }

    // Crop requests awaiting review
    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchDashboardPriorities_1',
        fetch: () =>
            _client.from('crop_requests').select('id').eq('status', 'pending'),
      );
      if (rows.isNotEmpty) {
        priorities.add(
          DashboardPriority(
            id: 'crop_requests',
            level: DashboardPriorityLevel.warning,
            label: currentL10n().dlCropRequestsPending(rows.length),
            value: currentL10n().dlFarmersWaitingCatalog,
            route: AppRoutes.cropRequestApproval,
            useGo: false, // push above shell
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchDashboardPriorities/cropRequests: $e',
      );
    }

    // Pending members
    try {
      final allFarmerRows = await _fetchFarmerRoleRows();
      final rows = allFarmerRows
          .where((r) => r['status'] == 'pending')
          .toList();
      if (rows.isNotEmpty) {
        priorities.add(
          DashboardPriority(
            id: 'pending_members',
            level: DashboardPriorityLevel.info,
            label: currentL10n().dlMembersPending(rows.length),
            value: currentL10n().dlNewRegistrations,
            route: AppRoutes.farmerManagement,
            useGo: true, // switch to Members tab
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchDashboardPriorities/pendingMembers: $e',
      );
    }

    // Sort: critical → warning → info
    priorities.sort((a, b) => a.level.index.compareTo(b.level.index));
    return priorities;
  }

  // ─── Calendar Events ───────────────────────────────────────────────────────

  Future<List<CalendarEvent>> fetchCalendarEvents({
    required int year,
    required int month,
  }) async {
    final List<CalendarEvent> events = [];

    // BOD Meeting — auto-generated
    final bodDate = BodSchedule.firstSaturdayOf(year, month);
    events.add(
      CalendarEvent(
        id: 'bod-$year-$month',
        type: CalendarEventType.bodMeeting,
        date: bodDate,
        title: 'BOD Meeting',
        subtitle: 'Board of Directors Monthly Meeting',
        sourceModule: 'system',
      ),
    );

    // Loan due dates
    try {
      final start = DateTime(year, month, 1);
      final end = DateTime(year, month + 1, 1);
      final loanRows = await _client
          .from('farmer_loans')
          .select('id, farmer_id, next_payment_date')
          .gte('next_payment_date', start.toIso8601String())
          .lt('next_payment_date', end.toIso8601String())
          .neq('status', 'paid');

      if (loanRows.isNotEmpty) {
        final farmerIds = loanRows
            .map((r) => r['farmer_id'] as String)
            .toSet()
            .toList();
        // Consolidated per Phase 5, item 5.1 — was a private inline lookup,
        // now uses the shared farmer_lookup.dart utility already relied on
        // by AdminLoanRepository/AdminReportsRepository.
        final infoMap = await fetchFarmerInfoMap(_client, farmerIds);
        for (final r in loanRows) {
          final dt = DateTime.parse(r['next_payment_date'] as String);
          final name = infoMap[r['farmer_id'] as String]?.fullName ?? 'Farmer';
          events.add(
            CalendarEvent(
              id: 'loan-${r['id']}',
              type: CalendarEventType.loanDue,
              date: dt,
              title: 'Loan Payment Due',
              subtitle: name,
              referenceId: r['id'] as String,
              sourceModule: 'loans',
            ),
          );
        }
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCalendarEvents/loanDueDates: $e',
      );
    }

    // Harvests grouped by date
    try {
      final start = DateTime(year, month, 1);
      final end = DateTime(year, month + 1, 1);
      final rows = await _client
          .from('harvest_records')
          .select('id, crop_name, harvest_date, farmer_id').eq('source_type', 'self')
          .gte('harvest_date', start.toIso8601String())
          .lt('harvest_date', end.toIso8601String());

      final Map<String, List<Map<String, dynamic>>> byDate = {};
      for (final r in rows) {
        final dateKey = (r['harvest_date'] as String).substring(0, 10);
        byDate.putIfAbsent(dateKey, () => []).add(r);
      }
      for (final entry in byDate.entries) {
        final dt = DateTime.parse(entry.key);
        final count = entry.value.length;
        final crops = entry.value
            .map((r) => r['crop_name'] as String)
            .toSet()
            .take(2)
            .join(', ');
        events.add(
          CalendarEvent(
            id: 'harvest-${entry.key}',
            type: CalendarEventType.harvest,
            date: dt,
            title: '$count Harvest${count == 1 ? '' : 's'} Recorded',
            subtitle: crops,
            sourceModule: 'harvest',
          ),
        );
      }
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchCalendarEvents/harvest: $e');
    }

    // Broadcasts
    try {
      final start = DateTime(year, month, 1);
      final end = DateTime(year, month + 1, 1);
      final rows = await _client
          .from('broadcast_logs')
          .select('id, title, sent_at, category')
          .gte('sent_at', start.toIso8601String())
          .lt('sent_at', end.toIso8601String())
          .not('sent_at', 'is', null);
      for (final r in rows) {
        final dt = DateTime.parse(r['sent_at'] as String);
        events.add(
          CalendarEvent(
            id: 'broadcast-${r['id']}',
            type: CalendarEventType.announcement,
            date: dt,
            title: r['title'] as String,
            subtitle: (r['category'] as String?)?.toUpperCase(),
            referenceId: r['id'] as String,
            sourceModule: 'broadcast',
          ),
        );
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCalendarEvents/broadcasts: $e',
      );
    }

    // Program activities
    try {
      final start = DateTime(year, month, 1);
      final end = DateTime(year, month + 1, 1);
      final rows = await _client
          .from('program_activities')
          .select(
            'id, title, description, activity_date, location, program_id, '
            'cooperative_programs(program_name)',
          )
          .gte('activity_date', start.toIso8601String().split('T').first)
          .lt('activity_date', end.toIso8601String().split('T').first);
      for (final r in rows) {
        final dt = DateTime.parse(r['activity_date'] as String);
        final program = r['cooperative_programs'] as Map<String, dynamic>?;
        final programName = program?['program_name'] as String?;
        events.add(
          CalendarEvent(
            id: 'program-${r['id']}',
            type: CalendarEventType.program,
            date: dt,
            title: r['title'] as String,
            subtitle: (r['location'] as String?) ?? programName,
            referenceId: r['program_id'] as String,
            sourceModule: 'programs',
          ),
        );
      }
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchCalendarEvents/programs: $e');
    }

    events.sort((a, b) => a.date.compareTo(b.date));
    return events;
  }

  // ─── BOD Meeting Info ──────────────────────────────────────────────────────

  Future<BodMeetingInfo> fetchBodMeetingInfo() async {
    int farmersWithLoans = 0;
    try {
      // Single source of truth — see AdminLoanRepository.fetchDashboardStats().
      farmersWithLoans = (await AdminLoanRepository().fetchDashboardStats())
          .farmersOutstandingCount;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchBodMeetingInfo: $e');
    }

    return BodMeetingInfo(
      nextMeetingDate: BodSchedule.upcoming(),
      farmersWithOutstandingLoans: farmersWithLoans,
    );
  }

  // ─── Cooperative Management Badges ──────────────────────────────────────────────

  Future<List<ManagementModuleCard>> fetchManagementModuleBadges() async {
    String cropsBadge = '—';
    String loanItemsBadge = '—';
    String supplyChainBadge = '—';
    String pricesBadge = '—';
    String programsBadge = '—';

    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchManagementModuleBadges_5',
        fetch: () =>
            _client.from('crop_master').select('id').eq('is_active', true),
      );
      cropsBadge = rows.isEmpty
          ? currentL10n().dlBadgeNoCrops
          : currentL10n().dlBadgeCrops(rows.length);
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/crops: $e',
      );
    }

    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchManagementModuleBadges_4',
        fetch: () => _client
            .from('loan_items_master')
            .select('id')
            .eq('is_active', true),
      );
      loanItemsBadge = rows.isEmpty
          ? currentL10n().dlBadgeNoItems
          : currentL10n().dlBadgeItems(rows.length);
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/loanItems: $e',
      );
    }

    try {
      // Supplies that moved this calendar year (incoming + outgoing).
      final totals = await SupplyChainRepository().fetchYearTotals();
      supplyChainBadge = currentL10n().dlBadgeSupplies(totals.total);
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/supplyChain: $e',
      );
    }

    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchManagementModuleBadges_2',
        fetch: () => _client
            .from('price_records')
            .select('crop_name, recorded_at')
            .order('recorded_at', ascending: false)
            .limit(1),
      );
      if (rows.isNotEmpty) {
        final crop = rows.first['crop_name'] as String;
        final ts = DateTime.parse(rows.first['recorded_at'] as String);
        pricesBadge =
            '$crop · ${AppUtils.formatRelativeTime(ts, currentL10n())}';
      } else {
        pricesBadge = currentL10n().dlBadgeNoEntries;
      }
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/prices: $e',
      );
    }

    String inventoryBadge = '—';
    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchManagementModuleBadges_inventory',
        fetch: () => _client
            .from('cooperative_inventory')
            .select('id')
            .eq('is_active', true),
      );
      inventoryBadge = rows.isEmpty
          ? currentL10n().dlBadgeNoItems
          : currentL10n().dlBadgeItems(rows.length);
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/inventory: $e',
      );
    }

    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchManagementModuleBadges_1',
        fetch: () => _client
            .from('cooperative_programs')
            .select('id')
            .eq('status', 'active'),
      );
      programsBadge = rows.isEmpty
          ? currentL10n().dlBadgeNoPrograms
          : currentL10n().dlBadgeActive(rows.length);
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchManagementModuleBadges/programs: $e',
      );
    }

    return [
      ManagementModuleCard(
        id: 'inventory',
        title: 'Inventory Management',
        subtitle: 'Cooperative stock levels',
        badgeLabel: inventoryBadge,
        route: AppRoutes.adminInventory,
        useGo: false,
      ),
      ManagementModuleCard(
        id: 'crops',
        title: 'Crop Management',
        subtitle: 'Available crops & categories',
        badgeLabel: cropsBadge,
        route: AppRoutes.cropManagement,
        useGo: false,
      ),
      ManagementModuleCard(
        id: 'programs',
        title: 'Program Management',
        subtitle: 'Cooperative programs',
        badgeLabel: programsBadge,
        route: AppRoutes.programManagement,
        useGo: false,
      ),
      ManagementModuleCard(
        id: 'loan-items',
        title: 'Loan Item Catalog',
        subtitle: 'Seeds, fertilizers & supplies',
        badgeLabel: loanItemsBadge,
        route: AppRoutes.loanItemManagement,
        useGo: false,
      ),
      ManagementModuleCard(
        id: 'supply-chain',
        title: 'Supply Chain Management',
        subtitle: 'Track products from source to consumer',
        badgeLabel: supplyChainBadge,
        route: AppRoutes.supplyChain,
        useGo: false,
      ),
      ManagementModuleCard(
        id: 'prices',
        title: 'Price Management',
        subtitle: 'Cooperative & public market prices',
        badgeLabel: pricesBadge,
        route: AppRoutes.priceManagement,
        useGo: false,
      ),
    ];
  }

  // ─── Recent Activity ───────────────────────────────────────────────────────
  /// Every row of a query, read a page at a time (the server hands out at most 1,000 rows per
  /// request, so a plain select would silently stop there as the cooperative grows).
  Future<List<Map<String, dynamic>>> _allRows(
    PostgrestTransformBuilder<List<Map<String, dynamic>>> Function(int from, int to) page,
  ) async {
    const size = 1000;
    final all = <Map<String, dynamic>>[];
    for (var from = 0; ; from += size) {
      final rows = await page(from, from + size - 1);
      all.addAll(rows);
      if (rows.length < size) break;
    }
    return all;
  }

  Future<CoopPerformanceSummary> fetchCoopPerformance() async {
    int totalHarvests = 0;
    int activeListings = 0;
    double salesAmount = 0;
    int activeMembersThisSeason = 0;

    // Every figure on this card is for the CURRENT YEAR and starts again each January, so a year
    // never piles onto the last one. (The season is the calendar year.)
    final now = DateTime.now();
    final yearStart = DateTime(now.year, 1, 1);
    final yearStartDate =
        '${yearStart.year}-${yearStart.month.toString().padLeft(2, '0')}-${yearStart.day.toString().padLeft(2, '0')}';
    final yearStartUtc = yearStart.toUtc().toIso8601String();

    try {
      // An exact count by the database, not rows downloaded and counted.
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchCoopPerformance_5c',
        fetch: () async => [
          {
            'n': await _client
                .from('harvest_records')
                .count().eq('source_type', 'self')
                .gte('harvest_date', yearStartDate),
          },
        ],
      );
      totalHarvests = (rows.first['n'] as num).toInt();
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCoopPerformance/harvests: $e',
      );
    }

    // Farmer Stock: what the Farmers still hold of what they harvested THIS YEAR. A batch holds its
    // stock as "available" (not listed yet) plus "reserved" (listed or ordered); sold stock is
    // gone and a withdrawn batch is not stock. Added up per unit.
    var farmerStock = <({double quantity, String unit})>[];
    try {
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchCoopPerformance_4c',
        fetch: () => _allRows(
          (from, to) => _client
              .from('inventory_batches')
              .select('available_kg, reserved_kg, unit, status')
              .neq('status', 'withdrawn')
              .gte('created_at', yearStartUtc)
              .order('id')
              .range(from, to),
        ),
      );
      final byUnit = <String, double>{};
      for (final r in rows) {
        final unit = unitOrDefault(r['unit'] as String?);
        final held =
            ((r['available_kg'] as num?)?.toDouble() ?? 0) +
            ((r['reserved_kg'] as num?)?.toDouble() ?? 0);
        if (held > 0) byUnit[unit] = (byUnit[unit] ?? 0) + held;
      }
      // The biggest first, so the main unit leads.
      final entries = byUnit.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      farmerStock = [for (final e in entries) (quantity: e.value, unit: e.key)];
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCoopPerformance/farmerStock: $e',
      );
    }

    try {
      // Every listing the Manager approved this year: approved, or approved and since sold out
      // (a sold-out listing is still an approved listing). Pending, disapproved and withdrawn
      // ones are not counted. It used to count only those with stock left, which is why the
      // card read lower than All Listings.
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchCoopPerformance_3c',
        fetch: () async => [
          {
            'n': await _client
                .from('marketplace_listings')
                .count()
                .inFilter('status', ['approved', 'sold'])
                .gte('created_at', yearStartUtc),
          },
        ],
      );
      activeListings = (rows.first['n'] as num).toInt();
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCoopPerformance/listings: $e',
      );
    }

    try {
      // What the Farmers have sold THIS YEAR: the very total the Sales Report gives for "This
      // Year" (Offer to Cooperative, Marketplace, Informal Sale and DA-AMAD Market Linking).
      final window = ReportPeriod.thisYear.range();
      final report = await AdminReportsRepository().fetchSalesReportForRange(window.startDate, window.endDate);
      salesAmount = report.totalRevenue;
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchCoopPerformance/sales: $e');
    }

    int totalMembers = 0;
    bool totalMembersQueryFailed = false;
    Set<String> activeFarmerIds = {};
    try {
      // Total registered membership, replacing the hardcoded constant of 52.
      // See Phase 2, item 2.5. Consolidated per Phase 5, item 5.1 — shares
      // the same farmer user_roles row set as fetchKpiSummary()/
      // fetchDashboardPriorities() via _fetchFarmerRoleRows().
      //
      // Active-only (Phase 4 fix, applied here after the Admin Dashboard's
      // "Member Participation: X of Y" figure was found to still count
      // every farmer role row regardless of status — including draft,
      // pending, rejected, and suspended accounts that never became real
      // members — while the Reports/Analytics tab's equivalent figures
      // were already scoped to active members only. Matches
      // AdminReportsRepository / AdminAnalyticsRepository's identical fix.
      final rows = await _fetchFarmerRoleRows();
      activeFarmerIds = rows
          .where((r) => r['status'] == 'active')
          .map((r) => r['user_id'] as String)
          .toSet();
      totalMembers = activeFarmerIds.length;
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCoopPerformance/totalMembers: $e',
      );
      totalMembersQueryFailed = true;
    }

    try {
      final seasonStart = yearStartDate;
      final rows = await OfflineCache.load(
        screen: 'admin_dash_fetchCoopPerformance_1b',
        fetch: () => _allRows(
          (from, to) => _client
              .from('harvest_records')
              .select('farmer_id').eq('source_type', 'self')
              .gte('harvest_date', seasonStart)
              .order('id')
              .range(from, to),
        ),
      );
      activeMembersThisSeason = rows
          .map((r) => r['farmer_id'] as String)
          .toSet()
          .intersection(activeFarmerIds)
          .length;
    } catch (e) {
      debugPrint(
        '[AdminDashboardRepository] fetchCoopPerformance/activeMembers: $e',
      );
    }

    return CoopPerformanceSummary(
      totalHarvests: totalHarvests,
      farmerStock: farmerStock,
      activeListings: activeListings,
      salesAmount: salesAmount,
      activeMembersThisSeason: activeMembersThisSeason,
      totalMembers: totalMembersQueryFailed
          ? 52
          : totalMembers, // fallback only when the query itself threw — a genuine zero-member result is reported as 0, not masked
    );
  }

  // ─── Admin Display Name ─────────────────────────────────────────────────────

  Future<String?> fetchAdminFirstName() async {
    try {
      final userId = _client.auth.currentUser?.id;
      if (userId == null) return null;
      final rowRows = await OfflineCache.load(
        screen: 'admin_dash_fetchAdminFirstName_1',
        fetch: () => _client
            .from('user_information')
            .select('full_name')
            .eq('user_id', userId)
            .limit(1),
      );
      final row = rowRows.isEmpty ? null : rowRows.first;
      final name = row?['full_name'] as String?;
      if (name == null || name.isEmpty) return null;
      return name.split(' ').first; // first name only, matches prior behavior
    } catch (e) {
      debugPrint('[AdminDashboardRepository] fetchAdminFirstName: $e');
      return null;
    }
  }

  // ─── Helpers ──────────────────────────────────────────────────────────────
  // BOD-Saturday math now lives solely in core/utils/bod_schedule_utils.dart
  // — see BodSchedule.upcoming() and BodSchedule.firstSaturdayOf(). The two
  // private methods formerly here computed the "next" case incorrectly on
  // the BOD Saturday itself (always rolled to next month instead of showing
  // today), which made the "BOD Meeting — TODAY" label above unreachable in
  // practice — using the shared, already-correct utility fixes that as a
  // side effect of this consolidation.
}
