import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/utils/chunked_in.dart';
import '../../core/utils/fetch_all_rows.dart';
import '../services/guest_mode_service.dart';
import '../services/market_types_service.dart';
import '../services/offline_cache.dart';
import '../services/server_only.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../models/buyer_listing_model.dart';
import '../models/price_record_model.dart';
import 'price_management_repository.dart';
import '../services/auth_service.dart';
import '../../core/utils/quantity_utils.dart';
import 'crop_lookup.dart';

/// Read-only, buyer-scoped access to the marketplace. Only ever returns
/// approved listings — buyers have no reason to see, and RLS gives them
/// no ability to see, pending/rejected listings.
/// Deliberately its own repository rather than reusing AdminListingRepository,
/// matching the codebase's existing precedent of one repository per role
/// against the same table (listing_repository.dart for farmer-own-listings
/// vs admin_listing_repository.dart for admin-all-listings already does this).
class BuyerMarketplaceRepository {
  final SupabaseClient _client = Supabase.instance.client;
  final PriceManagementRepository _priceRepo = PriceManagementRepository();

  // Which market's price to prefer, read from market_types: a market Buyers
  // can see (the Public Market price, which is what a buyer should expect to
  // pay) first, then the rest in their table order. A farmer-only market's
  // price (SP3's farmgate procurement rate, not a consumer price) is only a
  // last-resort fallback, and only for accounts that can read it at all.
  List<String> get _priceTypePriority {
    final types = [...MarketTypes.instance.activeTypes];
    types.sort((a, b) {
      if (a.buyerVisible != b.buyerVisible) return a.buyerVisible ? -1 : 1;
      return a.sortOrder.compareTo(b.sortOrder);
    });
    return types.map((t) => t.code).toList();
  }
  Map<String, double> _resolvePriceMap(List<PriceRecordModel> prices) {
    final byCrop = <String, Map<String, double>>{};
    for (final p in prices) {
      final key = p.cropName.toLowerCase();
      (byCrop[key] ??= {})[p.priceType] = p.price;
    }

    final resolved = <String, double>{};
    for (final entry in byCrop.entries) {
      final byType = entry.value;
      for (final type in _priceTypePriority) {
        if (byType.containsKey(type)) {
          resolved[entry.key] = byType[type]!;
          break;
        }
      }
      resolved[entry.key] ??= byType.values.first;
    }
    return resolved;
  }

  // ─── Shared price-map fetch (Phase 5, item 1) ──────────────────────────────
  // The only enrichment step that was byte-for-byte identical in both
  // fetchApprovedListings() and fetchListingById() — same bulk fetch, same
  // resolution logic, same try/catch, regardless of whether the caller
  // needs prices for many listings or just one (fetchLatestPricePerCrop()
  // already returns every crop's prices in one call either way, so there's
  // no bulk-vs-single shape difference here, unlike batch/category below).
  Future<Map<String, double>> _fetchPriceMap() async {
    try {
      return _resolvePriceMap(await _priceRepo.fetchLatestPricePerCrop());
    } catch (e) {
      debugPrint(
        'BuyerMarketplaceRepository: price lookup failed ($e) — '
        'market_ref_price will be missing',
      );
      return {};
    }
  }

  // ─── Sales figures per listing ──────────────────────────────────────────────
  // Quantity sold and number of different buyers (completed orders only), from
  // the marketplace_listing_units_sold view. Returns listing id -> {sold_kg,
  // buyers}; a listing with no completed order has no entry.
  //
  // The `buyers` column comes from supabase_schema_marketplace_listing_buyers.sql.
  // Until that script is run the first query is refused, so the lookup retries
  // without it: the sold quantity must keep showing and the buyer count simply
  // reads 0. Never throws, so a sales-figure problem cannot empty the browse list.
  Future<Map<String, Map<String, dynamic>>> _fetchSoldStats(
    List<String> listingIds,
  ) async {
    if (listingIds.isEmpty) return {};
    Future<Map<String, Map<String, dynamic>>> load(String columns) async {
      final rows = await chunkedIn(listingIds, (slice) => _client.from('marketplace_listing_units_sold').select(columns).inFilter('listing_id', slice));
      return {
        for (final s in rows)
          s['listing_id'] as String: Map<String, dynamic>.from(s),
      };
    }

    try {
      return await load('listing_id, sold_kg, buyers');
    } catch (_) {
      try {
        return await load('listing_id, sold_kg');
      } catch (e) {
        debugPrint(
          'BuyerMarketplaceRepository: sales lookup failed ($e) — '
          'sold_kg and buyers will default to 0',
        );
        return {};
      }
    }
  }

  // offset added for real pagination (Buyer review finding 2.2) — previously
  // `limit` alone could only ever return the first N rows; there was no way
  // to fetch page 2+. `.range()` supports both in one call and is fully
  // backward compatible: existing callers passing only `limit` still get
  // rows 0..limit-1, identical to before, since offset defaults to 0.
  /// OfflineCache key for one approved-listings page (matches the key written by
  /// fetchApprovedListings), for the marketplace notice.
  static String listingsCacheScreen({int? limit, int offset = 0}) =>
      'buyer_listings_${limit ?? 'all'}_$offset';

  // ─── Guest (signed-out) reads ──────────────────────────────────────────────
  // A guest has no session, so the tables above are unreadable to them by
  // design. These go through the public_* functions (supabase_schema_guest_
  // public_access.sql), which return only what a Buyer may already see, with
  // no farmer identity. Prices come from the same public function, resolved
  // with the same Buyer-first priority as the signed-in path.
  Future<Set<String>> _fetchUnavailableIds() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'buyer_unavailable_listing_ids',
        fetch: () async {
          final res = await _client.rpc('get_unavailable_listing_ids');
          if (res is List) {
            return [
              for (final e in res) <String, dynamic>{'id': e.toString()},
            ];
          }
          return <Map<String, dynamic>>[];
        },
      );
      return rows
          .map((r) => r['id'] as String?)
          .whereType<String>()
          .toSet();
    } catch (_) {
      return {};
    }
  }

  Future<List<BuyerListingModel>> _fetchGuestListings({
    int? limit,
    int offset = 0,
    String? listingId,
    required String cacheKey,
  }) async {
    final rows = await OfflineCache.load(
      screen: cacheKey,
      fetch: () async {
        final res = await _client.rpc(
          'public_marketplace_listings',
          params: {
            'p_limit': limit,
            'p_offset': offset,
            'p_listing_id': listingId,
          },
        );
        return List<Map<String, dynamic>>.from(
          (res as List).map((e) => Map<String, dynamic>.from(e as Map)),
        );
      },
    );
    if (rows.isEmpty) return [];
    final results = await Future.wait([
      _fetchPriceMap(),
      _fetchUnavailableIds(),
    ]);
    final priceMap = results[0] as Map<String, double>;
    final unavailableIds = results[1] as Set<String>;
    return rows.map((r) {
      final id = r['id'] as String;
      return BuyerListingModel.fromMap({
        ...r,
        'market_ref_price': priceMap[(r['crop_name'] as String).toLowerCase()],
        'is_unavailable': unavailableIds.contains(id),
      });
    }).toList();
  }

  Future<List<BuyerListingModel>> fetchApprovedListings({
    int? limit,
    int offset = 0,
  }) async {
    if (GuestModeService.active) {
      try {
        return await _fetchGuestListings(
          limit: limit,
          offset: offset,
          cacheKey: 'guest_listings_${limit ?? 'all'}_$offset',
        );
      } catch (e) {
        debugPrint('BuyerMarketplaceRepository guest listings failed: $e');
        return [];
      }
    }
    try {
      final query = _client
          .from('marketplace_listings')
          .select(
            'id, crop_name, crop_id, variety, volume_kg, remaining_kg, price_per_kg, unit, '
            'inventory_batch_id, photo_url, created_at, farmer_id, crop_type',
          )
          .eq('status', 'approved');

      final ordered = query.order('created_at', ascending: false);
      final loaded = await OfflineCache.load(
        screen: 'buyer_listings_${limit ?? 'all'}_$offset',
        fetch: () async => limit != null
            ? await ordered.range(offset, offset + limit - 1)
            // No limit asked for: every page, not just the first 1,000 (fetch_all_rows.dart).
            : await fetchAllRows(
                (from, to) => query
                    .order('created_at', ascending: false)
                    .order('id')
                    .range(from, to),
              ),
      );

      // A saved snapshot may predate the current market rules (a crop moved to
      // a farmer-only market, or this account's access changed). Rows served
      // from the cache are re-checked here; live rows are already filtered by
      // the database.
      final cacheKey = listingsCacheScreen(limit: limit, offset: offset);
      final rows = OfflineCache.servedFromCache(cacheKey)
          ? loaded
                .where((r) => MarketTypes.instance.visibleToCurrentUser(r['crop_type'] as String?))
                .toList()
          : loaded;
      if (rows.isEmpty) return [];

      final batchIds = rows
          .where((r) => r['inventory_batch_id'] != null)
          .map((r) => r['inventory_batch_id'] as String)
          .toSet()
          .toList();

      final batchMap = <String, Map<String, dynamic>>{};
      if (batchIds.isNotEmpty) {
        try {
          final batchRows = await chunkedIn(batchIds, (slice) => _client.from('inventory_batches').select('id, available_kg, status, crop_type').inFilter('id', slice));
          for (final b in batchRows) {
            batchMap[b['id'] as String] = b;
          }
        } catch (e) {
          debugPrint(
            'BuyerMarketplaceRepository.fetchApprovedListings: '
            'batch lookup failed ($e) — available_kg will be missing',
          );
        }
      }

      // ── Category lookup (crop_master) ─────────────────────────────────────
      final categoryMap = <String, String>{};
      try {
        final cropRows = await _client
            .from('crop_master')
            .select('crop_name, category');
        for (final c in cropRows) {
          categoryMap[(c['crop_name'] as String).toLowerCase()] =
              c['category'] as String;
        }
      } catch (e) {
        debugPrint(
          'BuyerMarketplaceRepository.fetchApprovedListings: '
          'category lookup failed ($e) — categories will be missing',
        );
      }

      // ── Canonical crop names (Phase D — merges historical name variants,
      // e.g. "Rice (Palay)" vs "Palay", under one display name) ───────────
      final cropIds = rows
          .map((r) => r['crop_id'] as String?)
          .whereType<String>()
          .toSet()
          .toList();
      final canonicalCropNames = await fetchCropNameMap(_client, cropIds);

      // ── Market reference prices (reused read-only, zero new code) ────────
      final priceMap = await _fetchPriceMap();

      // ── Units sold (Buyer Browse-tab rework, Phase 3) — own try/catch so
      // a missing/broken view degrades to 0 rather than failing the whole
      // listings fetch (this method's outer catch returns [] on any
      // uncaught exception).
      final soldStats = await _fetchSoldStats(
        rows.map((r) => r['id'] as String).toList(),
      );
      final unavailableIds = await _fetchUnavailableIds();

      return rows.map((r) {
        final batchId = r['inventory_batch_id'] as String?;
        final batch = batchId != null ? batchMap[batchId] : null;
        final cropNameLower = (r['crop_name'] as String).toLowerCase();
        final cropId = r['crop_id'] as String?;
        final id = r['id'] as String;

        return BuyerListingModel.fromMap({
          ...r,
          'category': categoryMap[cropNameLower],
          'available_kg': batch?['available_kg'],
          // marketplace_listings.crop_type is the persisted, authoritative
          // value (set by the trigger in
          // supabase_schema_harvest_market_type_persistence.sql at
          // creation time) — the batch's own crop_type is only a fallback
          // for the rare pre-migration row that predates that column, or
          // a listing whose inventory_batch_id is null. Reading only the
          // batch value (as this used to) showed "Not yet assigned" for
          // any listing without a linked batch, even though the listing
          // itself already had a correct crop_type.
          'market_type': r['crop_type'] ?? batch?['crop_type'],
          'market_ref_price': priceMap[cropNameLower],
          'canonical_crop_name': cropId != null
              ? canonicalCropNames[cropId]
              : null,
          'sold_kg': soldStats[id]?['sold_kg'],
          'buyers': soldStats[id]?['buyers'],
          'is_unavailable': unavailableIds.contains(id),
        });
      }).toList();
    } catch (e) {
      debugPrint('BuyerMarketplaceRepository.fetchApprovedListings failed: $e');
      return [];
    }
  }

  // ─── Single listing, full detail (batch number + harvest date included) ───

  Future<BuyerListingModel?> fetchListingById(String listingId) async {
    if (GuestModeService.active) {
      try {
        final list = await _fetchGuestListings(
          listingId: listingId,
          cacheKey: 'guest_listing_$listingId',
        );
        return list.isEmpty ? null : list.first;
      } catch (e) {
        debugPrint('BuyerMarketplaceRepository guest listing failed: $e');
        return null;
      }
    }
    try {
      final rowRows = await OfflineCache.load(
        screen: 'buyer_listing_$listingId',
        fetch: () => _client
            .from('marketplace_listings')
            .select(
              'id, crop_name, variety, volume_kg, remaining_kg, price_per_kg, unit, '
              'inventory_batch_id, photo_url, description, created_at, farmer_id, crop_type',
            )
            .eq('id', listingId)
            .eq('status', 'approved')
            .limit(1),
      );
      final row = rowRows.isEmpty ? null : rowRows.first;

      // A snapshot saved before this account's market access changed (or before
      // the crop moved to a farmer-only market) must not open for a Buyer.
      if (row != null &&
          OfflineCache.servedFromCache('buyer_listing_$listingId') &&
          !MarketTypes.instance.visibleToCurrentUser(row['crop_type'] as String?)) {
        return null;
      }

      if (row == null) return null;

      final batchId = row['inventory_batch_id'] as String?;

      Map<String, dynamic>? batch;
      DateTime? harvestDate;
      if (batchId != null) {
        try {
          batch = await _client
              .from('inventory_batches')
              .select(
                'available_kg, status, batch_number, harvest_record_id, crop_type',
              )
              .eq('id', batchId)
              .maybeSingle();

          final harvestRecordId = batch?['harvest_record_id'] as String?;
          if (harvestRecordId != null) {
            final hr = await _client
                .from('harvest_records')
                .select('harvest_date')
                .eq('id', harvestRecordId)
                .maybeSingle();
            if (hr?['harvest_date'] != null) {
              harvestDate = DateTime.parse(hr!['harvest_date'] as String);
            }
          }
        } catch (e) {
          debugPrint(
            'BuyerMarketplaceRepository.fetchListingById: '
            'batch/harvest lookup failed ($e)',
          );
        }
      }

      String? category;
      try {
        final crop = await _client
            .from('crop_master')
            .select('category')
            .ilike('crop_name', row['crop_name'] as String)
            .maybeSingle();
        category = crop?['category'] as String?;
      } catch (e) {
        debugPrint(
          'BuyerMarketplaceRepository.fetchListingById: '
          'category lookup failed ($e)',
        );
      }

      final priceMap = await _fetchPriceMap();
      final marketRefPrice =
          priceMap[(row['crop_name'] as String).toLowerCase()];

      final soldStats = (await _fetchSoldStats([listingId]))[listingId];
      final unavailableIds = await _fetchUnavailableIds();

      return BuyerListingModel.fromMap({
        ...row,
        'category': category,
        'available_kg': batch?['available_kg'],
        'batch_number': batch?['batch_number'],
        'harvest_date': harvestDate?.toIso8601String(),
        // Same fix as fetchApprovedListings() — prefer the listing's own
        // persisted crop_type over the batch join.
        'market_type': row['crop_type'] ?? batch?['crop_type'],
        'market_ref_price': marketRefPrice,
        'sold_kg': soldStats?['sold_kg'],
        'buyers': soldStats?['buyers'],
        'is_unavailable': unavailableIds.contains(listingId),
      });
    } catch (e) {
      debugPrint('BuyerMarketplaceRepository.fetchListingById failed: $e');
      return null;
    }
  }

  // ─── Related listings ("More from SP3" strip) ──────────────────────────────

  Future<List<BuyerListingModel>> fetchRelatedListings({
    required String excludeListingId,
    int limit = 6,
  }) async {
    final all = await fetchApprovedListings();
    return all.where((l) => l.id != excludeListingId).take(limit).toList();
  }

  // ─── Crop names currently listed (for the Prices tab cross-reference) ─────

  Future<Set<String>> fetchListedCropNames() async {
    if (GuestModeService.active) {
      try {
        final res = await _client.rpc('public_listed_crop_names');
        return (res as List).map((e) => (e as String).toLowerCase()).toSet();
      } catch (e) {
        debugPrint('BuyerMarketplaceRepository guest crop names failed: $e');
        return {};
      }
    }
    try {
      final rows = await _client
          .from('marketplace_listings')
          .select('crop_name')
          .eq('status', 'approved');
      return rows.map((r) => (r['crop_name'] as String).toLowerCase()).toSet();
    } catch (e) {
      debugPrint('BuyerMarketplaceRepository.fetchListedCropNames failed: $e');
      return {};
    }
  }

  // ─── Bulk stock revalidation (for pre-checkout refresh) ───────────────────
  // Buyer review finding 2.4: cart quantities are bounded by a snapshot of
  // remaining_kg taken at add-to-cart time, which can go stale by checkout.
  // place_order()'s own server-side FOR UPDATE check is the actual
  // authority and already prevents any overselling — this method doesn't
  // change that. It exists so a future UI step (not part of this phase) can
  // show the buyer an accurate "still available" number before they commit,
  // in one query instead of one round-trip per cart item.
  /// Returns `null` when the live stock lookup fails (offline/network error) so
  /// the caller never mistakes a failed query for sold-out items.
  Future<Map<String, double>?> fetchCurrentRemainingKg(
    List<String> listingIds,
  ) async {
    if (listingIds.isEmpty) return {};
    try {
      final rows = await chunkedIn(listingIds, (slice) => _client.from('marketplace_listings').select('id, remaining_kg').inFilter('id', slice));
      return {
        for (final r in rows)
          r['id'] as String: (r['remaining_kg'] as num).toDouble(),
      };
    } catch (e) {
      debugPrint(
        'BuyerMarketplaceRepository.fetchCurrentRemainingKg failed: $e',
      );
      return null;
    }
  }

  /// The live rows behind a set of cart lines, keyed by listing id, as this
  /// account can read them. A listing the database hides from this account
  /// (a farmer-only market, for a Buyer) or that was removed simply has no row.
  /// Returns null when the lookup itself failed (offline or a server error):
  /// the caller must then not treat missing rows as "unavailable".
  Future<Map<String, Map<String, dynamic>>?> fetchCartListingRows(
    List<String> listingIds,
  ) async {
    if (listingIds.isEmpty) return {};
    try {
      final rows = await chunkedIn(
        listingIds,
        (slice) => _client
            .from('marketplace_listings')
            .select('id, status, remaining_kg, price_per_kg, crop_type, farmer_id')
            .inFilter('id', slice),
      );
      final unavailableIds = await _fetchUnavailableIds();
      return {
        for (final r in rows)
          r['id'] as String: {
            ...r,
            'is_unavailable': unavailableIds.contains(r['id'] as String),
          },
      };
    } catch (e) {
      debugPrint('BuyerMarketplaceRepository.fetchCartListingRows failed: $e');
      return null;
    }
  }

  // ─── Place order — calls the atomic RPC, does NOT swallow errors ──────────
  // Financial write: must throw on failure so the UI can show the real
  // reason (e.g. insufficient stock), same convention as every other
  // money-touching write in this codebase.

  // fulfillmentMethod/delivery* — Checkout + My Addresses (Phase 5):
  // place_order() now accepts fulfillment atomically with order creation
  // (supabase_schema_checkout_fulfillment.sql). Defaults to 'pickup'/null
  // so any caller not yet updated to pass these (none remain after Phase
  // 6, but this keeps the signature itself backward compatible) behaves
  // exactly as before.
  Future<String> placeOrder({
    required String listingId,
    required double quantityKg,
    String fulfillmentMethod = 'pickup',
    String? deliveryAddress,
    double? deliveryLatitude,
    double? deliveryLongitude,
    String? deliveryContactNumber,
    String? deliveryNotes,
    String? deliveryRecipientName,
    String? deliveryLabel,
    // A retry of the same checkout line sends the same request id, and the database then returns
    // the order it already made instead of placing a second one.
    String? requestId,
    // The delivery group of this checkout (one delivery fee for the whole delivery). Needed once
    // the cooperative has switched the delivery rules on.
    String? groupId,
  }) async {
    await ServerOnly.ensureOnline();
    await AuthService.requireActiveMembership();
    final result = await _client.rpc(
      'place_order',
      params: {
        'p_listing_id': listingId,
        // Rounded to the 2 decimals the database stores (a cart total built
        // from 0.1 + 0.2 must not travel as 0.30000000000000004).
        'p_quantity_kg': roundQuantity(quantityKg),
        'p_fulfillment_method': fulfillmentMethod,
        'p_delivery_address': deliveryAddress,
        'p_delivery_latitude': deliveryLatitude,
        'p_delivery_longitude': deliveryLongitude,
        'p_delivery_contact_number': deliveryContactNumber,
        'p_delivery_notes': deliveryNotes,
        'p_delivery_recipient_name': deliveryRecipientName,
        'p_delivery_label': deliveryLabel,
        if (requestId != null) 'p_request_id': requestId,
        if (groupId != null) 'p_group_id': groupId,
      },
    );
    return result as String;
  }
}
