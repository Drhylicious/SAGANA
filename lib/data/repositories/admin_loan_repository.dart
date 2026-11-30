import '../../core/l10n/localized_labels.dart';
import '../../core/utils/chunked_in.dart';
import '../../core/utils/fetch_all_rows.dart';
import 'coop_shelf_life_repository.dart';
import '../services/offline_actions.dart'
    show isOfflineConnectionFailure, OfflineActionBlocked;
import 'dart:math' show Random;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/offline_cache.dart';
import '../services/app_event_service.dart';
import '../services/connectivity_service.dart';
import '../services/server_only.dart';
import '../services/hive_service.dart';
import '../../core/utils/bod_schedule_utils.dart';
import '../models/admin_loan_model.dart';
import '../models/loan_capital_standing.dart';
import '../models/loan_model.dart';
import '../models/loan_request_model.dart';
import 'admin_activity_repository.dart';
import 'farmer_lookup.dart';
import '../models/admin_log_message.dart';
import 'paged_query.dart';

/// Repository for all admin-side loan operations.
///
/// NOTE: Dashboard, Issue-Loan, and Record-Payment methods are implemented.
/// The remaining methods (fetchAllLoans for History, fetchLoanById for
/// Loan Details, markLoanAsPaid, fetchAllTimeLoanSummary) will be added
/// incrementally as each subsequent Loans Module screen is built.
///
/// Column reference (cross-checked against supabase_schema_loans.sql and
/// supabase_schema_fixes.sql):
///   farmer_loans: id, farmer_id, reference_no, issued_date, total_value,
///                 amount_paid, status, notes, next_payment_date,
///                 monthly_payment, created_at, updated_at
///   farmer_loan_items: id, loan_id, item_name, quantity, unit,
///                      unit_price, line_total, created_at
///   farmer_loan_payments: id, loan_id, payment_date, amount_paid,
///                         running_balance, notes, recorded_by, created_at
///
/// WRITE METHODS DELIBERATELY DO NOT SWALLOW ERRORS.
/// Every other repository in this project catches internally and returns
/// null/empty on failure, which is correct for reads. For issueLoan() and
/// recordPayment() — financial writes — silently swallowing a failure would
/// mean money changing hands while the admin believes it succeeded. Both
/// throw; the screen decides whether to retry, show an error, or fall back
/// to the offline queue.
class AdminLoanRepository {
  final SupabaseClient _client = Supabase.instance.client;

  // ─── Dashboard KPI stats ───────────────────────────────────────────────

  Future<LoanDashboardStats> fetchDashboardStats() async {
    try {
      // Every loan, not just the first 1,000: these figures are money totals (fetch_all_rows.dart).
      // Cached via OfflineCache so KPI cards & BOD banner survive offline mode.
      final rows = await OfflineCache.load(
        screen: 'loans_dashboard_stats',
        fetch: () => fetchAllRows(
          (from, to) => _client
              .from('farmer_loans')
              .select(
                'farmer_id, status, total_value, amount_paid, monthly_payment, updated_at',
              )
              .order('id')
              .range(from, to),
        ),
      );

      int active = 0;
      int overdue = 0;
      int paidThisMonth = 0;
      double totalOutstanding = 0;
      double totalExpected = 0;
      double totalOverdueAmount = 0;
      final farmersOwing = <String>{};
      final now = DateTime.now();

      for (final row in rows) {
        final status = row['status'] as String? ?? 'active';
        final totalValue = (row['total_value'] as num).toDouble();
        final amountPaid = (row['amount_paid'] as num? ?? 0).toDouble();
        final monthlyPayment = (row['monthly_payment'] as num? ?? 0).toDouble();

        if (status == 'active' || status == 'overdue') {
          totalExpected += monthlyPayment;
          farmersOwing.add(row['farmer_id'] as String);
          final remaining = (totalValue - amountPaid).clamp(0, double.infinity);
          if (status == 'active') {
            active++;
          } else {
            overdue++;
            totalOverdueAmount += remaining;
          }
          totalOutstanding += remaining;
        } else if (status == 'paid') {
          final updatedAt = DateTime.tryParse(
            row['updated_at'] as String? ?? '',
          )?.toLocal();
          if (updatedAt != null &&
              updatedAt.year == now.year &&
              updatedAt.month == now.month) {
            paidThisMonth++;
          }
        }
      }

      return LoanDashboardStats(
        activeLoansCount: active,
        overdueLoansCount: overdue,
        paidThisMonthCount: paidThisMonth,
        totalOutstanding: totalOutstanding,
        totalExpectedThisCycle: totalExpected,
        farmersOutstandingCount: farmersOwing.length,
        totalOverdueAmount: totalOverdueAmount,
      );
    } catch (_) {
      return LoanDashboardStats.empty();
    }
  }

  /// This-month vs. last-month total collections, anchored to real calendar
  /// boundaries. Deliberately NOT derived from fetchMonthlyCollectionTrend()
  /// — that method's buckets only include months with actual payment rows,
  /// so early in a new month (before payments have come in), its "last
  /// bucket" would silently be last month's data mislabeled as current.
  Future<(double, double)> fetchCollectionsThisVsLastMonth() async {
    try {
      final now = DateTime.now();
      final startOfThisMonth = DateTime(now.year, now.month, 1);
      final startOfLastMonth = DateTime(now.year, now.month - 1, 1);

      final rows = await fetchAllRows(
        (from, to) => _client
            .from('farmer_loan_payments')
            .select('amount_paid, payment_date')
            .gte('payment_date', _dateOnly(startOfLastMonth))
            .order('id')
            .range(from, to),
      );

      double thisMonth = 0;
      double lastMonth = 0;
      for (final row in rows) {
        final date = DateTime.parse(row['payment_date'] as String);
        final amount = (row['amount_paid'] as num).toDouble();
        if (!date.isBefore(startOfThisMonth)) {
          thisMonth += amount;
        } else if (!date.isBefore(startOfLastMonth)) {
          lastMonth += amount;
        }
      }
      return (thisMonth, lastMonth);
    } catch (_) {
      return (0.0, 0.0);
    }
  }

  /// This-month vs. last-month count of loans that reached 'paid' status,
  /// anchored to real calendar boundaries — mirrors fetchDashboardStats()'s
  /// paidThisMonthCount derivation (farmer_loans.updated_at) so the KPI
  /// card and its delta describe the same underlying quantity. Deliberately
  /// separate from fetchCollectionsThisVsLastMonth(), which measures ₱
  /// collected, not loans paid off — the two are different metrics that
  /// happened to be conflated on the "Paid This Month" card before this fix.
  Future<(int, int)> fetchPaidCountThisVsLastMonth() async {
    try {
      final now = DateTime.now();
      final startOfThisMonth = DateTime(now.year, now.month, 1);
      final startOfLastMonth = DateTime(now.year, now.month - 1, 1);

      final rows = await OfflineCache.load(
        screen: 'loans_paid_trend',
        fetch: () => fetchAllRows(
          (from, to) => _client
              .from('farmer_loans')
              .select('updated_at')
              .eq('status', 'paid')
              .gte('updated_at', _dateOnly(startOfLastMonth))
              .order('id')
              .range(from, to),
        ),
      );

      int thisMonth = 0;
      int lastMonth = 0;
      for (final row in rows) {
        final date = DateTime.tryParse(
          row['updated_at'] as String? ?? '',
        )?.toLocal();
        if (date == null) continue;
        if (!date.isBefore(startOfThisMonth)) {
          thisMonth++;
        } else if (!date.isBefore(startOfLastMonth)) {
          lastMonth++;
        }
      }
      return (thisMonth, lastMonth);
    } catch (_) {
      return (0, 0);
    }
  }

  // ─── Overdue / Active loan previews (Dashboard sections) ──────────────

  Future<List<AdminLoanSummary>> fetchOverdueLoans({int limit = 3}) =>
      _fetchLoansByStatus(['overdue'], limit: limit);

  Future<List<AdminLoanSummary>> fetchActiveLoans({int limit = 5}) =>
      _fetchLoansByStatus(['active'], limit: limit);

  /// All active + overdue loans, unlimited — used to populate the offline
  /// cache for Record Payment's BOD-meeting mode. Also usable as a general
  /// "all outstanding loans" fetch beyond the Dashboard's capped previews.
  Future<List<AdminLoanSummary>> fetchAllActiveAndOverdueLoans() =>
      _fetchLoansByStatus(['active', 'overdue'], limit: null);

  Future<List<AdminLoanSummary>> _fetchLoansByStatus(
    List<String> statuses, {
    required int? limit,
  }) async {
    try {
      final enriched = await OfflineCache.load(
        screen: 'loans_${statuses.join('_')}_${limit ?? 'all'}',
        fetch: () async {
          var query = _client
              .from('farmer_loans')
              .select(
                '*, farmer_loan_items(item_name), cooperative_programs(program_name)',
              )
              .inFilter('status', statuses)
              .order('next_payment_date', ascending: true);

          final rows = limit != null
              ? await query.limit(limit)
              // No limit asked for: every page, not just the first 1,000 (fetch_all_rows.dart).
              : await fetchAllRows(
                  (from, to) => query
                      .order('next_payment_date', ascending: true)
                      .order('id')
                      .range(from, to),
                );

          if (rows.isEmpty) return <Map<String, dynamic>>[];

          final farmerIds = rows
              .map((r) => r['farmer_id'] as String)
              .toSet()
              .toList();
          final farmerInfo = await fetchFarmerInfoMap(_client, farmerIds);

          return rows.map<Map<String, dynamic>>((row) {
            final info = farmerInfo[row['farmer_id']];
            final items = ((row['farmer_loan_items'] as List?) ?? [])
                .map((i) => i['item_name'] as String)
                .toList();
            return {
              ...row,
              '_farmer_name': info?.fullName ?? currentL10n().dlUnknownFarmer,
              '_item_names': items,
            };
          }).toList();
        },
      );
      return _summariesFromCachedRows(enriched);
    } catch (_) {
      return [];
    }
  }

  // Rebuilds AdminLoanSummary from rows cached with the farmer name and item
  // names merged in (see _fetchLoansByStatus / fetchAllLoans).
  List<AdminLoanSummary> _summariesFromCachedRows(
    List<Map<String, dynamic>> enriched,
  ) {
    return enriched
        .map(
          (row) => AdminLoanSummary.fromRow(
            row,
            farmerName: row['_farmer_name'] as String,
            itemNames: (row['_item_names'] as List).cast<String>(),
          ),
        )
        .toList();
  }

  // ─── Loan History (all-loans registry) ─────────────────────────────────

  /// OfflineCache key for the all-loans list with these date bounds (matches the key
  /// written by fetchAllLoans with no status filter), for the loan report notice.
  String allLoansCacheScreen({DateTime? issuedAfter, DateTime? issuedBefore}) {
    final after = issuedAfter == null ? 'any' : _dateOnly(issuedAfter);
    final before = issuedBefore == null ? 'any' : _dateOnly(issuedBefore);
    return 'loans_all_any_${after}_$before';
  }

  /// Fetches loans matching the given server-side filters. Farmer-name
  /// search is applied client-side afterward via AdminLoanListFilter,
  /// since farmer name isn't a column on farmer_loans — same reasoning
  /// FarmerManagementRepository uses for its own FarmerListFilter extension.
  Future<List<AdminLoanSummary>> fetchAllLoans({
    String? statusFilter,
    DateTime? issuedAfter,
    DateTime? issuedBefore,
  }) async {
    try {
      final after = issuedAfter == null ? 'any' : _dateOnly(issuedAfter);
      final before = issuedBefore == null ? 'any' : _dateOnly(issuedBefore);
      final enriched = await OfflineCache.load(
        screen: 'loans_all_${statusFilter ?? 'any'}_${after}_$before',
        fetch: () async {
          var query = _client
              .from('farmer_loans')
              .select(
                '*, farmer_loan_items(item_name), cooperative_programs(program_name)',
              );
          if (statusFilter != null) {
            query = query.eq('status', statusFilter);
          }
          if (issuedAfter != null) {
            query = query.gte('issued_date', _dateOnly(issuedAfter));
          }
          if (issuedBefore != null) {
            query = query.lte('issued_date', _dateOnly(issuedBefore));
          }

          final rows = await fetchAllPages(
            query.order('issued_date', ascending: false),
          );

          if (rows.isEmpty) return <Map<String, dynamic>>[];

          final farmerIds = rows
              .map((r) => r['farmer_id'] as String)
              .toSet()
              .toList();
          final farmerInfo = await fetchFarmerInfoMap(_client, farmerIds);

          return rows.map<Map<String, dynamic>>((row) {
            final info = farmerInfo[row['farmer_id']];
            final items = ((row['farmer_loan_items'] as List?) ?? [])
                .map((i) => i['item_name'] as String)
                .toList();
            return {
              ...row,
              '_farmer_name': info?.fullName ?? currentL10n().dlUnknownFarmer,
              '_item_names': items,
            };
          }).toList();
        },
      );
      return _summariesFromCachedRows(enriched);
    } catch (_) {
      return [];
    }
  }

  /// All-time aggregates for History's summary card. "Healthy" is a simple
  /// heuristic — overdue loans making up more than 20% of currently
  /// outstanding (active + overdue) loans flips it to "Needs Attention".
  Future<AllTimeLoanSummary> fetchAllTimeLoanSummary() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'loan_all_time_summary',
        fetch: () => _client
            .from('farmer_loans')
            .select('status, total_value, amount_paid'),
      );

      double totalIssued = 0;
      double totalCollected = 0;
      int overdueCount = 0;
      int outstandingCount = 0;

      for (final row in rows) {
        final status = row['status'] as String? ?? 'active';
        final totalValue = (row['total_value'] as num).toDouble();
        final amountPaid = (row['amount_paid'] as num? ?? 0).toDouble();

        totalIssued += totalValue;
        totalCollected += amountPaid;

        if (status == 'active' || status == 'overdue') {
          outstandingCount++;
          if (status == 'overdue') {
            overdueCount++;
          }
        }
      }

      final totalOutstanding = (totalIssued - totalCollected)
          .clamp(0, double.infinity)
          .toDouble();
      final repaymentRate = totalIssued > 0
          ? (totalCollected / totalIssued * 100)
          : 0.0;
      final bool isHealthy;
      if (rows.isEmpty) {
        isHealthy = true;
      } else if (outstandingCount == 0 ||
          (overdueCount / outstandingCount) <= 0.2) {
        isHealthy = true;
      } else {
        isHealthy = false;
      }

      return AllTimeLoanSummary(
        totalLoanCount: rows.length,
        totalIssued: totalIssued,
        totalCollected: totalCollected,
        totalOutstanding: totalOutstanding,
        repaymentRatePercent: repaymentRate,
        isHealthy: isHealthy,
      );
    } catch (_) {
      return AllTimeLoanSummary.empty();
    }
  }

  /// Builds a monthly collection trend from farmer_loan_payments.
  /// Always returns a dense, gap-filled array of exactly [months] entries
  /// when there's at least one real payment in the window — a sparse,
  /// gap-skipping array would silently mislabel the x-axis whenever a
  /// trailing month had zero collections (see fetchYieldTrend()'s doc
  /// comment in admin_reports_repository.dart for the full reasoning; this
  /// method had the identical bug).
  Future<List<double>> fetchMonthlyCollectionTrend({int months = 6}) async {
    try {
      final now = DateTime.now();
      final cutoff = DateTime(now.year, now.month - (months - 1), 1);
      final rows = await OfflineCache.load(
        screen: 'loan_collection_trend_$months',
        fetch: () => _client
            .from('farmer_loan_payments')
            .select('amount_paid, payment_date')
            .gte('payment_date', _dateOnly(cutoff)),
      );
      if (rows.isEmpty) return [];

      final buckets = <String, double>{};
      for (final row in rows) {
        final date = DateTime.parse(row['payment_date'] as String);
        final key = '${date.year}-${date.month.toString().padLeft(2, '0')}';
        buckets[key] =
            (buckets[key] ?? 0) + (row['amount_paid'] as num).toDouble();
      }

      return List.generate(months, (i) {
        final offset = months - 1 - i;
        final date = DateTime(now.year, now.month - offset, 1);
        final key = '${date.year}-${date.month.toString().padLeft(2, '0')}';
        return buckets[key] ?? 0.0;
      });
    } catch (_) {
      return [];
    }
  }

  /// A single loan's current summary, used when Record Payment is opened
  /// directly with a loanId (from a loan card or Loan Details) — a fresh,
  /// precise lookup rather than trusting a possibly-stale cached list.
  /// Only meaningful while online; the screen falls back to its cached
  /// active-loans list when offline.
  Future<AdminLoanSummary?> fetchLoanSummaryById(String loanId) async {
    try {
      final row = await _client
          .from('farmer_loans')
          .select('*, farmer_loan_items(item_name)')
          .eq('id', loanId)
          .maybeSingle();
      if (row == null) return null;

      final farmerId = row['farmer_id'] as String;
      final info = (await fetchFarmerInfoMap(_client, [farmerId]))[farmerId];
      final items = ((row['farmer_loan_items'] as List?) ?? [])
          .map((i) => i['item_name'] as String)
          .toList();

      return AdminLoanSummary.fromRow(
        row,
        farmerName: info?.fullName ?? currentL10n().dlUnknownFarmer,
        itemNames: items,
      );
    } catch (_) {
      return null;
    }
  }

  // ─── Farmer roster (Issue-Loan + Record-Payment pickers; Hive-cached) ──

  /// Fetches the roster of currently-active farmer members (id, name,
  /// member ID, photo) — deliberately unfiltered by search, since the
  /// cooperative only has ~52 farmers and pickers filter client-side.
  ///
  /// Restricted to user_roles.status = 'active' (Admin-Loan Issue 1.3):
  /// this roster backs both Issue New Loan's and Record Payment's farmer
  /// pickers, and a draft/pending/rejected/suspended account is not a
  /// cooperative member in good standing — they must not be selectable to
  /// receive a new loan, nor show up mixed into the member directory search.
  /// A farmer who already has an existing loan but is no longer active is
  /// NOT lost by this filter: record_payment_screen.dart separately merges
  /// in anyone appearing in fetchAllActiveAndOverdueLoans() so an existing
  /// debt always remains collectible regardless of the farmer's current
  /// status. issue_loan() itself does not need a matching client-only
  /// filter to be authoritative — see the accompanying RPC hardening
  /// migration for the server-side enforcement.
  Future<List<FarmerPickerResult>> fetchFarmerRoster() async {
    try {
      final activeRoleRows = await _client
          .from('user_roles')
          .select('user_id')
          .eq('role', 'farmer')
          .eq('status', 'active');
      final activeIds = activeRoleRows
          .map((r) => r['user_id'] as String)
          .toList();
      if (activeIds.isEmpty) return [];

      final profileRows = await chunkedIn(activeIds, (slice) => _client.from('farmer_profiles').select('user_id').inFilter('user_id', slice));

      if (profileRows.isEmpty) return [];

      final ids = profileRows.map((r) => r['user_id'] as String).toList();
      final infoRows = await chunkedIn(ids, (slice) => _client.from('user_information').select('user_id, full_name, profile_photo_url').inFilter('user_id', slice));

      final names = {
        for (final r in infoRows)
          r['user_id'] as String:
              r['full_name'] as String? ?? currentL10n().dlUnknownFarmer,
      };
      final photos = {
        for (final r in infoRows)
          r['user_id'] as String: r['profile_photo_url'] as String?,
      };

      final roster = profileRows
          .map(
            (r) => FarmerPickerResult(
              id: r['user_id'] as String,
              fullName: names[r['user_id']] ?? currentL10n().dlUnknownFarmer,
              profilePhotoUrl: photos[r['user_id']],
            ),
          )
          .toList();
      roster.sort((a, b) => a.fullName.compareTo(b.fullName));
      return roster;
    } catch (_) {
      return [];
    }
  }

  /// Current outstanding balance + overdue flag for a farmer, shown as a
  /// warning banner once selected on the Issue-Loan form. Read-only —
  /// requires connectivity; the screen skips calling this while offline.
  Future<FarmerLoanStanding> fetchFarmerLoanStanding(String farmerId) async {
    try {
      final rows = await _client
          .from('farmer_loans')
          .select('total_value, amount_paid, status')
          .eq('farmer_id', farmerId)
          .neq('status', 'paid');

      double outstanding = 0;
      bool hasOverdue = false;
      for (final row in rows) {
        final totalValue = (row['total_value'] as num).toDouble();
        final amountPaid = (row['amount_paid'] as num? ?? 0).toDouble();
        outstanding += (totalValue - amountPaid).clamp(0, double.infinity);
        if (row['status'] == 'overdue') hasOverdue = true;
      }

      // The old "minimum capital contribution" is not part of issuing a loan
      // (see supabase_schema_farmer_loan_requests.sql). The rule now is per loan
      // item: its value cannot exceed the Capital Share. The database enforces it
      // (supabase_schema_loan_capital_eligibility.sql); the number is read here
      // only so the screen can show the limit. If it cannot be read it is null.
      double? capitalShare;
      double? overdueBalance;
      try {
        final res =
            await _client.rpc(
                  'get_loan_capital_standing',
                  params: {'p_farmer_id': farmerId},
                )
                as List;
        if (res.isNotEmpty) {
          final standing = LoanCapitalStanding.fromMap(
            Map<String, dynamic>.from(res.first as Map),
          );
          capitalShare = standing.maxItemValue;
          overdueBalance = standing.overdueBalance;
        }
      } catch (_) {}
      return FarmerLoanStanding(
        outstandingBalance: outstanding,
        hasOverdueLoan: hasOverdue || (overdueBalance ?? 0) > 0,
        capitalShare: capitalShare,
        overdueBalance: overdueBalance,
      );
    } catch (_) {
      return const FarmerLoanStanding(
        outstandingBalance: 0,
        hasOverdueLoan: false,
      );
    }
  }

  /// Loan-eligible items, joined with their inventory identity and current
  /// stock — powers Issue New Loan's item picker.
  Future<List<LoanCatalogItem>> fetchLoanEligibleItems() async {
    try {
      final rows = await _client
          .from('loan_items_master')
          .select(
            'id, unit_price, '
            'cooperative_inventory!inner(id, item_name, category, item_type, unit, quantity_on_hand, image_url, source)',
          )
          .eq('is_loan_eligible', true)
          .eq('cooperative_inventory.is_active', true);
      // The picker follows the Loan Item Catalog, which follows Inventory:
      // an entry archived in the catalog or in Inventory is left out by the
      // two filters above, and an item that is Unavailable (awaiting
      // inspection) or Rotten/Lost in Inventory is left out here.
      final shelf = await CoopShelfLifeRepository().fetchByItem();
      return rows.map((r) => LoanCatalogItem.fromMap(r)).where((i) {
        final state =
            (shelf[i.inventoryItemId] ?? CoopItemShelfLife.none).state;
        return state != CoopShelfState.onHold &&
            state != CoopShelfState.rottenLost;
      }).toList();
    } catch (_) {
      return [];
    }
  }

  /// All catalog items regardless of eligibility, with loan-specific
  /// settings included — powers Loan Item Catalog management (admin-only).
  /// Unlike fetchLoanEligibleItems(), this is not filtered to eligible
  /// items, since the admin needs to see and toggle ineligible ones too.
  Future<List<LoanCatalogItem>> fetchAllCatalogItems() async {
    try {
      final rows = await _client
          .from('loan_items_master')
          .select(
            'id, unit_price, is_loan_eligible, notes, '
            'cooperative_inventory!inner(id, item_name, category, item_type, unit, quantity_on_hand, image_url, source, is_active)',
          );
      // Entries of an archived Inventory item are kept: the catalog shows them
      // under Archived instead of losing them.
      return rows.map((r) => LoanCatalogItem.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<bool> updateLoanCatalogRules({
    required String loanItemId,
    required double unitPrice,
    required bool isLoanEligible,
    String? notes,
  }) async {
    try {
      await _client
          .from('loan_items_master')
          .update({
            'unit_price': unitPrice,
            'is_loan_eligible': isLoanEligible,
            'notes': notes,
          })
          .eq('id', loanItemId);
      AdminActivityRepository().log(
        module: 'loans',
        actionType: 'updated',
        message: AdminLogMessage('adminLogLoanItemUpdated', {
          'price': unitPrice.toStringAsFixed(2),
        }),
        referenceId: loanItemId,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Archives or restores a loan catalog item. An archived item is one that is
  /// not loan-eligible (is_loan_eligible = false): Issue New Loan's picker
  /// lists only eligible items, so it is no longer offered for a new loan.
  /// Only that flag changes. Existing loans that include the item, its price,
  /// notes and the inventory item behind it are untouched.
  Future<bool> setLoanItemArchived(String loanItemId, bool archived) async {
    try {
      await _client
          .from('loan_items_master')
          .update({'is_loan_eligible': !archived})
          .eq('id', loanItemId);
      AdminActivityRepository().log(
        module: 'loans',
        actionType: archived ? 'archived' : 'restored',
        message: AdminLogMessage(
          archived ? 'adminLogLoanItemArchived' : 'adminLogLoanItemRestored',
        ),
        referenceId: loanItemId,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  // ─── Loan requests (a Farmer asks; a Manager / Officer decides) ─────────────
  //
  // The rules live in the database (supabase_schema_farmer_loan_requests.sql):
  // review_loan_request() issues the loan through issue_loan() when approving, so
  // stock, the inventory log, the reference number and the Farmer's notice are the
  // same as for a loan issued by hand. Deciding is never queued offline.

  /// How many requests are waiting for a decision (the Loan dashboard's badge).
  /// A failed read returns 0 rather than a wrong number.
  Future<int> fetchPendingLoanRequestCount() async {
    try {
      return await _client
          .from('loan_requests')
          .count()
          .eq('status', 'pending');
    } catch (_) {
      return 0;
    }
  }

  /// Every request (newest first), or only those with [status], with the Farmer's
  /// name and phone, the stock on hand for each line, who decided, and the loan
  /// issued. Throws when the read fails, so the screen can say so instead of
  /// showing an empty list that looks like "no requests".
  Future<List<LoanRequestModel>> fetchLoanRequests({String? status}) async {
    var query = _client
        .from('loan_requests')
        .select('*, loan_request_items(*)');
    if (status != null) query = query.eq('status', status);
    final rows = await query.order('requested_at', ascending: false);
    if (rows.isEmpty) return [];

    final peopleIds = <String>{
      for (final r in rows) r['farmer_id'] as String,
      for (final r in rows)
        if (r['reviewed_by'] != null) r['reviewed_by'] as String,
    }.toList();
    final people = <String, ({String name, String? phone})>{};
    try {
      final infoRows = await chunkedIn(peopleIds, (slice) => _client.from('user_information').select('user_id, full_name, phone_number').inFilter('user_id', slice));
      for (final r in infoRows) {
        people[r['user_id'] as String] = (
          name: (r['full_name'] as String? ?? '').trim(),
          phone: (r['phone_number'] as String?)?.trim(),
        );
      }
    } catch (_) {}

    final loanIds = [
      for (final r in rows)
        if (r['loan_id'] != null) r['loan_id'] as String,
    ];
    final loanRefs = <String, String>{};
    if (loanIds.isNotEmpty) {
      try {
        final loanRows = await chunkedIn(loanIds, (slice) => _client.from('farmer_loans').select('id, reference_no').inFilter('id', slice));
        for (final l in loanRows) {
          loanRefs[l['id'] as String] = l['reference_no'] as String;
        }
      } catch (_) {}
    }

    // The stock on hand now, for the lines of requests still waiting.
    final stockIds = <String>{
      for (final r in rows)
        if (r['status'] == 'pending')
          for (final i in (r['loan_request_items'] as List? ?? const []))
            if ((i as Map)['inventory_item_id'] != null)
              i['inventory_item_id'] as String,
    }.toList();
    final stock = <String, double>{};
    if (stockIds.isNotEmpty) {
      try {
        final stockRows = await chunkedIn(stockIds, (slice) => _client.from('cooperative_inventory').select('id, quantity_on_hand').inFilter('id', slice));
        for (final s in stockRows) {
          stock[s['id'] as String] = (s['quantity_on_hand'] as num).toDouble();
        }
      } catch (_) {}
    }

    // Each waiting farmer's standing now: Capital Share and unpaid overdue loans.
    // A request with a line worth more than the Capital Share, from a farmer with
    // no Capital Share, or from a farmer with an overdue loan not paid in full,
    // cannot be approved (the database refuses it). The figures come from the
    // database function that also enforces the rule.
    final standingIds = <String>{
      for (final r in rows)
        if (r['status'] == 'pending') r['farmer_id'] as String,
    }.toList();
    final standings = <String, LoanCapitalStanding>{};
    await Future.wait([
      for (final id in standingIds)
        () async {
          try {
            final res =
                await _client.rpc(
                      'get_loan_capital_standing',
                      params: {'p_farmer_id': id},
                    )
                    as List;
            if (res.isNotEmpty) {
              standings[id] = LoanCapitalStanding.fromMap(
                Map<String, dynamic>.from(res.first as Map),
              );
            }
          } catch (_) {}
        }(),
    ]);

    return [
      for (final r in rows)
        _withStock(
          LoanRequestModel.fromStaffRow(
            r,
            farmerName: people[r['farmer_id']]?.name,
            farmerPhone: people[r['farmer_id']]?.phone,
            reviewerName: people[r['reviewed_by']]?.name,
            loanReference: loanRefs[r['loan_id']],
            farmerCapitalShare: standings[r['farmer_id']]?.maxItemValue,
            farmerOverdueBalance: standings[r['farmer_id']]?.overdueBalance,
          ),
          stock,
        ),
    ];
  }

  LoanRequestModel _withStock(LoanRequestModel r, Map<String, double> stock) {
    if (!r.isPending) return r;
    return LoanRequestModel(
      id: r.id,
      requestNo: r.requestNo,
      status: r.status,
      totalValue: r.totalValue,
      notes: r.notes,
      requestedAt: r.requestedAt,
      decidedAt: r.decidedAt,
      decisionNote: r.decisionNote,
      loanReference: r.loanReference,
      items: [for (final i in r.items) i.withStock(stock[i.inventoryItemId])],
      farmerId: r.farmerId,
      farmerName: r.farmerName,
      farmerPhone: r.farmerPhone,
      reviewerName: r.reviewerName,
      loanId: r.loanId,
      farmerCapitalShare: r.farmerCapitalShare,
      farmerOverdueBalance: r.farmerOverdueBalance,
    );
  }

  /// Approves a request: the loan is issued from its items with the monthly
  /// payment and first payment date given here. Throws the database's own message
  /// when it refuses (stock ran out, the farmer is not an active member, the
  /// request was already decided).
  Future<IssuedLoanResult> approveLoanRequest({
    required LoanRequestModel request,
    required double monthlyPayment,
    required DateTime nextPaymentDate,
    DateTime? issuedDate,
    String? note,
  }) async {
    await ServerOnly.ensureOnline();
    String dateOnly(DateTime d) => d.toIso8601String().split('T').first;
    final res = await _client.rpc(
      'review_loan_request',
      params: {
        'p_request_id': request.id,
        'p_decision': 'approve',
        'p_note': note,
        'p_monthly_payment': monthlyPayment,
        'p_next_payment_date': dateOnly(nextPaymentDate),
        'p_issued_date': issuedDate == null ? null : dateOnly(issuedDate),
      },
    );
    final row = (res as List).first as Map;
    AdminActivityRepository().log(
      module: 'loans',
      actionType: 'request_approved',
      message: AdminLogMessage('adminLogLoanRequestApproved', {
        'request': request.requestNo,
        'reference': row['out_reference_no'] as String? ?? '',
      }),
      referenceId: request.id,
    );
    return IssuedLoanResult(
      loanId: row['out_loan_id'] as String? ?? '',
      referenceNo: row['out_reference_no'] as String? ?? '',
    );
  }

  /// Disapproves a request. A reason is required (the Farmer is shown it).
  Future<void> disapproveLoanRequest({
    required LoanRequestModel request,
    required String reason,
  }) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'review_loan_request',
      params: {
        'p_request_id': request.id,
        'p_decision': 'disapprove',
        'p_note': reason,
      },
    );
    AdminActivityRepository().log(
      module: 'loans',
      actionType: 'request_disapproved',
      message: AdminLogMessage('adminLogLoanRequestDisapproved', {
        'request': request.requestNo,
      }),
      referenceId: request.id,
    );
  }

  // ─── Issue a new loan ───────────────────────────────────────────────────

  /// Inserts one farmer_loans row, then its farmer_loan_items rows.
  /// Two sequential inserts — same pattern already used by
  /// HarvestEntryRepository for harvest_records + inventory_batches.
  ///
  /// Always auto-generates the reference number (requires connectivity —
  /// only ever called while online, directly or from SyncService).
  ///
  /// Throws on failure — see class doc comment for why this method does
  /// not swallow errors like the read methods above.
  /// Atomic via issue_loan() — see supabase_schema_loan_atomic_operations
  /// .sql. Rejects the entire loan if any item lacks sufficient
  /// cooperative_inventory stock; the resulting exception's .message
  /// carries the specific item/quantity that failed, if you want to
  /// surface it beyond the current generic error snackbar in
  /// issue_new_loan_screen.dart.
  /// [idempotencyKey] should be non-null only for calls replayed from
  /// SyncService's offline queue (pass the queue entry's own key) — it
  /// lets issue_loan() detect and short-circuit a duplicate replay
  /// instead of issuing the same loan twice. Direct online calls should
  /// leave it null; there's no queue entry to replay there.
  Future<IssuedLoanResult> issueLoan({
    required String farmerId,
    required List<Map<String, dynamic>> items,
    required DateTime issuedDate,
    required double monthlyPayment,
    required DateTime nextPaymentDate,
    String? notes,
    String? idempotencyKey,
  }) async {
    await ServerOnly.ensureOnline();
    final rows =
        await _client.rpc(
              'issue_loan',
              params: {
                'p_farmer_id': farmerId,
                'p_items': items
                    .map(
                      (i) => {
                        'itemName': i['itemName'],
                        'inventoryItemId': i['inventoryItemId'],
                        'quantity': i['quantity'],
                        'unit': i['unit'],
                        'unitPrice': i['unitPrice'],
                        'lineTotal': i['lineTotal'],
                      },
                    )
                    .toList(),
                'p_issued_date': _dateOnly(issuedDate),
                'p_monthly_payment': monthlyPayment,
                'p_next_payment_date': _dateOnly(nextPaymentDate),
                'p_notes': notes,
                'p_recorded_by': _client.auth.currentUser?.id,
                'p_idempotency_key': idempotencyKey,
              },
            )
            as List;

    final row = rows.first as Map<String, dynamic>;
    AdminActivityRepository().log(
      module: 'loans',
      actionType: 'issued',
      message: AdminLogMessage('adminLogLoanIssued', {
        'monthly': monthlyPayment.toStringAsFixed(2),
      }),
      referenceId: row['loan_id'] as String,
    );
    return IssuedLoanResult(
      loanId: row['loan_id'] as String,
      referenceNo: row['reference_no'] as String,
    );
  }

  // ─── Record a payment ───────────────────────────────────────────────────

  /// Inserts a farmer_loan_payments row and updates the parent loan's
  /// amount_paid / status / next_payment_date.
  ///
  /// Re-reads the loan's CURRENT total_value/amount_paid immediately before
  /// updating, rather than trusting a value the caller captured earlier —
  /// this matters most for payments queued offline and synced later, where
  /// the on-screen numbers could be stale by the time this actually runs.
  ///
  /// If the payment brings amount_paid to or past total_value, the loan is
  /// marked 'paid'. Otherwise status is set to 'active' (clearing 'overdue'
  /// if it was set) and next_payment_date advances to the next BOD Saturday
  /// after the payment date.
  ///
  /// Throws on failure — see class doc comment.
  /// Atomic via record_loan_payment() — see supabase_schema_loan_atomic_
  /// operations.sql. next_payment_date's BOD-cadence math stays in Dart
  /// (BodSchedule.after()) rather than being duplicated in SQL; the RPC
  /// only decides whether to apply it, based on its own live balance read.
  /// [idempotencyKey] — same contract as issueLoan()'s: non-null only
  /// when replayed from SyncService's offline queue.
  Future<LoanPaymentResult> recordPayment({
    required String loanId,
    required double amount,
    required DateTime paymentDate,
    String? notes,
    String? idempotencyKey,
  }) async {
    final effectiveKey = idempotencyKey ?? _newIdempotencyKey();
    final owner = _client.auth.currentUser?.id;
    // Offline (Batch 6): the payment is kept on this device with its own
    // idempotency key and sent by Sync, which re-checks the balance on the
    // server. A replay from Sync always carries the key, so it goes straight
    // to the server and is never queued again.
    Future<LoanPaymentResult> queueLocally() async {
      if (owner == null ||
          HiveService.getUserId() != owner ||
          _client.auth.currentUser?.id != owner) {
        throw const OfflineActionBlocked();
      }
      await HiveService.savePendingLoanPayment({
        'loanId': loanId,
        'amount': amount,
        'paymentDate': paymentDate.toIso8601String(),
        'notes': notes,
        'idempotencyKey': effectiveKey,
      });
      return const LoanPaymentResult.savedOnDevice();
    }

    if (idempotencyKey == null &&
        !await ConnectivityService.instance.checkConnectivity()) {
      return queueLocally();
    }
    try {
      await ServerOnly.ensureOnline();
      final candidateNextPaymentDate = BodSchedule.after(paymentDate);

      final rows =
          await _client.rpc(
                'record_loan_payment',
                params: {
                  'p_loan_id': loanId,
                  'p_amount': amount,
                  'p_payment_date': _dateOnly(paymentDate),
                  'p_next_payment_date_if_active': _dateOnly(
                    candidateNextPaymentDate,
                  ),
                  'p_notes': notes,
                  'p_recorded_by': _client.auth.currentUser?.id,
                  'p_idempotency_key': effectiveKey,
                },
              )
              as List;

      final row = rows.first as Map<String, dynamic>;
      AdminActivityRepository().log(
        module: 'loans',
        actionType: 'payment_recorded',
        message: AdminLogMessage('adminLogLoanPaymentRecorded', {
          'amount': amount.toStringAsFixed(2),
        }),
        referenceId: loanId,
      );
      return LoanPaymentResult(
        isFullyPaid: row['is_fully_paid'] as bool,
        runningBalance: (row['running_balance'] as num).toDouble(),
      );
    } catch (error) {
      if (idempotencyKey == null &&
          (isOfflineConnectionFailure(error) || error is ServerOnlyException)) {
        return queueLocally();
      }
      rethrow;
    }
  }

  String _dateOnly(DateTime d) => d.toIso8601String().split('T').first;

  /// Random UUID-style key for one queued payment. A timestamp is not used
  /// because two payments saved in the same millisecond would share a key,
  /// and the server would then treat the second as a duplicate.
  String _newIdempotencyKey() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}'
        '-${h.substring(16, 20)}-${h.substring(20)}';
  }

  // ─── Loan Details ───────────────────────────────────────────────────────

  /// Full loan detail — items + full payment history + farmer identity.
  /// Online-only; there is no offline cache for this (unlike the roster /
  /// active-loan-list caches used by Issue Loan and Record Payment) since
  /// caching every loan's complete history "just in case" isn't worth the
  /// storage for a feature that isn't part of the BOD-meeting workflow.
  Future<dynamic> fetchLoanById(String loanId) async {
    try {
      final row = await _client
          .from('farmer_loans')
          .select(
            '*, farmer_loan_items(*), farmer_loan_payments(*), cooperative_programs(program_name)',
          )
          .eq('id', loanId)
          .maybeSingle();
      if (row == null) return null;

      final loan = LoanModel.fromMap(row);
      final farmerId = row['farmer_id'] as String;

      final infoRow = await _client
          .from('user_information')
          .select('full_name, profile_photo_url')
          .eq('user_id', farmerId)
          .maybeSingle();

      return AdminLoanDetail(
        loan: loan,
        farmerName:
            infoRow?['full_name'] as String? ?? currentL10n().dlUnknownFarmer,
        farmerPhotoUrl: infoRow?['profile_photo_url'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  /// Resolves admin display names for payment history's "By {name}" line.
  /// Same sibling-FK limitation as farmer info lookups — no direct
  /// embedding path from farmer_loan_payments.recorded_by to a name.
  Future<Map<String, String>> fetchAdminNames(List<String> adminIds) async {
    if (adminIds.isEmpty) return {};
    try {
      final rows = await chunkedIn(adminIds, (slice) => _client.from('user_information').select('user_id, full_name').inFilter('user_id', slice));
      return {
        for (final r in rows)
          r['user_id'] as String: r['full_name'] as String? ?? 'Manager',
      };
    } catch (_) {
      return {};
    }
  }

  /// Administratively settles a loan WITHOUT inserting a payment record —
  /// this represents a correction or approved write-off, not an actual
  /// cash payment, so it must not appear in the farmer's payment history
  /// as if money changed hands. The reason (if given) is appended to the
  /// loan's notes with a timestamp for audit purposes.
  ///
  /// Throws on failure — see class doc comment on write-method error handling.
  Future<void> markLoanAsPaid(String loanId, {String? reason}) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'mark_loan_as_paid',
      params: {
        'p_loan_id': loanId,
        if (reason != null && reason.trim().isNotEmpty)
          'p_reason': reason.trim(),
      },
    );

    AppEventService.instance.notify();
    AdminActivityRepository().log(
      module: 'loans',
      actionType: 'marked_paid',
      message: const AdminLogMessage('adminLogLoanMarkedPaid'),
      referenceId: loanId,
    );
  }

  // ─── Overdue reconciliation ─────────────────────────────────────────────

  /// App-side belt-and-suspenders call alongside the daily pg_cron job —
  /// ensures the dashboard never shows stale status if opened before that
  /// day's scheduled run has fired. Idempotent; safe to call on every load.
  /// Non-fatal on failure — the cron job remains the source of truth even
  /// if this particular call doesn't get through.
  Future<void> reconcileOverdueLoans() async {
    try {
      await _client.rpc('transition_overdue_loans');
    } catch (_) {}
  }
}

extension AdminLoanListFilter on List<AdminLoanSummary> {
  List<AdminLoanSummary> applySearch(String query) {
    if (query.isEmpty) return this;
    final q = query.toLowerCase();
    return where(
      (loan) =>
          loan.farmerName.toLowerCase().contains(q) ||
          loan.referenceNo.toLowerCase().contains(q),
    ).toList();
  }
}
