import 'dart:io';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../models/admin_loan_model.dart';
import '../models/admin_analytics_model.dart';
import '../models/analytics_model.dart';
import '../models/admin_reports_model.dart';
import '../models/export_model.dart';
import '../repositories/admin_analytics_repository.dart';
import '../repositories/admin_loan_repository.dart';
import '../repositories/admin_profile_repository.dart';
import '../repositories/analytics_repository.dart';
import 'market_types_service.dart';
import '../repositories/admin_reports_repository.dart';
import 'hive_service.dart';
import 'report_csv_serializers.dart';

/// Shared shape for CsvExportService and PdfExportService (Phase 15) —
/// lets Export Center pick either at runtime via one variable rather than
/// branching on format everywhere it calls generateExports().
abstract class ReportExportService {
  Future<List<String>> generateExports({
    required Set<ReportModuleType> modules,
    required ReportPeriod period,
    required int contributionYear,
  });
}

/// Orchestrates CSV export generation: calls the SAME repository methods
/// each report screen already uses, serializes the typed result, writes
/// it to a local file, and records it in Hive-backed export history.
/// No new data-fetching or business logic — this is purely a
/// serialization + file-writing layer, per the agreed scope.
///
/// Depends on repositories directly (same precedent as SyncService
/// depending on AdminLoanRepository) rather than requiring the screen to
/// pre-fetch everything and hand it over — keeps the screen thin.
class CsvExportService implements ReportExportService {
  final _reportsRepo = AdminReportsRepository();
  final _loanRepo = AdminLoanRepository();
  final _analyticsRepo = AnalyticsRepository();
  final _adminAnalyticsRepo = AdminAnalyticsRepository();

  /// Generates one CSV file per selected module, writes each to local
  /// storage, records each in export history, and returns the file paths
  /// for the caller to share. Throws on failure — the caller decides how
  /// to surface that; silently returning an empty list would look like
  /// "nothing to export" rather than "something went wrong."
  @override
  Future<List<String>> generateExports({
    required Set<ReportModuleType> modules,
    required ReportPeriod period,
    required int contributionYear,
  }) async {
    if (modules.isEmpty) return [];

    final dir = await getApplicationDocumentsDirectory();
    final exportsDir = Directory('${dir.path}/exports');
    if (!await exportsDir.exists()) {
      await exportsDir.create(recursive: true);
    }

    final preparedBy = await resolveReportPreparedBy();
    final paths = <String>[];
    for (final module in modules) {
      final csv = await _serialize(
        module,
        period,
        contributionYear,
        preparedBy: preparedBy,
      );
      final periodLabel = module.usesYear
          ? '$contributionYear'
          : module.isSnapshot
          ? 'Current'
          : period.label;
      final fileName = _fileNameFor(module, periodLabel);
      final file = File('${exportsDir.path}/$fileName');
      // A byte-order mark makes Excel read the file as UTF-8, so names such as
      // "Yañez" and the peso text keep their letters.
      await file.writeAsString('\uFEFF$csv');

      await HiveService.addExportHistoryEntry(
        ExportHistoryEntry(
          id: 'export_${DateTime.now().millisecondsSinceEpoch}_${module.name}_csv',
          fileName: fileName,
          filePath: file.path,
          moduleLabels: [module.label],
          periodLabel: periodLabel,
          generatedAt: DateTime.now(),
          format: 'csv',
        ).toMap(),
      );

      paths.add(file.path);
    }
    return paths;
  }

  Future<String> _serialize(
    ReportModuleType module,
    ReportPeriod period,
    int contributionYear, {
    String? preparedBy,
  }) async {
    // Every export starts with a short block saying what it covers and its
    // headline totals.
    String withHeader(String body, List<(String, String)> summary) =>
        csvExportHeader(
          reportName: module.label,
          scopeText: exportScopeText(module, period, contributionYear),
          generatedAt: DateTime.now(),
          preparedBy: preparedBy,
          summary: summary,
        ) +
        body;

    switch (module) {
      case ReportModuleType.sales:
        final sales = await Future.wait([
          _reportsRepo.fetchSalesReport(period),
          _reportsRepo.fetchProductSalesReport(period),
        ]);
        final data = sales[0] as SalesReportData;
        final products = sales[1] as ProductSalesReportData;
        return withHeader(serializeSalesReportCsv(data, products), [
          ('Marketplace Sales - Total Revenue (PHP)', data.totalRevenue.toStringAsFixed(2)),
          ('Marketplace Sales - Total Quantity (kg)', data.totalQuantityKg.toStringAsFixed(2)),
          ('Marketplace Sales - Transactions', '${data.transactionCount}'),
          ('Cooperative Product Sales (PHP)', products.summary.amount.toStringAsFixed(2)),
          ('Cooperative Product Sales - Completed Orders', '${products.summary.orders}'),
        ]);
      case ReportModuleType.harvest:
        final results = await Future.wait([
          _reportsRepo.fetchHarvestReport(period),
          _reportsRepo.fetchInventoryReport(),
        ]);
        final harvest = results[0] as HarvestReportData;
        return withHeader(
          serializeHarvestReportCsv(harvest, results[1] as InventoryReportData),
          [
            ('Total Yield (kg)', harvest.totalYieldKg.toStringAsFixed(2)),
            ('Harvest Entries', '${harvest.harvestCount}'),
            if (harvest.programReceivedCount > 0)
              ('Received From Programs (kg, not harvest)', harvest.programReceivedKg.toStringAsFixed(2)),
          ],
        );
      case ReportModuleType.expense:
        final data = await _reportsRepo.fetchExpenseReport(period);
        return withHeader(serializeExpenseReportCsv(data), [
          (
            'Paid by Farmers (PHP)',
            data.totalFarmerFundedAmount.toStringAsFixed(2),
          ),
          ('Subsidized Entries', '${data.subsidizedCount}'),
          ('Total Entries', '${data.totalEntryCount}'),
        ]);
      case ReportModuleType.loan:
        final loans = await _loanRepo.fetchAllLoans(
          issuedAfter: period.startDate,
          issuedBefore: period.range().endDate,
        );
        final summary = LoanPeriodSummary.fromLoans(loans);
        return withHeader(serializeLoanReportCsv(loans), [
          ('Loans Issued', '${summary.loanCount}'),
          ('Total Value Issued (PHP)', summary.totalIssued.toStringAsFixed(2)),
          ('Collected (PHP)', summary.totalCollected.toStringAsFixed(2)),
          ('Balance (PHP)', summary.totalOutstanding.toStringAsFixed(2)),
        ]);
      case ReportModuleType.memberContribution:
        final data = await _reportsRepo.fetchMemberContributionReport(
          contributionYear,
        );
        return withHeader(serializeMemberContributionReportCsv(data), [
          ('Total Capital Share (PHP)', data.totalCapital.toStringAsFixed(2)),
          (
            'Added in the Year (PHP)',
            data.totalCapitalAdded.toStringAsFixed(2),
          ),
          (
            'Monthly Contribution Added (PHP)',
            data.totalMemberPaid.toStringAsFixed(2),
          ),
          (
            'Cooperative Purchase Added to Capital Share (PHP)',
            data.totalPurchaseCredited.toStringAsFixed(2),
          ),
          (
            'Offer to Cooperative Added to Capital Share (PHP)',
            data.totalOffersCredited.toStringAsFixed(2),
          ),
          (
            'Monthly Obligation Due, Not Counted (PHP)',
            data.totalMonthlyDue.toStringAsFixed(2),
          ),
          (
            'Monthly Obligation Unpaid, Not Counted (PHP)',
            data.totalMonthlyBalance.toStringAsFixed(2),
          ),
          (
            'Cooperative Purchases Made, Reference (PHP)',
            data.totalPurchases.toStringAsFixed(2),
          ),
          (
            'Completed Offers, Reference (PHP)',
            data.totalOffers.toStringAsFixed(2),
          ),
        ]);
      case ReportModuleType.coopStock:
        final data = await _reportsRepo.fetchCoopStockReport();
        return withHeader(serializeCoopStockReportCsv(data), [
          ('Total Items', '${data.totalItems}'),
          ('Low Stock Items', '${data.lowStockCount}'),
        ]);
      case ReportModuleType.analytics:
        final data = await fetchAnalyticsExportData(
          _analyticsRepo,
          _adminAnalyticsRepo,
          period,
        );
        return withHeader(serializeAnalyticsCsv(data), [
          ('Active Members', '${data.participation.totalMembers}'),
          (
            'Participation Rate (%)',
            data.participationRatePercent.toStringAsFixed(1),
          ),
        ]);
    }
  }

  String _fileNameFor(ReportModuleType module, String periodLabel) {
    final safeModule = module.label.replaceAll(' ', '_');
    final safePeriod = periodLabel.replaceAll(' ', '_');
    final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
    return 'SAGANA_${safeModule}_${safePeriod}_$timestamp.csv';
  }
}

/// Resolves the full name of the signed-in Manager or Officer for the
/// "Prepared by" field on generated reports.
Future<String> resolveReportPreparedBy() async {
  try {
    final profile = await AdminProfileRepository().fetchProfile();
    final name = profile?.fullName.trim();
    if (name != null && name.isNotEmpty) return name;
  } catch (_) {}
  final cached = HiveService.getUserName()?.trim();
  if (cached != null && cached.isNotEmpty) return cached;
  return HiveService.isOfficer ? 'Officer' : 'Manager';
}

/// Gathers what the Analytics Dashboard shows, for either export format.
Future<AnalyticsExportData> fetchAnalyticsExportData(
  AnalyticsRepository analytics,
  AdminAnalyticsRepository adminAnalytics,
  ReportPeriod period,
) async {
  final results = await Future.wait([
    adminAnalytics.fetchMemberParticipation(since: period.range().startDate),
    analytics.fetchTopSellingCrops(),
    analytics.fetchPriceCards(),
    analytics.fetchPlantingForecasts(),
  ]);
  final cards = results[2] as List<CropPriceCard>;
  return AnalyticsExportData(
    participation: results[0] as MemberParticipationSummary,
    topCrops: results[1] as List<TopSellingCrop>,
    priceCards: cards,
    marketTypeNames: {
      for (final c in cards)
        c.priceType: MarketTypes.instance.label(c.priceType),
    },
    forecasts: results[3] as List<PlantingForecast>,
  );
}
