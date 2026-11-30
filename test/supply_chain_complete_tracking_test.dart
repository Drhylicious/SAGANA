import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sagana/data/models/supply_chain_model.dart';

void main() {
  group('Supply Chain Complete Tracking', () {
    test('SupplyRecordType parses market_linking_sale, informal_sale, and rotten_lost', () {
      expect(
        SupplyRecordType.fromKey('market_linking_sale'),
        SupplyRecordType.marketLinkingSale,
      );
      expect(
        SupplyRecordType.fromKey('informal_sale'),
        SupplyRecordType.informalSale,
      );
      expect(
        SupplyRecordType.fromKey('rotten_lost'),
        SupplyRecordType.rottenLost,
      );
    });

    test('SupplyStageFilter maps rotten_lost to rottenLost and sales to buyers', () {
      final rotten = SupplyChainRecord.fromMap({
        'record_key': 'rotten-batch:1',
        'stage': 'other',
        'record_type': 'rotten_lost',
        'direction': 'outgoing',
        'occurred_at': '2026-11-26T10:00:00Z',
        'is_confirmed': true,
        'item_name': 'Peanut',
        'quantity': 2,
        'unit': 'kg',
        'to_name': 'Rotten/Lost',
        'to_role': 'rotten_lost',
        'batch_number': 'B-100',
      });
      final mlSale = SupplyChainRecord.fromMap({
        'record_key': 'ml-sale:1',
        'stage': 'consumer',
        'record_type': 'market_linking_sale',
        'direction': 'outgoing',
        'occurred_at': '2026-11-26T11:00:00Z',
        'is_confirmed': true,
        'item_name': 'Ginger',
        'quantity': 10,
        'unit': 'kg',
        'from_name': 'Farmer A',
        'from_role': 'farmer',
        'to_name': 'Lucena Buyer',
        'to_role': 'buyer',
        'batch_number': 'B-200',
      });

      expect(SupplyStageFilter.of(rotten), SupplyStageFilter.rottenLost);
      expect(SupplyStageFilter.of(mlSale), SupplyStageFilter.buyers);
    });

    test('relatedSupplyRecords links Free Distribution to Farmer Sale and Rotten/Lost via batchNumber', () {
      final dist = SupplyChainRecord.fromMap({
        'record_key': 'dist:pm1',
        'stage': 'program',
        'record_type': 'program_distribution',
        'direction': 'outgoing',
        'occurred_at': '2026-11-20T08:00:00Z',
        'is_confirmed': true,
        'item_name': 'Peanut',
        'quantity': 10,
        'unit': 'kg',
        'inventory_id': 'inv-1',
        'batch_number': 'B-100',
      });
      final informal = SupplyChainRecord.fromMap({
        'record_key': 'informal:1',
        'stage': 'consumer',
        'record_type': 'informal_sale',
        'direction': 'outgoing',
        'occurred_at': '2026-11-22T09:00:00Z',
        'is_confirmed': true,
        'item_name': 'Peanut',
        'quantity': 5,
        'unit': 'kg',
        'to_role': 'buyer',
        'batch_number': 'B-100',
      });
      final rotten = SupplyChainRecord.fromMap({
        'record_key': 'rotten-batch:b1',
        'stage': 'other',
        'record_type': 'rotten_lost',
        'direction': 'outgoing',
        'occurred_at': '2026-11-25T09:00:00Z',
        'is_confirmed': true,
        'item_name': 'Peanut',
        'quantity': 2,
        'unit': 'kg',
        'to_role': 'rotten_lost',
        'batch_number': 'B-100',
      });

      final related = relatedSupplyRecords(dist, [dist, informal, rotten]);
      expect(related.map((r) => r.key).toList(), ['informal:1', 'rotten-batch:b1']);
    });

    test('SQL contract includes all 4 improvements and preserves is_staff()', () {
      final sql = File(
        'c:/dev/sagana/supabase_schema/supabase_schema_supply_chain_02_complete_tracking.sql',
      ).readAsStringSync();
      expect(sql, contains('source_program_member_id'));
      expect(sql, contains("'market_linking_sale'"));
      expect(sql, contains("'informal_sale'"));
      expect(sql, contains("'rotten_lost'"));
      expect(sql, contains('public.is_staff()'));
    });
  });
}
