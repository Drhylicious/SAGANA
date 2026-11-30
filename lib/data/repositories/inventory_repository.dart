import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/utils/quantity_utils.dart';
import '../models/inventory_batch_model.dart';
import '../models/shelf_life_model.dart';
import '../services/app_event_service.dart';
import '../services/offline_cache.dart';
import 'admin_activity_repository.dart';
import 'crop_lookup.dart';
import 'shelf_life_repository.dart';
import '../models/admin_log_message.dart';

/// A batch with its harvest date; its own shelf-life tracking is embedded on
/// top of this (see withShelfLifeEmbed).
const String _batchColumns = '*, harvest_records(harvest_date, source_type)';
const String _batchShelfLife = 'batch_shelf_life(*)';

class InventoryRepository {
  final SupabaseClient _client = Supabase.instance.client;

  String get _userId => _client.auth.currentUser!.id;

  // ─── Fetch all batches ────────────────────────────────────────────────────

  Future<List<InventoryBatchModel>> fetchBatches() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'inventory_batches',
        fetch: () async {
          final response = await withShelfLifeEmbed(
            _batchColumns,
            _batchShelfLife,
            (columns) => _client
                .from('inventory_batches')
                .select(columns)
                .eq('farmer_id', _userId)
                .order('created_at', ascending: false),
          );
          final cropIds = response
              .map((r) => r['crop_id'] as String?)
              .whereType<String>()
              .toSet()
              .toList();
          final imageMap = await fetchFarmerCropImageMap(_client, cropIds);
          final categoryMap = await fetchFarmerCropCategoryMap(
            _client,
            cropIds,
          );
          return response
              .map<Map<String, dynamic>>(
                (row) => {
                  ...row,
                  'display_image_url': imageMap[row['crop_id']],
                  'category': categoryMap[row['crop_id']],
                },
              )
              .toList();
        },
      );
      return rows.map((row) => InventoryBatchModel.fromMap(row)).toList();
    } catch (_) {
      return [];
    }
  }

  // ─── Summary metrics ──────────────────────────────────────────────────────

  Future<Map<String, double>> fetchSummary() async {
    try {
      final response = await _client
          .from('inventory_batches')
          .select('quantity_kg, available_kg, reserved_kg, sold_kg, unit')
          .eq('farmer_id', _userId);

      double available = 0, reserved = 0, sold = 0;
      // Batches measured in another unit (sack, piece ...) are not added to
      // these kg totals; they are counted so the screen can say so.
      var otherUnitBatches = 0;
      for (final row in response) {
        if (!isKg(row['unit'] as String?)) {
          otherUnitBatches++;
          continue;
        }
        available += (row['available_kg'] as num).toDouble();
        sold += (row['sold_kg'] as num).toDouble();
        // reserved_kg is kept true by the database (available + reserved +
        // sold + adjusted = harvested; supabase_schema_farmer_stock_management.sql).
        reserved += (row['reserved_kg'] as num).toDouble();
      }
      return {
        'available': roundQuantity(available),
        'reserved': roundQuantity(reserved),
        'sold': roundQuantity(sold),
        'other_unit_batches': otherUnitBatches.toDouble(),
      };
    } catch (_) {
      return {
        'available': 0,
        'reserved': 0,
        'sold': 0,
        'other_unit_batches': 0,
      };
    }
  }

  // ─── Update quantity ──────────────────────────────────────────────────────
  // Routed through update_batch_available_quantity (see new SQL file) so
  // this follows the same row-locked, validated pattern as every other
  // batch-quantity mutation (_apply_batch_reservation and friends), instead
  // of a client-side read-then-write with no lock and no bounds checking.

  Future<void> updateQuantity(String batchId, double newAvailableKg) async {
    await _client.rpc(
      'update_batch_available_quantity',
      params: {'p_batch_id': batchId, 'p_new_available_kg': newAvailableKg},
    );
    AppEventService.instance.notify();
  }

  // deleteBatch() removed — Manage Inventory no longer offers a Delete
  // Batch action (a batch can carry real selling/transaction history
  // across 4 disposal channels; historical records are preserved, not
  // deletable). The server-side delete_inventory_batch RPC this used to
  // call is left in place at the database level, unreferenced from here.

  // ─── Loan Catalog integration ─────────────────────────────────────────────

  /// Publishes a cooperative_inventory item to the loan catalog.
  Future<bool> publishToLoanCatalog({
    required String inventoryItemId,
    required double loanPrice,
    String? notes,
  }) async {
    try {
      await _client.from('loan_items_master').insert({
        'inventory_item_id': inventoryItemId,
        'unit_price': loanPrice,
        'is_loan_eligible': true,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      });
      AdminActivityRepository().log(
        module: 'loans',
        actionType: 'created',
        message: AdminLogMessage('adminLogLoanCatalogPublished', {
          'price': loanPrice.toStringAsFixed(2),
        }),
        referenceId: inventoryItemId,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Returns the existing loan catalog link for an inventory item, or null.
  Future<Map<String, dynamic>?> fetchLoanCatalogLink(
    String inventoryItemId,
  ) async {
    try {
      final rows = await _client
          .from('loan_items_master')
          .select('id, unit_price, is_loan_eligible, notes')
          .eq('inventory_item_id', inventoryItemId)
          .limit(1);
      return rows.isEmpty ? null : rows.first;
    } catch (_) {
      return null;
    }
  }
}

// ─── Fetch available batches only (for Create Listing source selector) ────────

extension AvailableBatchesFetch on InventoryRepository {
  /// Ginger is excluded here — its only disposal path is Market Linking
  /// (DA-AMAD), never the open Marketplace. create_listing_with_reservation
  /// already rejects it server-side as a backstop, but that only fires at
  /// final submission; without this filter a farmer could pick a Ginger
  /// batch, fill out the whole form, and only find out it's disallowed on
  /// submit. This method is Create Listing's own batch source selector
  /// only (confirmed the sole caller) — Manage Inventory and Market
  /// Linking resolve batches through their own separate queries, so this
  /// filter can't affect either of those screens' own Ginger handling.
  Future<List<InventoryBatchModel>> fetchAvailableBatches() async {
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser!.id;
    try {
      final response = await withShelfLifeEmbed(
        _batchColumns,
        _batchShelfLife,
        (columns) => client
            .from('inventory_batches')
            .select(columns)
            .eq('farmer_id', userId)
            .inFilter('status', ['available', 'low_stock'])
            .order('created_at', ascending: false),
      );

      final farmerCropIds = response
          .map((r) => r['crop_id'] as String?)
          .whereType<String>()
          .toSet()
          .toList();
      final imageMap = await fetchFarmerCropImageMap(client, farmerCropIds);
      final categoryMap = await fetchFarmerCropCategoryMap(
        client,
        farmerCropIds,
      );

      return response
          .map(
            (row) => InventoryBatchModel.fromMap({
              ...row,
              'display_image_url': imageMap[row['crop_id']],
              'category': categoryMap[row['crop_id']],
            }),
          )
          .where((batch) => batch.exclusiveChannel == null)
          // A batch on hold, or past its shelf life and not confirmed, cannot
          // be listed (the database refuses it too); it is confirmed in Manage
          // Inventory first.
          .where(
            (batch) =>
                !batch.isOnShelfLifeHold &&
                batch.shelfLife?.stage != ShelfLifeStage.expired,
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// The inventory batch a harvest record created (with its shelf-life row), or
  /// null when it has none yet (not synced) or cannot be read. Works for a Farmer
  /// reading their own harvest and for a Manager / Officer reading any Farmer's.
  Future<InventoryBatchModel?> fetchBatchForHarvest(String harvestId) async {
    try {
      final rows = await withShelfLifeEmbed(
        _batchColumns,
        _batchShelfLife,
        (columns) => _client
            .from('inventory_batches')
            .select(columns)
            .eq('harvest_record_id', harvestId)
            .limit(1),
      );
      if (rows.isEmpty) return null;
      return InventoryBatchModel.fromMap(rows.first);
    } catch (_) {
      return null;
    }
  }

  /// Fetches one specific batch by id regardless of status — a listing's
  /// batch is almost always 'reserved' (fully committed to that listing)
  /// and would be silently excluded by fetchAvailableBatches()'s status
  /// filter. Used by Create Listing and the Listing Detail screen.
  Future<InventoryBatchModel?> fetchBatchById(String batchId) async {
    final client = Supabase.instance.client;
    try {
      final batchRows = await OfflineCache.load(
        screen: 'batch_$batchId',
        fetch: () => withShelfLifeEmbed(
          _batchColumns,
          _batchShelfLife,
          (columns) => client
              .from('inventory_batches')
              .select(columns)
              .eq('id', batchId)
              .limit(1),
        ),
      );
      if (batchRows.isEmpty) return null;
      final row = batchRows.first;

      final cropId = row['crop_id'] as String?;
      final imageMap = cropId != null
          ? await fetchFarmerCropImageMap(client, [cropId])
          : <String, String>{};
      final categoryMap = cropId != null
          ? await fetchFarmerCropCategoryMap(client, [cropId])
          : <String, String>{};

      return InventoryBatchModel.fromMap({
        ...row,
        'display_image_url': cropId != null ? imageMap[cropId] : null,
        'category': cropId != null ? categoryMap[cropId] : null,
      });
    } catch (_) {
      return null;
    }
  }
}
