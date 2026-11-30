import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/utils/chunked_in.dart';
import '../../core/utils/fetch_all_rows.dart';
import '../services/offline_cache.dart';
import '../services/server_only.dart';
import 'admin_activity_repository.dart';
import 'crop_lookup.dart';
import 'shelf_life_repository.dart';
import '../models/admin_log_message.dart';
import '../models/listing_edit_request_model.dart';
import '../models/shelf_life_model.dart';
import '../../core/utils/app_utils.dart';
import '../../core/utils/quantity_utils.dart';

// ─── Admin Listing Model ──────────────────────────────────────────────────────
// Extends the farmer-side MarketplaceListingModel with admin-only fields.

class AdminListingModel {
  final String id;
  final String farmerId;
  final String farmerName;
  final String? farmerPhotoUrl;
  final String cropName;
  final String? variety;
  final double volumeKg;
  final double remainingKg;
  final double pricePerKg;

  /// The unit volumeKg, remainingKg and pricePerKg are measured in (copied
  /// from the batch by the database; the fields keep their old names).
  final String unit;
  final String
  status; // pending_review | approved | withdrawn | sold | rejected
  final String? adminNotes;
  final String? batchId;
  final double? batchAvailableKg; // from inventory_batches
  final double? marketRefPricePerKg; // from price_records
  final DateTime createdAt;
  final DateTime? updatedAt;
  final String? listingPhotoUrl;

  // Farmer context (from joined queries)
  final int farmerTotalSubmissions;
  final int farmerApprovedCount;
  final int farmerRejectedCount;
  final double farmerOutstandingLoan;

  // Canonical crop_master.crop_name, resolved via crop_id — see
  // AdminListingRepository's fetch methods. Falls back to cropName when
  // the crop_id didn't resolve (e.g. a very old row predating the
  // crop_id migration).
  final String? canonicalCropName;

  // marketplace_listings.crop_type: a market_types.code (Public or
  // Cooperative). Null only for a stale offline snapshot taken before this
  // was selected.
  final String? marketType;
  final String? description;
  final String? batchNumber;
  final double? harvestedQty;
  final DateTime? harvestDate;
  final String? cropCategory;

  /// Shelf life of the listing's harvest batch, and the listing's own
  /// shelf-life state (discounted / unavailable). Staff only.
  final BatchShelfLife? batchShelfLife;
  final ListingShelfLife? shelfLife;

  /// Set when this open listing's price is outside the crop's current
  /// Reference Price Range: the Farmer has been asked to update it.
  final ListingPriceRule? priceUpdateRule;
  bool get priceUpdateRequired => priceUpdateRule != null;

  /// Published, with quantity left, but past its shelf life and unconfirmed.
  bool get isShelfUnavailable =>
      status == 'approved' && remainingKg > 0 && (shelfLife?.unavailable ?? false);
  bool get isShelfDiscounted =>
      status == 'approved' &&
      remainingKg > 0 &&
      (shelfLife?.isDiscounted ?? false);
  bool get isShelfRotten => shelfLife?.isRotten ?? false;

  const AdminListingModel({
    required this.id,
    required this.farmerId,
    required this.farmerName,
    this.farmerPhotoUrl,
    required this.cropName,
    this.variety,
    required this.volumeKg,
    required this.remainingKg,
    required this.pricePerKg,
    this.unit = kDefaultUnit,
    required this.status,
    this.adminNotes,
    this.batchId,
    this.batchAvailableKg,
    this.marketRefPricePerKg,
    required this.createdAt,
    this.updatedAt,
    this.listingPhotoUrl,
    this.farmerTotalSubmissions = 0,
    this.farmerApprovedCount = 0,
    this.farmerRejectedCount = 0,
    this.farmerOutstandingLoan = 0,
    this.canonicalCropName,
    this.marketType,
    this.description,
    this.batchNumber,
    this.harvestedQty,
    this.harvestDate,
    this.cropCategory,
    this.batchShelfLife,
    this.shelfLife,
    this.priceUpdateRule,
  });

  // ── Computed helpers ──────────────────────────────────────────────────────

  bool get isPending => status == 'pending_review';
  bool get isApproved => status == 'approved';
  bool get isSold => status == 'sold';
  bool get isRejected => status == 'rejected';

  /// Nothing left to buy: stored as sold, or approved with 0 kg remaining.
  /// Same rule as MarketplaceListingModel.isSoldOut.
  bool get isSoldOut =>
      status == 'sold' || (status == 'approved' && remainingKg <= 0);

  /// Matches MarketplaceListingModel.displayName — crop + variety when present.
  String get displayName {
    final name = canonicalCropName ?? cropName;
    final v = variety?.trim();
    if (v == null || v.isEmpty) return name;
    if (name.toLowerCase().contains(v.toLowerCase())) return name;
    return '$name ($v)';
  }

  /// The admin query orders by created_at (no submitted_at column in the
  /// select). Exposing this as submittedAt keeps the screen compatible with
  /// the same pattern used on MarketplaceListingModel (submittedAt ?? createdAt).
  DateTime get submittedAt => createdAt;

  String get statusLabel {
    switch (status) {
      case 'pending_review':
        return 'Pending Approval';
      case 'approved':
        return isSoldOut ? 'Sold Out' : 'Available';
      case 'sold':
        return 'Sold Out';
      case 'rejected':
        return 'Disapproved';
      default:
        return status;
    }
  }

  double get totalValue => moneyOf(volumeKg, pricePerKg);

  /// Whether listing qty exceeds available batch stock
  bool get hasStockWarning =>
      batchAvailableKg != null && volumeKg > batchAvailableKg!;

  double get stockSurplus =>
      batchAvailableKg != null ? volumeKg - batchAvailableKg! : 0;

  /// Price vs market reference comparison
  double? get priceDiffVsMarket =>
      marketRefPricePerKg != null ? pricePerKg - marketRefPricePerKg! : null;

  double? get priceDiffPercent =>
      marketRefPricePerKg != null && marketRefPricePerKg! > 0
      ? ((pricePerKg - marketRefPricePerKg!) / marketRefPricePerKg!) * 100
      : null;

  bool get isPriceWithinMarketRange {
    final pct = priceDiffPercent;
    if (pct == null) return true; // no market ref — can't judge
    return pct.abs() <= 20.0; // within ±20% of DA market ref
  }

  int get farmerApprovalRate => farmerTotalSubmissions > 0
      ? ((farmerApprovedCount / farmerTotalSubmissions) * 100).round()
      : 0;

  String get submittedLabel {
    final diff = DateTime.now().difference(createdAt);
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays == 1) return 'Yesterday';
    return AppUtils.formatListingDate(createdAt);
  }

  factory AdminListingModel.fromMap(Map<String, dynamic> map) {
    return AdminListingModel(
      id: map['id'] as String,
      farmerId: map['farmer_id'] as String,
      farmerName: map['farmer_name'] as String? ?? 'Farmer',
      farmerPhotoUrl: map['farmer_photo_url'] as String?,
      cropName: map['crop_name'] as String,
      variety: map['variety'] as String?,
      volumeKg: (map['volume_kg'] as num).toDouble(),
      // remaining_kg is the single source of truth for buyer-order
      // availability (see supabase_schema_marketplace_order_reservation_fix.sql).
      // Falls back to volume_kg if not selected/backfilled yet.
      remainingKg:
          (map['remaining_kg'] as num?)?.toDouble() ??
          (map['volume_kg'] as num).toDouble(),
      pricePerKg: (map['price_per_kg'] as num).toDouble(),
      unit: unitOrDefault(map['unit'] as String?),
      status: map['status'] as String? ?? 'pending_review',
      adminNotes: map['admin_notes'] as String?,
      batchId: map['batch_id'] as String?,
      batchAvailableKg: map['batch_available_kg'] != null
          ? (map['batch_available_kg'] as num).toDouble()
          : null,
      marketRefPricePerKg: map['market_ref_price'] != null
          ? (map['market_ref_price'] as num).toDouble()
          : null,
      createdAt: DateTime.parse(map['created_at'] as String),
      updatedAt: map['updated_at'] != null
          ? DateTime.parse(map['updated_at'] as String)
          : null,
      listingPhotoUrl: map['listing_photo_url'] as String?,
      farmerTotalSubmissions: map['farmer_total_submissions'] as int? ?? 0,
      farmerApprovedCount: map['farmer_approved_count'] as int? ?? 0,
      farmerRejectedCount: map['farmer_rejected_count'] as int? ?? 0,
      farmerOutstandingLoan: (map['farmer_outstanding_loan'] as num? ?? 0)
          .toDouble(),
      canonicalCropName: map['canonical_crop_name'] as String?,
      marketType: map['crop_type'] as String?,
      description: map['description'] as String?,
      batchNumber: map['batch_number'] as String?,
      harvestedQty: map['harvested_qty'] != null
          ? (map['harvested_qty'] as num).toDouble()
          : null,
      harvestDate: map['harvest_date'] != null
          ? DateTime.tryParse(map['harvest_date'] as String)
          : null,
      cropCategory: map['crop_category'] as String?,
      batchShelfLife: BatchShelfLife.fromEmbed(map['batch_shelf_life']),
      shelfLife: ListingShelfLife.fromEmbed(map['listing_shelf_life']),
      priceUpdateRule: ListingPriceRule.fromMap(map['price_update_rule']),
    );
  }
}

// ─── Listing Summary Stats ────────────────────────────────────────────────────

class ListingSummaryStats {
  final int total;
  final int pending;
  final int approved;
  final int sold;
  final int rejected;

  const ListingSummaryStats({
    required this.total,
    required this.pending,
    required this.approved,
    required this.sold,
    required this.rejected,
  });

  static const empty = ListingSummaryStats(
    total: 0,
    pending: 0,
    approved: 0,
    sold: 0,
    rejected: 0,
  );

  /// Builds the figures from [{status, n}] count rows ('total' is the count of
  /// every non-withdrawn listing).
  factory ListingSummaryStats.fromCountRows(List<Map<String, dynamic>> rows) {
    int of(String status) => rows
        .where((r) => r['status'] == status)
        .fold<int>(0, (sum, r) => sum + ((r['n'] as num?)?.toInt() ?? 0));
    return ListingSummaryStats(
      total: of('total'),
      pending: of('pending_review'),
      approved: of('approved'),
      sold: of('sold'),
      rejected: of('rejected'),
    );
  }
}


// ─── Admin Listing Repository ─────────────────────────────────────────────────

class AdminListingRepository {
  final SupabaseClient _client = Supabase.instance.client;

  static const List<String> cropCategories = [
    'Grain',
    'Legume',
    'Root & Spice Crop',
    'Fruit',
    'Tree Crop',
    'Vegetable',
    'Other',
  ];

  // A batch's available_kg already has THIS listing's own reservation
  // subtracted out (applied atomically at creation by
  // _apply_batch_reservation) — so comparing volumeKg straight against
  // available_kg always looks like an over-commitment for the common case
  // of a listing that reserved its entire batch (available_kg lands on 0).
  // Adding the listing's own volume back reconstructs what was available
  // right before this reservation was made, which is what "does this
  // listing fit in its batch" actually needs to check — same reasoning as
  // create_listing_screen's effectiveMax for a resubmit ceiling. Only
  // withdrawn/rejected listings have released their reservation (see
  // withdrawListing/rejectListing), so skip the adjustment there.
  double? _adjustedBatchAvailable(
    double? rawAvailableKg,
    String status,
    double volumeKg,
  ) {
    if (rawAvailableKg == null) return null;
    if (status == 'withdrawn' || status == 'rejected') return rawAvailableKg;
    return rawAvailableKg + volumeKg;
  }

  Future<List<String>> fetchCropsByCategory({String? category}) async {
    try {
      var query = _client
          .from('crop_master')
          .select('crop_name');
      if (category != null) {
        query = query.eq('category', category);
      }
      final rows = await query.order('crop_name');
      return rows.map((r) => r['crop_name'] as String).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<AdminListingModel>> fetchPendingListings() async {
    return _fetchListings(statusFilter: 'pending_review');
  }

  Future<List<AdminListingModel>> fetchAllListings({
    String? statusFilter,
    String? searchQuery,
    String? cropFilter,
    String? categoryFilter,
  }) async {
    return _fetchListings(
      statusFilter: statusFilter,
      searchQuery: searchQuery,
      cropFilter: cropFilter,
      categoryFilter: categoryFilter,
    );
  }

  /// Listing Approvals browses the Manager's approval *outcomes* (pending,
  /// approved, disapproved), not just the open queue. A sold listing was
  /// approved, so it is included and counts as Approved; withdrawn listings
  /// (a Farmer housekeeping action nobody decided on) are not.
  Future<List<AdminListingModel>> fetchReviewListings({
    String?
    statusFilter, // null = pending_review + approved + rejected + withdrawn combined
    String? searchQuery,
    String? cropFilter,
    String? categoryFilter,
  }) async {
    if (statusFilter != null) {
      return _fetchListings(
        statusFilter: statusFilter,
        searchQuery: searchQuery,
        cropFilter: cropFilter,
        categoryFilter: categoryFilter,
      );
    }
    final all = await _fetchListings(
      searchQuery: searchQuery,
      cropFilter: cropFilter,
      categoryFilter: categoryFilter,
      includeWithdrawn: true,
    );
    return all
        .where(
          (l) =>
              l.isPending ||
              l.isApproved ||
              l.isSold ||
              l.isRejected ||
              l.status == 'withdrawn',
        )
        .toList();
  }

  Future<List<AdminListingModel>> _fetchListings({
    String? statusFilter,
    String? searchQuery,
    String? cropFilter,
    String? categoryFilter,
    int? limit,
    bool includeWithdrawn = false,
  }) async {
    try {
      // The merged listing maps are cached (the search text is applied after the
      // read, so it is not part of the key). Models are built after the cache.
      final enriched = await OfflineCache.load(
        screen:
            'listings_${statusFilter ?? (includeWithdrawn ? 'all_withdrawn' : 'all')}_${cropFilter ?? 'all'}_'
            '${categoryFilter ?? 'all'}_${limit ?? 'all'}',
        fetch: () async {
          var query = _client
              .from('marketplace_listings')
              .select(
                'id, farmer_id, crop_name, crop_id, variety, volume_kg, remaining_kg, price_per_kg, unit, '
                'description, status, admin_notes, inventory_batch_id, photo_url, created_at, updated_at, crop_type',
              );

          if (statusFilter != null) {
            query = query.eq('status', statusFilter);
          } else if (!includeWithdrawn) {
            query = query.neq('status', 'withdrawn');
          }
          if (cropFilter != null) {
            // Crops now comes from a crop_master-backed picker rather than
            // free-text search, so exact match is correct — .ilike substring
            // matching was only ever a workaround for a text field with no picker.
            query = query.eq('crop_name', cropFilter);
          }
          if (categoryFilter != null) {
            final namesInCategory = await fetchCropsByCategory(
              category: categoryFilter,
            );
            if (namesInCategory.isEmpty) return <Map<String, dynamic>>[];
            query = query.inFilter('crop_name', namesInCategory);
          }

          final rows = limit != null
              ? await query.order('created_at', ascending: false).limit(limit)
              // No limit asked for: read every page, not just the first 1,000 (fetch_all_rows.dart).
              : await fetchAllRows(
                  (from, to) => query
                      .order('created_at', ascending: false)
                      .order('id')
                      .range(from, to),
                );

          if (rows.isEmpty) return <Map<String, dynamic>>[];

          final farmerIds = rows
              .map((r) => r['farmer_id'] as String)
              .toSet()
              .toList();
          final batchIds = rows
              .where((r) => r['inventory_batch_id'] != null)
              .map((r) => r['inventory_batch_id'] as String)
              .toSet()
              .toList();
          final cropNames = rows
              .map((r) => r['crop_name'] as String)
              .toSet()
              .toList();
          final cropIds = rows
              .map((r) => r['crop_id'] as String?)
              .whereType<String>()
              .toSet()
              .toList();
          final canonicalCropNames = await fetchCropNameMap(_client, cropIds);
          // Shelf life of each listing's harvest batch, and whether the listing
          // was discounted or made unavailable for it (staff may read both).
          final batchShelf = await _shelfRows(
            'batch_shelf_life',
            'batch_id',
            batchIds,
          );
          final listingShelf = await _shelfRows(
            'listing_shelf_life',
            'listing_id',
            rows.map((r) => r['id'] as String).toList(),
          );
          // Open listings whose price is outside a changed Reference Price Range.
          final priceUpdates = await ShelfLifeRepository()
              .fetchPriceUpdateRequired();

          final infoRows = await chunkedIn(farmerIds, (slice) => _client.from('user_information').select('user_id, full_name, profile_photo_url').inFilter('user_id', slice));
          final infoMap = {for (final r in infoRows) r['user_id'] as String: r};

          final batchMap = <String, double>{};
          final batchMetaMap = <String, Map<String, dynamic>>{};
          if (batchIds.isNotEmpty) {
            final batchRows = await chunkedIn(
              batchIds,
              (slice) => _client
                  .from('inventory_batches')
                  .select(
                    'id, available_kg, batch_number, harvest_records(quantity_kg, harvest_date)',
                  )
                  .inFilter('id', slice),
            );
            for (final r in batchRows) {
              final id = r['id'] as String;
              batchMap[id] = (r['available_kg'] as num).toDouble();
              final hr = r['harvest_records'];
              final hrMap = hr is List
                  ? (hr.isNotEmpty ? hr.first as Map<String, dynamic>? : null)
                  : (hr as Map<String, dynamic>?);
              batchMetaMap[id] = {
                'batch_number': r['batch_number'],
                'quantity_kg': hrMap?['quantity_kg'],
                'harvest_date': hrMap?['harvest_date'],
              };
            }
          }

          final rosterCategoryMap = <String, String>{};
          try {
            final rosterRows = await chunkedIn(
              farmerIds,
              (slice) => _client
                  .from('farmer_crops')
                  .select('farmer_id, crop_name, category')
                  .inFilter('farmer_id', slice),
            );
            for (final r in rosterRows) {
              final fId = r['farmer_id'] as String?;
              final cName = (r['crop_name'] as String?)?.trim().toLowerCase();
              final cat = (r['category'] as String?)?.trim();
              if (fId != null && cName != null && cat != null && cat.isNotEmpty) {
                rosterCategoryMap['$fId|$cName'] = cat;
              }
            }
          } catch (_) {}

          final priceMap = <String, double>{};
          final priceUnitMap = <String, String>{};
          try {
            final nowUtc = DateTime.now().toUtc().toIso8601String();
            final priceRows = await _client
                .from('price_records')
                .select('crop_name, price, unit')
                .inFilter('crop_name', cropNames)
                .lte('recorded_at', nowUtc)
                .order('recorded_at', ascending: false);
            for (final r in priceRows) {
              final cn = r['crop_name'] as String;
              if (!priceMap.containsKey(cn)) {
                priceMap[cn] = (r['price'] as num).toDouble();
                priceUnitMap[cn] = unitOrDefault(r['unit'] as String?);
              }
            }
          } catch (_) {}

          final historyRows = await chunkedIn(farmerIds, (slice) => _client.from('marketplace_listings').select('farmer_id, status').inFilter('farmer_id', slice));
          final historyMap = <String, Map<String, int>>{};
          for (final r in historyRows) {
            final fid = r['farmer_id'] as String;
            final stat = r['status'] as String;
            historyMap.putIfAbsent(
              fid,
              () => {'total': 0, 'approved': 0, 'rejected': 0},
            );
            historyMap[fid]!['total'] = (historyMap[fid]!['total'] ?? 0) + 1;
            // A sold listing was approved, so it counts as approved.
            if (stat == 'approved' || stat == 'sold') {
              historyMap[fid]!['approved'] =
                  (historyMap[fid]!['approved'] ?? 0) + 1;
            }
            if (stat == 'rejected') {
              historyMap[fid]!['rejected'] =
                  (historyMap[fid]!['rejected'] ?? 0) + 1;
            }
          }

          final loanMap = <String, double>{};
          try {
            final loanRows = await chunkedIn(
              farmerIds,
              (slice) => _client
                  .from('farmer_loans')
                  .select('farmer_id, total_value, amount_paid')
                  .inFilter('farmer_id', slice)
                  .neq('status', 'paid'),
            );
            for (final r in loanRows) {
              final fid = r['farmer_id'] as String;
              final rem =
                  ((r['total_value'] as num).toDouble() -
                          (r['amount_paid'] as num? ?? 0).toDouble())
                      .clamp(0.0, double.infinity);
              loanMap[fid] = (loanMap[fid] ?? 0) + rem;
            }
          } catch (_) {}

          return rows.map<Map<String, dynamic>>((r) {
            final fid = r['farmer_id'] as String;
            final info = infoMap[fid] ?? {};
            final batchId = r['inventory_batch_id'] as String?;
            final history = historyMap[fid] ?? {};
            final cn = r['crop_name'] as String;
            final cropId = r['crop_id'] as String?;
            final volumeKg = (r['volume_kg'] as num).toDouble();

            return {
              ...r,
              'farmer_name': info['full_name'] as String? ?? 'Farmer',
              'farmer_photo_url': info['profile_photo_url'] as String?,
              'listing_photo_url': r['photo_url'],
              'batch_id': r['inventory_batch_id'],
              'batch_number': batchMetaMap[batchId ?? '']?['batch_number'],
              'harvested_qty': batchMetaMap[batchId ?? '']?['quantity_kg'],
              'harvest_date': batchMetaMap[batchId ?? '']?['harvest_date'],
              'crop_category': rosterCategoryMap['$fid|${cn.trim().toLowerCase()}'],
              'batch_shelf_life': batchId != null ? batchShelf[batchId] : null,
              'listing_shelf_life': listingShelf[r['id']],
              'price_update_rule': priceUpdates[r['id']],
              'batch_available_kg': _adjustedBatchAvailable(
                batchId != null ? batchMap[batchId] : null,
                r['status'] as String? ?? 'pending_review',
                volumeKg,
              ),
              // A reference price is only comparable when it is quoted in the
              // same unit as the listing (a price per kg says nothing about a
              // price per sack), so it is left out otherwise.
              'market_ref_price':
                  unitOrDefault(priceUnitMap[cn]).toLowerCase() ==
                      unitOrDefault(r['unit'] as String?).toLowerCase()
                  ? priceMap[cn]
                  : null,
              'canonical_crop_name': cropId != null
                  ? canonicalCropNames[cropId]
                  : null,
              'farmer_total_submissions': history['total'] ?? 0,
              'farmer_approved_count': history['approved'] ?? 0,
              'farmer_rejected_count': history['rejected'] ?? 0,
              'farmer_outstanding_loan': loanMap[fid] ?? 0.0,
            };
          }).toList();
        },
      );

      var result = enriched.map((m) => AdminListingModel.fromMap(m)).toList();

      if (searchQuery != null && searchQuery.isNotEmpty) {
        final q = searchQuery.toLowerCase();
        result = result
            .where(
              (l) =>
                  l.cropName.toLowerCase().contains(q) ||
                  l.farmerName.toLowerCase().contains(q) ||
                  (l.variety?.toLowerCase().contains(q) ?? false),
            )
            .toList();
      }

      return result;
    } catch (_) {
      return [];
    }
  }

  /// The Marketplace Overview's listing figures. Each is an exact count taken by
  /// the database, never "rows we happened to download": a plain select returns
  /// at most 1000 rows, which would silently cap every total. Withdrawn listings
  /// (a Farmer housekeeping action) are not counted, so All Listings equals the
  /// "All" chip of the All Listings screen.
  /// Rows of a shelf-life table keyed by [keyColumn], for [ids]. Empty when the
  /// table cannot be read (for example before the shelf-life SQL is applied),
  /// so the listings still load without shelf-life data.
  Future<Map<String, Map<String, dynamic>>> _shelfRows(
    String table,
    String keyColumn,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return {};
    try {
      // Sliced: with hundreds of listings one request address is too long (see chunked_in.dart).
      final rows = await chunkedIn(
        ids,
        (slice) => _client.from(table).select().inFilter(keyColumn, slice),
      );
      return {
        for (final r in rows)
          r[keyColumn] as String: Map<String, dynamic>.from(r),
      };
    } catch (_) {
      return {};
    }
  }

  Future<ListingSummaryStats> fetchSummaryStats() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'listing_status_counts',
        fetch: () async {
          Future<int> n([String? status]) {
            var q = _client.from('marketplace_listings').count().neq('status', 'withdrawn');
            if (status != null) q = q.eq('status', status);
            return q;
          }

          Future<int> countAvailable() async {
            final approvedRows = await _client
                .from('marketplace_listings')
                .select('id, listing_shelf_life(unavailable, rotten_at)')
                .eq('status', 'approved')
                .gt('remaining_kg', 0);
            var available = 0;
            for (final row in approvedRows) {
              final sl = row['listing_shelf_life'];
              Map<String, dynamic>? slMap;
              if (sl is List && sl.isNotEmpty) {
                slMap = sl.first as Map<String, dynamic>?;
              } else if (sl is Map<String, dynamic>) {
                slMap = sl;
              }
              final isUnavail = slMap?['unavailable'] == true;
              final isRotten = slMap?['rotten_at'] != null;
              if (!isUnavail && !isRotten) available++;
            }
            return available;
          }

          final results = await Future.wait([
            countAvailable(),
            n('pending_review'),
            n('approved'),
            n('sold'),
            n('rejected'),
            countPendingEditRequests(),
          ]);
          return [
            {'status': 'total', 'n': results[0]},
            // Waiting on a decision: new listings and Farmer edit requests.
            {'status': 'pending_review', 'n': results[1] + results[5]},
            {'status': 'approved', 'n': results[2]},
            {'status': 'sold', 'n': results[3]},
            {'status': 'rejected', 'n': results[4]},
          ];
        },
      );
      return ListingSummaryStats.fromCountRows(rows);
    } catch (_) {
      return ListingSummaryStats.empty;
    }
  }

  Future<List<String>> fetchActiveCropNames() async {
    try {
      final rows = await _client
          .from('crop_master')
          .select('crop_name')
          .eq('is_active', true)
          .order('crop_name');
      return rows.map((r) => r['crop_name'] as String).toList();
    } catch (_) {
      return [];
    }
  }

  // ─── Listing edit requests (Farmer changes to a published listing) ─────────

  static const _editRequestSelect =
      '*, marketplace_listings(crop_name, variety, volume_kg, remaining_kg, '
      'price_per_kg, description, photo_url, status, inventory_batch_id)';

  /// Every edit request, newest first, with the listing as it is now, the
  /// farmer's name and (for a decided one) the reviewer's name.
  Future<List<ListingEditRequest>> fetchEditRequests() async {
    try {
      final rows = await _client
          .from('listing_edit_requests')
          .select(_editRequestSelect)
          .order('created_at', ascending: false)
          .limit(300);
      return await _enrichEditRequests(List<Map<String, dynamic>>.from(rows));
    } catch (_) {
      return [];
    }
  }

  /// Edited listings waiting for a decision, counted by the database. A failed read is an
  /// error (the caller keeps the figure it already has), never a silent 0.
  Future<int> fetchPendingEditCount() =>
      _client.from('listing_edit_requests').count().eq('status', 'pending');

  Future<ListingEditRequest?> fetchEditRequestById(String requestId) async {
    try {
      final row = await _client
          .from('listing_edit_requests')
          .select(_editRequestSelect)
          .eq('id', requestId)
          .maybeSingle();
      if (row == null) return null;
      final list = await _enrichEditRequests([Map<String, dynamic>.from(row)]);
      return list.isEmpty ? null : list.first;
    } catch (_) {
      return null;
    }
  }

  Future<List<ListingEditRequest>> _enrichEditRequests(
    List<Map<String, dynamic>> rows,
  ) async {
    if (rows.isEmpty) return [];
    final people = <String>{
      for (final r in rows) r['farmer_id'] as String,
      for (final r in rows)
        if (r['reviewed_by'] != null) r['reviewed_by'] as String,
    }.toList();
    final names = <String, String>{};
    try {
      final info = await chunkedIn(people, (slice) => _client.from('user_information').select('user_id, full_name').inFilter('user_id', slice));
      for (final i in info) {
        names[i['user_id'] as String] = (i['full_name'] as String? ?? '').trim();
      }
    } catch (_) {}

    // Free quantity on the batch, only for the requests still waiting.
    final batchIds = <String>{
      for (final r in rows)
        if (r['status'] == 'pending' &&
            (r['marketplace_listings'] as Map?)?['inventory_batch_id'] != null)
          (r['marketplace_listings'] as Map)['inventory_batch_id'] as String,
    }.toList();
    final available = <String, double>{};
    if (batchIds.isNotEmpty) {
      try {
        final b = await chunkedIn(batchIds, (slice) => _client.from('inventory_batches').select('id, available_kg').inFilter('id', slice));
        for (final x in b) {
          available[x['id'] as String] = (x['available_kg'] as num).toDouble();
        }
      } catch (_) {}
    }

    return [
      for (final r in rows)
        () {
          final l = Map<String, dynamic>.from(
            (r['marketplace_listings'] as Map?) ?? const {},
          );
          return ListingEditRequest.fromMap(
            r,
            extra: {
              'farmer_name': names[r['farmer_id']] ?? 'Farmer',
              'reviewer_name': r['reviewed_by'] == null ? null : names[r['reviewed_by']],
              'crop_name': l['crop_name'],
              'variety': l['variety'],
              'current_quantity': l['volume_kg'],
              'current_remaining': l['remaining_kg'],
              'current_price': l['price_per_kg'],
              'current_description': l['description'],
              'current_photo_url': l['photo_url'],
              'listing_status': l['status'],
              'batch_available': l['inventory_batch_id'] == null
                  ? null
                  : available[l['inventory_batch_id']],
            },
          );
        }(),
    ];
  }

  /// How many edit requests are waiting for a decision.
  Future<int> countPendingEditRequests() async {
    try {
      return await _client
          .from('listing_edit_requests')
          .count()
          .eq('status', 'pending');
    } catch (_) {
      return 0;
    }
  }

  Future<void> approveEditRequest(String requestId) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'approve_listing_edit',
      params: {'p_request_id': requestId},
    );
    logStaffAction(
      'listings',
      'edit_approved',
      'adminLogListingEditApproved',
      referenceId: requestId,
    );
  }

  Future<void> rejectEditRequest({
    required String requestId,
    required String reason,
  }) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'reject_listing_edit',
      params: {'p_request_id': requestId, 'p_reason': reason.trim()},
    );
    logStaffAction(
      'listings',
      'edit_rejected',
      'adminLogListingEditRejected',
      referenceId: requestId,
    );
  }

  Future<void> approveListing(String listingId) async {
    await ServerOnly.ensureOnline();
    await _client.rpc('approve_listing', params: {'p_listing_id': listingId});
    AdminActivityRepository().log(
      module: 'listings',
      actionType: 'approved',
      message: const AdminLogMessage('adminLogListingApproved'),
      referenceId: listingId,
    );
  }

  Future<AdminListingModel?> fetchListingById(String listingId) async {
    try {
      final row = await _client
          .from('marketplace_listings')
          .select(
            'id, farmer_id, crop_name, variety, volume_kg, remaining_kg, price_per_kg, unit, '
            'status, admin_notes, inventory_batch_id, photo_url, created_at, updated_at, crop_type',
          )
          .eq('id', listingId)
          .maybeSingle();

      if (row == null) return null;

      final farmerId = row['farmer_id'] as String;
      final cn = row['crop_name'] as String;
      final batchId = row['inventory_batch_id'] as String?;

      String farmerName = 'Farmer';
      String? farmerPhoto;
      try {
        final info = await _client
            .from('user_information')
            .select('full_name, profile_photo_url')
            .eq('user_id', farmerId)
            .maybeSingle();
        farmerName = info?['full_name'] as String? ?? 'Farmer';
        farmerPhoto = info?['profile_photo_url'] as String?;
      } catch (_) {}

      double? batchAvailableKg;
      if (batchId != null) {
        try {
          final batch = await _client
              .from('inventory_batches')
              .select('available_kg')
              .eq('id', batchId)
              .maybeSingle();
          final rawAvailableKg = batch?['available_kg'] != null
              ? (batch!['available_kg'] as num).toDouble()
              : null;
          batchAvailableKg = _adjustedBatchAvailable(
            rawAvailableKg,
            row['status'] as String? ?? 'pending_review',
            (row['volume_kg'] as num).toDouble(),
          );
        } catch (_) {}
      }

      double? marketRefPrice;
      try {
        final priceRow = await _client
            .from('price_records')
            .select('price, unit')
            .ilike('crop_name', cn)
            .order('recorded_at', ascending: false)
            .limit(1)
            .maybeSingle();
        // Only comparable when quoted in the listing's own unit.
        final sameUnit =
            unitOrDefault(priceRow?['unit'] as String?).toLowerCase() ==
            unitOrDefault(row['unit'] as String?).toLowerCase();
        marketRefPrice = (sameUnit && priceRow?['price'] != null)
            ? (priceRow!['price'] as num).toDouble()
            : null;
      } catch (_) {}

      int totalSubs = 0, approved = 0, rejected = 0;
      try {
        final histRows = await _client
            .from('marketplace_listings')
            .select('status')
            .eq('farmer_id', farmerId);
        totalSubs = histRows.length;
        for (final r in histRows) {
          // A sold listing was approved, so it counts as approved.
          if (r['status'] == 'approved' || r['status'] == 'sold') approved++;
          if (r['status'] == 'rejected') rejected++;
        }
      } catch (_) {}

      double outstandingLoan = 0;
      try {
        final loanRows = await _client
            .from('farmer_loans')
            .select('total_value, amount_paid')
            .eq('farmer_id', farmerId)
            .neq('status', 'paid');
        for (final r in loanRows) {
          outstandingLoan +=
              ((r['total_value'] as num).toDouble() -
                      (r['amount_paid'] as num? ?? 0).toDouble())
                  .clamp(0.0, double.infinity);
        }
      } catch (_) {}

      return AdminListingModel.fromMap({
        ...row,
        'farmer_name': farmerName,
        'farmer_photo_url': farmerPhoto,
        'listing_photo_url': row['photo_url'],
        'batch_id': row['inventory_batch_id'],
        'batch_shelf_life': batchId == null
            ? null
            : (await _shelfRows('batch_shelf_life', 'batch_id', [
                batchId,
              ]))[batchId],
        'listing_shelf_life': (await _shelfRows(
          'listing_shelf_life',
          'listing_id',
          [listingId],
        ))[listingId],
        'price_update_rule':
            (await ShelfLifeRepository().fetchPriceUpdateRequired())[listingId],
        'batch_available_kg': batchAvailableKg,
        'market_ref_price': marketRefPrice,
        'farmer_total_submissions': totalSubs,
        'farmer_approved_count': approved,
        'farmer_rejected_count': rejected,
        'farmer_outstanding_loan': outstandingLoan,
      });
    } catch (_) {
      return null;
    }
  }

  /// Rejecting a listing is terminal — no resubmission is coming — so the
  /// stock reserved at listing-creation time (via
  /// create_listing_with_reservation → _apply_batch_reservation) must be
  /// released back to the farmer's available pool. That release, the admin
  /// authorization check, and the farmer notification all now live inside
  /// the reject_listing RPC (see
  /// supabase_schema_listing_rejection_release.sql) rather than being done
  /// piecemeal from the client, so this can no longer silently leave stock
  /// locked behind a dead listing.
  Future<void> rejectListing({
    required String listingId,
    required String reason,
  }) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'reject_listing',
      params: {'p_listing_id': listingId, 'p_reason': reason.trim()},
    );
    AdminActivityRepository().log(
      module: 'listings',
      actionType: 'rejected',
      message: const AdminLogMessage('adminLogListingRejected'),
      referenceId: listingId,
    );
  }
}
