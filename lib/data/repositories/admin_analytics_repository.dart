import '../../core/l10n/localized_labels.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/offline_cache.dart';
import '../services/server_only.dart';
import '../models/admin_analytics_model.dart';
import '../models/admin_loan_model.dart';
import 'farmer_lookup.dart';
import 'paged_query.dart';

/// Repository for Analytics Dashboard's genuinely-new pieces only —
/// member participation tiers and the "Send Reminder" action. Everything
/// else the dashboard shows (price snapshot, planting forecasts, top
/// harvested crops, loan health) comes directly from AnalyticsRepository
/// and AdminLoanRepository, both already built — no duplication here.
class AdminAnalyticsRepository {
  final SupabaseClient _client = Supabase.instance.client;

  /// Categorizes every registered farmer into harvested / listed-only /
  /// inactive within [since] (null = all time).
  Future<MemberParticipationSummary> fetchMemberParticipation({
    DateTime? since,
    DateTime? until,
  }) async {
    try {
      // Active members only, as in Member Contribution Report: draft, rejected and
      // suspended accounts never became real members and must not inflate the
      // Inactive tier.
      final activeRoleRows = await OfflineCache.load(
        screen: 'admin_participation_active_roles',
        fetch: () => _client
            .from('user_roles')
            .select('user_id')
            .eq('role', 'farmer')
            .eq('status', 'active'),
      );
      final activeIds = activeRoleRows
          .map((r) => r['user_id'] as String)
          .toList();
      if (activeIds.isEmpty) return MemberParticipationSummary.empty();

      final rosterRows = await OfflineCache.load(
        screen: 'admin_participation_roster',
        fetch: () async {
          final out = <Map<String, dynamic>>[];
          for (var i = 0; i < activeIds.length; i += 100) {
            final chunk = activeIds.sublist(i, (i + 100).clamp(0, activeIds.length));
            final rows = await _client
                .from('farmer_profiles')
                .select('user_id')
                .inFilter('user_id', chunk);
            out.addAll(List<Map<String, dynamic>>.from(rows));
          }
          return out;
        },
      );
      final farmerIds = rosterRows.map((r) => r['user_id'] as String).toList();
      if (farmerIds.isEmpty) return MemberParticipationSummary.empty();

      var harvestQuery = _client
          .from('harvest_records')
          .select('farmer_id')
          .eq('source_type', 'self');
      if (since != null) {
        harvestQuery = harvestQuery.gte('harvest_date', _dateOnly(since));
      }
      if (until != null) {
        harvestQuery = harvestQuery.lte('harvest_date', _dateOnly(until));
      }
      final harvestRows = await OfflineCache.load(
        screen:
            'admin_participation_harvest_${since?.toIso8601String() ?? 'any'}_${until?.toIso8601String() ?? 'now'}',
        fetch: () => fetchAllPages(harvestQuery),
      );
      final harvestedIds = harvestRows
          .map((r) => r['farmer_id'] as String)
          .toSet();

      var listingQuery = _client
          .from('marketplace_listings')
          .select('farmer_id');
      if (since != null) {
        listingQuery = listingQuery.gte(
          'submitted_at',
          since.toUtc().toIso8601String(),
        );
      }
      if (until != null) {
        listingQuery = listingQuery.lte(
          'submitted_at',
          until.toUtc().toIso8601String(),
        );
      }
      final listingRows = await OfflineCache.load(
        screen:
            'admin_participation_listings_${since?.toIso8601String() ?? 'any'}_${until?.toIso8601String() ?? 'now'}',
        fetch: () => fetchAllPages(listingQuery),
      );

      var coopSalesQuery = _client
          .from('member_sales_transactions')
          .select('farmer_id');
      if (since != null) {
        coopSalesQuery = coopSalesQuery.gte('sale_date', _dateOnly(since));
      }
      if (until != null) {
        coopSalesQuery = coopSalesQuery.lte('sale_date', _dateOnly(until));
      }
      final coopSalesRows = await OfflineCache.load(
        screen:
            'admin_participation_coopsales_${since?.toIso8601String() ?? 'any'}_${until?.toIso8601String() ?? 'now'}',
        fetch: () => fetchAllPages(coopSalesQuery),
      );
      final listedIds = {
        ...listingRows.map((r) => r['farmer_id'] as String),
        ...coopSalesRows.map((r) => r['farmer_id'] as String),
      };

      final tiers = classifyParticipation(
        memberIds: farmerIds,
        harvestedIds: harvestedIds,
        listedIds: listedIds,
      );
      final inactiveIds = tiers.inactive;

      final farmerInfo = await fetchFarmerInfoMap(_client, inactiveIds);
      final inactiveFarmers =
          inactiveIds
              .map(
                (id) => FarmerPickerResult(
                  id: id,
                  fullName:
                      farmerInfo[id]?.fullName ?? currentL10n().dlUnknownFarmer,
                ),
              )
              .toList()
            ..sort((a, b) => a.fullName.compareTo(b.fullName));

      return MemberParticipationSummary(
        activeHarvestedCount: tiers.harvested.length,
        activeListedCount: tiers.listedOnly.length,
        inactiveCount: inactiveIds.length,
        totalMembers: farmerIds.length,
        inactiveFarmers: inactiveFarmers,
      );
    } catch (_) {
      return MemberParticipationSummary.empty();
    }
  }

  /// Inserts a notifications row directly for each recipient — no
  /// broadcast_logs entry, no recipient_type inference. Deliberately
  /// simpler than NotificationBroadcastScreen's flow, since the recipient
  /// list here is already a computed, ad-hoc set (inactive members) rather
  /// than one of that screen's defined categories.
  ///
  /// Uses a valid notifications.type value that matches the schema CHECK
  /// constraint: ('order','listing','loan','price','sync','system').
  ///
  /// Throws on failure — same reasoning as AdminLoanRepository's write
  /// methods: silently swallowing a failed reminder send would mean the
  /// admin believes reminders went out when they didn't.
  Future<void> sendReminders({
    required List<String> farmerIds,
    required String title,
    required String body,
  }) async {
    if (farmerIds.isEmpty) return;
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'send_inactivity_reminders',
      params: {
        'p_farmer_ids': farmerIds,
        'p_title': title.trim(),
        'p_body': body.trim(),
      },
    );
  }

  String _dateOnly(DateTime d) => d.toIso8601String().split('T').first;
}
