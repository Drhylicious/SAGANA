import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/utils/chunked_in.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../models/buyer_order_model.dart';
import '../models/buyer_activity_model.dart';
import '../../core/l10n/app_localizations.dart';
import '../services/app_settings_service.dart';
import '../services/offline_cache.dart';
import '../services/server_only.dart';

/// Localized labels for activity entries. Repositories have no BuildContext,
/// so they resolve the user's current locale directly.
AppLocalizations get _l =>
    lookupAppLocalizations(AppSettingsService.instance.locale);

/// Buyer-scoped access to the orders table.
///
/// Buyers have no UPDATE policy on `orders` under RLS — only SELECT (own)
/// and INSERT (own). setFulfillment() below is the one exception, and it
/// stays consistent with that RLS scope: it goes through the guarded
/// set_order_fulfillment() RPC (SECURITY DEFINER, same pattern as
/// place_order), never a raw .update() — the RLS gap is real (buyers have
/// no UPDATE policy at all), but the RPC's own ownership/status checks are
/// the actual enforcement, not RLS.
class BuyerOrderRepository {
  final SupabaseClient _client = Supabase.instance.client;
  String get _userId => _client.auth.currentUser!.id;

  // ─── List — lightweight, no batch/harvest/category join ───────────────────

  Future<List<BuyerOrderModel>> fetchMyOrders() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'orders',
        fetch: _fetchMyOrderRows,
      );
      return rows.map((r) => BuyerOrderModel.fromMap(r)).toList();
    } catch (e) {
      debugPrint('BuyerOrderRepository.fetchMyOrders failed: $e');
      return [];
    }
  }

  /// Order rows with their listing's name, variety and photo merged in, in
  /// the shape BuyerOrderModel.fromMap() reads. This is what gets cached.
  Future<List<Map<String, dynamic>>> _fetchMyOrderRows() async {
    final orders = await _client
        .from('orders')
        .select(
          'id, order_number, listing_id, quantity_kg, price_per_kg, unit, total_price, '
          'status, notes, created_at, updated_at, fulfillment_method, payment_status',
        )
        .eq('buyer_id', _userId)
        .order('created_at', ascending: false);

    if (orders.isEmpty) return [];

    final listingIds = orders
        .map((o) => o['listing_id'] as String)
        .toSet()
        .toList();
    final listingMap = <String, Map<String, dynamic>>{};
    try {
      // my_order_listings: only the listings THIS buyer has ordered, whatever
      // market they are in (see supabase_schema_market_rules_by_data.sql).
      // marketplace_listings itself hides farmer-only markets from buyers, so
      // an old order on one would otherwise lose its crop name and photo.
      final listings = await chunkedIn(listingIds, (slice) => _client.from('my_order_listings').select('id, crop_name, variety, photo_url').inFilter('id', slice));
      for (final l in listings) {
        listingMap[l['id'] as String] = l;
      }
    } catch (e) {
      debugPrint(
        'BuyerOrderRepository.fetchMyOrders: listing lookup '
        'failed ($e) — crop name/photo will be missing',
      );
    }

    return orders.map((o) {
      final listing = listingMap[o['listing_id']];
      return <String, dynamic>{
        ...o,
        'crop_name': listing?['crop_name'],
        'variety': listing?['variety'],
        'photo_url': listing?['photo_url'],
      };
    }).toList();
  }

  // ─── Order numbers for freshly placed orders ───────────────────────────────
  //
  // place_order() returns only ids; the order number is issued by the database
  // as the order is saved. The checkout result screens use this to show the
  // real number. An order with no number (or a failed lookup) is simply left
  // out, and the screen falls back to the order's older reference.

  Future<Map<String, String>> fetchOrderNumbers(List<String> orderIds) async {
    if (orderIds.isEmpty) return {};
    try {
      final rows = await chunkedIn(orderIds, (slice) => _client.from('orders').select('id, order_number').inFilter('id', slice));
      return {
        for (final r in rows)
          if (r['order_number'] != null) r['id'] as String: r['order_number'] as String,
      };
    } catch (_) {
      return {};
    }
  }

  // ─── Single order, full detail ─────────────────────────────────────────────

  Future<BuyerOrderModel?> fetchOrderById(String orderId) async {
    try {
      final orderRows = await OfflineCache.load(
        screen: 'buyer_order_$orderId',
        fetch: () => _client
            .from('orders')
            .select(
              'id, order_number, listing_id, quantity_kg, price_per_kg, unit, total_price, '
              'status, notes, created_at, updated_at, '
              'fulfillment_method, delivery_address, delivery_latitude, '
              'delivery_longitude, delivery_contact_number, delivery_notes, '
              'delivery_recipient_name, delivery_label, ready_at, out_for_delivery_at, '
              'delivered_at, delivery_photo_url, delivery_evidence_note, payment_status, '
              'amount_collected, delivery_fee_collected, paid_at, completion_method, checkout_group_id',
            )
            .eq('id', orderId)
            .eq('buyer_id', _userId)
            .limit(1),
      );
      final order = orderRows.isEmpty ? null : orderRows.first;

      if (order == null) return null;

      final listingId = order['listing_id'] as String;
      String cropName = 'Produce';
      String? variety,
          photoUrl,
          batchId,
          batchNumber,
          category,
          marketType,
          description;
      DateTime? harvestDate;

      try {
        final listingRows = await OfflineCache.load(
          screen: 'buyer_order_listing_$listingId',
          fetch: () => _client
              .from('my_order_listings')
              .select(
                'crop_name, variety, photo_url, description, inventory_batch_id',
              )
              .eq('id', listingId)
              .limit(1),
        );
        final listing = listingRows.isEmpty ? null : listingRows.first;

        cropName = listing?['crop_name'] as String? ?? 'Produce';
        variety = listing?['variety'] as String?;
        photoUrl = listing?['photo_url'] as String?;
        description = listing?['description'] as String?;
        batchId = listing?['inventory_batch_id'] as String?;

        try {
          final crop = await _client
              .from('crop_master')
              .select('category')
              .ilike('crop_name', cropName)
              .maybeSingle();
          category = crop?['category'] as String?;
        } catch (e) {
          debugPrint(
            'BuyerOrderRepository.fetchOrderById: category lookup failed ($e)',
          );
        }

        if (batchId != null) {
          try {
            final batch = await _client
                .from('inventory_batches')
                .select('batch_number, harvest_record_id, crop_type')
                .eq('id', batchId)
                .maybeSingle();
            batchNumber = batch?['batch_number'] as String?;
            marketType = batch?['crop_type'] as String?;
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
              'BuyerOrderRepository.fetchOrderById: batch/harvest lookup failed ($e)',
            );
          }
        }
      } catch (e) {
        debugPrint(
          'BuyerOrderRepository.fetchOrderById: listing lookup failed ($e)',
        );
      }

      return BuyerOrderModel.fromMap({
        ...order,
        'crop_name': cropName,
        'variety': variety,
        'photo_url': photoUrl,
        'batch_number': batchNumber,
        'harvest_date': harvestDate?.toIso8601String(),
        'category': category,
        'market_type': marketType,
        'description': description,
      });
    } catch (e) {
      debugPrint('BuyerOrderRepository.fetchOrderById failed: $e');
      return null;
    }
  }

  // ─── Cancel (pending orders only) ─────────────────────────────────────────
  // cancel_my_order() re-checks ownership and 'pending' status on the server,
  // so the UI only decides whether to offer the action.

  Future<void> cancelMyOrder(String orderId, {String? reason}) async {
    await ServerOnly.ensureOnline();
    await _client.rpc(
      'cancel_my_order',
      params: {'p_order_id': orderId, 'p_reason': reason},
    );
  }

  // ─── Confirm receipt (approved orders only) ───────────────────────────────
  // The consumer (Buyer or Farmer) who placed the order confirms they have it.
  // That, and only that, completes the order: the database records the sale and
  // moves the kg from reserved to sold. confirm_order_received() re-checks the
  // owner and the 'approved' status and refuses a second confirmation.

  Future<void> confirmReceived(String orderId) async {
    await ServerOnly.ensureOnline();
    await _client.rpc('confirm_order_received', params: {'p_order_id': orderId});
  }

  // setFulfillment() removed (Checkout + My Addresses, Phase 6c) — fulfillment
  // is now captured once, atomically with order creation via place_order(),
  // not via a separate post-approval RPC call. set_order_fulfillment() itself
  // is left in the database, unmodified and unreachable, per that phase's plan.

  // ─── Recent Activity (order-derived entries) ───────────────────────────────
  // Derived at read time from `orders` directly — same convention as
  // Farmer's DashboardRepository.fetchActivity(). No new table: orders
  // already carries created_at/updated_at/status, everything needed. One
  // entry per order, reflecting its current state — mirrors how Farmer's
  // own "Orders" activity category behaves (current state, not a full
  // per-transition history), not a new pattern invented for Buyer.
  Future<List<BuyerActivityItem>> fetchOrderActivity({int limit = 50}) async {
    try {
      final rows = await _client
          .from('orders')
          .select(
            'id, total_price, status, created_at, updated_at, fulfillment_method, '
            'cancelled_by, received_at, received_by, '
            'marketplace_listings(crop_name, photo_url)',
          )
          .eq('buyer_id', _userId)
          .order('created_at', ascending: false)
          .limit(limit);

      // Recent Activity records only what the Buyer did: placing the order,
      // cancelling it while pending, and confirming they received it. Approval,
      // ready, delivery and payment are the cooperative's actions and belong to
      // Notifications, so they are not shown here.
      final mine = _userId;
      final extras = <BuyerActivityItem>[];
      for (final r in rows) {
        final listing = r['marketplace_listings'] as Map?;
        final cropName = listing?['crop_name'] as String? ?? 'Produce';
        final photoUrl = listing?['photo_url'] as String?;
        final total = '₱${(r['total_price'] as num).toStringAsFixed(2)}';
        if (r['status'] == 'cancelled' && r['cancelled_by'] == 'buyer') {
          extras.add(
            BuyerActivityItem(
              id: r['id'] as String,
              type: BuyerActivityType.order,
              title: _l.buyerActivityOrderCancelled,
              subtitle: cropName,
              valueLabel: total,
              statusLabel: _l.buyerActivityStatusCancelled,
              timestamp: DateTime.parse(r['updated_at'] as String).toLocal(),
              orderStatus: 'cancelled',
              imageUrl: photoUrl,
            ),
          );
        }
        if (r['received_at'] != null && r['received_by'] == mine) {
          extras.add(
            BuyerActivityItem(
              id: r['id'] as String,
              type: BuyerActivityType.order,
              title: _l.buyerActivityOrderCompleted,
              subtitle: cropName,
              valueLabel: total,
              statusLabel: _l.buyerOrderDetailStepCompleted,
              timestamp: DateTime.parse(r['received_at'] as String).toLocal(),
              orderStatus: 'completed',
              imageUrl: photoUrl,
            ),
          );
        }
      }
      final placed = rows.map((r) {
        final listing = r['marketplace_listings'] as Map?;
        final cropName = listing?['crop_name'] as String? ?? 'Produce';
        final photoUrl = listing?['photo_url'] as String?;
        // Folds "used Pickup/Delivery" into the order-placed entry's
        // subtitle rather than logging it as a separate activity item —
        // it's a property of the order, not a distinct event.
        final fulfillmentMethod = r['fulfillment_method'] as String?;
        final fulfillmentLabel = switch (fulfillmentMethod) {
          'delivery' => _l.checkoutFulfillmentDelivery,
          'pickup' => _l.checkoutFulfillmentPickup,
          _ => null,
        };
        // Every entry here is a placement, so orderStatus is fixed to 'pending'
        // (the placed state) for the consumers that localize from it.
        return BuyerActivityItem(
          id: r['id'] as String,
          type: BuyerActivityType.order,
          title: _l.activityOrderPlaced,
          subtitle: fulfillmentLabel != null
              ? '$cropName · $fulfillmentLabel'
              : cropName,
          valueLabel: '₱${(r['total_price'] as num).toStringAsFixed(2)}',
          statusLabel: _l.activityPlaced,
          timestamp: DateTime.parse(r['created_at'] as String).toLocal(),
          orderStatus: 'pending',
          imageUrl: photoUrl,
        );
      }).toList();
      final all = [...placed, ...extras]
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      return all;
    } catch (e) {
      debugPrint('BuyerOrderRepository.fetchOrderActivity failed: $e');
      return [];
    }
  }

  // Preview-only variant for the Account screen's inline section — small
  // limit per call site, matching Farmer's fetchActivity()'s own
  // per-category-limit pattern rather than slicing the full list.
  Future<List<BuyerActivityItem>> fetchRecentOrderActivity({int limit = 3}) =>
      fetchOrderActivity(limit: limit);
}
