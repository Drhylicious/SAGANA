import '../../core/utils/quantity_utils.dart';

// ─── Period Filter ────────────────────────────────────────────────────────────
//
// Note on "quarter": AnalyticsPeriod.thisQuarter is the calendar quarter
// (Jan–Mar, Apr–Jun, Jul–Sep, Oct–Dec), the same period the Manager's reports
// use (ReportPeriod.thisQuarter), so a farmer's figures for a period match
// what the Manager sees. SAGANA stores no crop seasons, so there is no
// "season" period. It was a rolling 90 days before, which no other screen
// used.

enum AnalyticsPeriod { thisMonth, thisQuarter, thisYear, allTime }

extension AnalyticsPeriodExt on AnalyticsPeriod {
  String get label {
    switch (this) {
      case AnalyticsPeriod.thisMonth:
        return 'This Month';
      case AnalyticsPeriod.thisQuarter:
        return 'This Quarter';
      case AnalyticsPeriod.thisYear:
        return 'This Year';
      case AnalyticsPeriod.allTime:
        return 'All Time';
    }
  }

  DateTime? get startDate {
    final now = DateTime.now();
    switch (this) {
      case AnalyticsPeriod.thisMonth:
        return DateTime(now.year, now.month, 1);
      case AnalyticsPeriod.thisQuarter:
        // First day of the calendar quarter, at midnight, so the offline-cache
        // keys built from it stay the same for the whole quarter.
        return DateTime(now.year, ((now.month - 1) ~/ 3) * 3 + 1, 1);
      case AnalyticsPeriod.thisYear:
        return DateTime(now.year, 1, 1);
      case AnalyticsPeriod.allTime:
        return null;
    }
  }

  /// Previous calendar period of the same kind (last month / last quarter /
  /// last year), or null for All Time.
  ({DateTime startDate, DateTime endDate})? previousRange() {
    final now = DateTime.now();
    switch (this) {
      case AnalyticsPeriod.thisMonth:
        return (
          startDate: DateTime(now.year, now.month - 1, 1),
          endDate: DateTime(now.year, now.month, 0, 23, 59, 59, 999),
        );
      case AnalyticsPeriod.thisQuarter:
        final qStartMonth = ((now.month - 1) ~/ 3) * 3 + 1;
        return (
          startDate: DateTime(now.year, qStartMonth - 3, 1),
          endDate: DateTime(now.year, qStartMonth, 0, 23, 59, 59, 999),
        );
      case AnalyticsPeriod.thisYear:
        return (
          startDate: DateTime(now.year - 1, 1, 1),
          endDate: DateTime(now.year, 1, 0, 23, 59, 59, 999),
        );
      case AnalyticsPeriod.allTime:
        return null;
    }
  }
}

/// Display order for the period chips — deliberately independent of
/// AnalyticsPeriod's declared enum order (thisMonth, thisQuarter, thisYear,
/// allTime), matching the same reasoning reportPeriodChipOrder documents
/// for ReportPeriod (admin_reports_model.dart): other logic (startDate
/// above) relies on the declaration order and shouldn't be touched, so the
/// UI's own display order is kept as a separate constant. Matches Admin
/// Analytics Dashboard's chip order (All Time first, This Month default).
const analyticsPeriodChipOrder = [
  AnalyticsPeriod.allTime,
  AnalyticsPeriod.thisMonth,
  AnalyticsPeriod.thisQuarter,
  AnalyticsPeriod.thisYear,
];

// ─── Farm Performance Summary ─────────────────────────────────────────────────

class FarmPerformanceSummary {
  final double totalYieldKg;
  final double totalRevenue;
  final double totalExpenses;
  final List<CropYieldBreakdown> cropBreakdown;

  /// Harvests in the period recorded in a unit other than kg. They are left
  /// out of the kg totals (units are never mixed), so the screen says so.
  final int otherUnitHarvestCount;

  /// True when at least one figure could not be loaded and had no saved
  /// copy to fall back on, so the totals above may be missing a source. An
  /// empty period is not an error; this is only set on a failed read.
  final bool hasLoadError;

  const FarmPerformanceSummary({
    required this.totalYieldKg,
    required this.totalRevenue,
    required this.totalExpenses,
    required this.cropBreakdown,
    this.otherUnitHarvestCount = 0,
    this.hasLoadError = false,
  });

  /// Revenue minus expenses, to the centavo (no binary-float tail).
  double get netProfit => roundQuantity(totalRevenue - totalExpenses);

  static const empty = FarmPerformanceSummary(
    totalYieldKg: 0,
    totalRevenue: 0,
    totalExpenses: 0,
    cropBreakdown: [],
  );
}

class CropYieldBreakdown {
  final String cropName;
  final double quantityKg;
  final double percentOfMax;

  const CropYieldBreakdown({
    required this.cropName,
    required this.quantityKg,
    required this.percentOfMax,
  });
}

// ─── Transaction (sold inventory) ─────────────────────────────────────────────

/// Which of the four selling channels a [TransactionRecord] came from. The
/// same four channels Home's earnings and Transaction History count.
enum TransactionSource { marketplace, cooperative, informal, marketLinking }

class TransactionRecord {
  final String id;
  final String cropName;
  final double quantityKg;

  /// The unit quantityKg is measured in (the field keeps its old name).
  final String unit;
  final double totalAmount;
  final DateTime date;
  final String reference;
  final TransactionSource source;

  const TransactionRecord({
    required this.id,
    required this.cropName,
    required this.quantityKg,
    this.unit = 'kg',
    required this.totalAmount,
    required this.date,
    required this.reference,
    required this.source,
  });
}

// ─── Price Card (with margin) ─────────────────────────────────────────────────

class CropPriceCard {
  final String cropName;
  final String priceType; // a market_types.code (Public or Cooperative)
  final double currentPrice;
  final double? previousPrice;
  final double? costPerKg;
  // Sourced from crop_master.image_url via price_records.crop_id — the
  // same catalog image Crop Management sets and Market Rates already
  // displays (FarmerMarketRatesRepository/PriceRecordModel.cropImageUrl).
  // Null when the crop has no catalog image or the row's crop_id never
  // resolved; the widget falls back to a placeholder in that case.
  final String? imageUrl;
  // price_records.recorded_at for this crop+price_type's latest row —
  // needed to show a "updated X ago" freshness line the same way Admin's
  // Price Management _PriceCard already does for the identical field.
  final DateTime? recordedAt;

  const CropPriceCard({
    required this.cropName,
    required this.priceType,
    required this.currentPrice,
    this.previousPrice,
    this.costPerKg,
    this.imageUrl,
    this.recordedAt,
  });

  bool get isUp => previousPrice != null && currentPrice > previousPrice!;
  bool get isDown => previousPrice != null && currentPrice < previousPrice!;
  double? get priceDiff =>
      previousPrice != null ? currentPrice - previousPrice! : null;

  double? get marginPerKg =>
      costPerKg != null ? currentPrice - costPerKg! : null;
  bool get hasPositiveMargin => (marginPerKg ?? 0) >= 0;
}

// ─── Price History Point (for trend chart) ────────────────────────────────────

class PriceHistoryPoint {
  final DateTime date;
  final double price;
  const PriceHistoryPoint({required this.date, required this.price});
}

// ─── Planting Forecast ─────────────────────────────────────────────────────────

class PlantingForecast {
  final String cropName;
  final String category;
  final double mostRecentCycleKg;
  final double? forecastNextCycleKg;
  final String
  trend; // 'trending_up' | 'stable' | 'trending_down' | 'insufficient_data'
  final int cyclesAvailable;
  final String? balanceStatus; // 'oversupply' | 'undersupply' | 'balanced' | 'insufficient_data'
  final double? supplyDemandRatio;
  final double? unsoldSpoiledRate;

  const PlantingForecast({
    required this.cropName,
    required this.category,
    required this.mostRecentCycleKg,
    required this.forecastNextCycleKg,
    required this.trend,
    required this.cyclesAvailable,
    this.balanceStatus,
    this.supplyDemandRatio,
    this.unsoldSpoiledRate,
  });

  bool get hasForecast =>
      forecastNextCycleKg != null && trend != 'insufficient_data';

  // trendLabel/explanation used to live here as English-only getters. Moved
  // to planting_forecast_card.dart (forecastTrendLabel/forecastExplanation)
  // since display text needs AppLocalizations, which this data-layer model
  // has no access to — trend/mostRecentCycleKg/forecastNextCycleKg above are
  // the raw data the widget derives the localized text from.

  factory PlantingForecast.fromMap(Map<String, dynamic> map) {
    return PlantingForecast(
      cropName: map['crop_name'] as String,
      category: map['category'] as String? ?? 'Other',
      mostRecentCycleKg: (map['most_recent_cycle_kg'] as num? ?? 0).toDouble(),
      forecastNextCycleKg: map['forecast_next_cycle_kg'] != null
          ? (map['forecast_next_cycle_kg'] as num).toDouble()
          : null,
      trend: map['trend'] as String? ?? 'insufficient_data',
      cyclesAvailable: map['cycles_available'] as int? ?? 0,
      balanceStatus: map['balance_status'] as String?,
      supplyDemandRatio: (map['supply_demand_ratio'] as num?)?.toDouble(),
      unsoldSpoiledRate: (map['unsold_spoiled_rate'] as num?)?.toDouble(),
    );
  }
}

// ─── Top Selling Crop (coop-wide bar chart) ────────────────────────────────────

class TopSellingCrop {
  final String cropName;
  final double volumeKg;
  final double percentOfMax;

  const TopSellingCrop({
    required this.cropName,
    required this.volumeKg,
    required this.percentOfMax,
  });
}