import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../data/models/admin_reports_model.dart';
import '../../../data/repositories/admin_reports_repository.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/report_summary_widgets.dart';
import '../../widgets/report_ui_widgets.dart';
import '../../widgets/shelf_life_widgets.dart'
    show ShelfLifeLine, ShelfLifeTag;
import '../../../core/l10n/localized_labels.dart';
import '../../../core/utils/member_access.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/cached_data_notice.dart';
import '../../../data/services/connectivity_service.dart';

/// The Batches & Stock filter. It follows the Farmer's Manage Inventory: the
/// stock chips (Available, Committed, Sold) and the condition chips (Good,
/// Rotten/Lost), where rotten and lost are ONE condition, never two.
enum _BatchStatusFilter { all, available, committed, sold, good, rottenLost }

extension on _BatchStatusFilter {
  String label(AppLocalizations l10n) {
    switch (this) {
      case _BatchStatusFilter.all:
        return l10n.reportsAll;
      case _BatchStatusFilter.available:
        return l10n.rptStatusAvailable;
      case _BatchStatusFilter.committed:
        return l10n.rptStatusCommitted;
      case _BatchStatusFilter.sold:
        return l10n.reportsSold;
      case _BatchStatusFilter.good:
        return l10n.shelfFilterGood;
      case _BatchStatusFilter.rottenLost:
        return l10n.shelfFilterRotten;
    }
  }

  // The stored batch status for "Committed" is 'reserved' (the whole batch is
  // placed in a listing, offer or sale); the Manager sees it as Committed.
  // A batch emptied by a rotten report is Rotten/Lost, not Committed or Sold
  // (its stored status alone cannot tell them apart).
  bool matches(InventoryReportRow row) {
    switch (this) {
      case _BatchStatusFilter.all:
        return true;
      // A low-stock batch still has stock to sell: it is Available.
      case _BatchStatusFilter.available:
        return row.status == 'available' || row.status == 'low_stock';
      case _BatchStatusFilter.committed:
        return row.status == 'reserved' && !row.isLost;
      case _BatchStatusFilter.sold:
        return (row.status == 'sold_out' || row.status == 'withdrawn') &&
            !row.isLost;
      case _BatchStatusFilter.good:
        return !row.hasLoss && (row.availableKg > 0 || row.reservedKg > 0);
      case _BatchStatusFilter.rottenLost:
        return row.hasLoss;
    }
  }
}

/// Harvest Report — Admin.
/// Pushed above the shell via rootNavigatorKey. Route: /admin/reports/harvest
///
/// Two internal tabs over two DELIBERATELY SEPARATE data sources:
///   - Activity & Trends  → harvest_records (period-scoped event log)
///   - Batches & Stock    → inventory_batches (unfiltered live snapshot)
/// fetchHarvestReport() and fetchInventoryReport() remain independent
/// repository calls — this screen only adds navigation/traceability
/// between their results via the batch_number they share. The period filter
/// lives inside the Activity tab, the only tab it applies to.
class HarvestReportScreen extends StatefulWidget {
  final int initialTabIndex;
  const HarvestReportScreen({super.key, this.initialTabIndex = 0});

  @override
  State<HarvestReportScreen> createState() => _HarvestReportScreenState();
}

class _HarvestReportScreenState extends State<HarvestReportScreen>
    with SingleTickerProviderStateMixin {
  final _repo = AdminReportsRepository();
  late TabController _tabController;

  final _harvestSearchController = TextEditingController();
  final _inventorySearchController = TextEditingController();

  ReportPeriod _period = ReportPeriod.thisMonth;
  _BatchStatusFilter _statusFilter = _BatchStatusFilter.all;
  // Activity & Trends: the crop category of the harvest entries shown
  // (null = All). These chips describe the harvest itself; the stock chips
  // (Available, Committed ...) belong to Batches & Stock only.
  String? _categoryFilter;
  String _harvestSearchQuery = '';
  String _inventorySearchQuery = '';

  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  StreamSubscription<bool>? _connectivitySub;
  bool _showAllYieldCrops = false;
  bool _showAllStockCrops = false;
  HarvestReportData _harvestData = HarvestReportData.empty();
  HarvestReportData? _previousHarvestData;
  InventoryReportData _inventoryData = InventoryReportData.empty();
  List<double> _yieldTrend = [];

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged.listen((v) {
      if (mounted) setState(() => _isOnline = v);
    });
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex,
    );
    _loadAll();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _tabController.dispose();
    _harvestSearchController.dispose();
    _inventorySearchController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() => _isLoading = true);
    final prevWindow = _period.previousRange();
    final results = await Future.wait([
      _repo.fetchHarvestReport(_period),
      _repo.fetchInventoryReport(),
      _repo.fetchYieldTrend(),
      if (prevWindow != null)
        _repo.fetchHarvestReport(_period, overrideWindow: prevWindow)
      else
        Future<HarvestReportData?>.value(null),
    ]);
    if (!mounted) return;
    setState(() {
      _harvestData = results[0] as HarvestReportData;
      _inventoryData = results[1] as InventoryReportData;
      _yieldTrend = results[2] as List<double>;
      _previousHarvestData = results[3] as HarvestReportData?;
      _isLoading = false;
    });
  }

  Future<void> _setPeriod(ReportPeriod period) async {
    setState(() => _period = period);
    final prevWindow = period.previousRange();
    final results = await Future.wait([
      _repo.fetchHarvestReport(period),
      if (prevWindow != null)
        _repo.fetchHarvestReport(period, overrideWindow: prevWindow)
      else
        Future<HarvestReportData?>.value(null),
    ]);
    if (!mounted) return;
    final data = results[0];
    setState(() {
      _harvestData = data!;
      _previousHarvestData = results[1];
      if (!data.harvests.any((h) => h.cropCategory == _categoryFilter)) {
        _categoryFilter = null;
      }
    });
  }

  List<HarvestReportRow> get _filteredHarvests {
    final byCategory = _categoryFilter == null
        ? _harvestData.harvests
        : _harvestData.harvests
              .where((h) => h.cropCategory == _categoryFilter)
              .toList();
    if (_harvestSearchQuery.isEmpty) return byCategory;
    final q = _harvestSearchQuery.toLowerCase();
    return byCategory
        .where(
          (h) =>
              h.farmerName.toLowerCase().contains(q) ||
              h.cropName.toLowerCase().contains(q) ||
              h.batchNumber.toLowerCase().contains(q),
        )
        .toList();
  }

  List<InventoryReportRow> get _filteredBatches {
    var list = _inventoryData.batches
        .where((b) => _statusFilter.matches(b))
        .toList();
    if (_inventorySearchQuery.isNotEmpty) {
      final q = _inventorySearchQuery.toLowerCase();
      list = list
          .where(
            (b) =>
                b.farmerName.toLowerCase().contains(q) ||
                b.cropName.toLowerCase().contains(q) ||
                b.batchNumber.toLowerCase().contains(q),
          )
          .toList();
    }
    return list;
  }

  void _viewBatch(HarvestReportRow harvest) {
    final match = _inventoryData.batches.where(
      (b) => b.batchNumber == harvest.batchNumber,
    );
    if (match.isEmpty) {
      PostActionFeedback.error(
        context,
        AppLocalizations.of(context).reportsNoBatchFound,
      );
      return;
    }
    setState(() {
      _statusFilter = _BatchStatusFilter.all;
      _inventorySearchController.text = harvest.batchNumber;
      _inventorySearchQuery = harvest.batchNumber;
    });
    _tabController.animateTo(1);
  }

  Future<void> _viewHarvest(InventoryReportRow batch) async {
    var match = _harvestData.harvests.where(
      (h) => h.batchNumber == batch.batchNumber,
    );

    if (match.isEmpty && _period != ReportPeriod.allTime) {
      final widened = await _repo.fetchHarvestReport(ReportPeriod.allTime);
      if (!mounted) return;
      match = widened.harvests.where((h) => h.batchNumber == batch.batchNumber);
      if (match.isNotEmpty) {
        setState(() {
          _period = ReportPeriod.allTime;
          _harvestData = widened;
        });
      }
    }

    if (match.isEmpty) {
      PostActionFeedback.error(
        context,
        AppLocalizations.of(context).reportsNoHarvestFound,
      );
      return;
    }

    setState(() {
      _harvestSearchController.text = batch.batchNumber;
      _harvestSearchQuery = batch.batchNumber;
    });
    _tabController.animateTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.reportsHarvestManagement,
            onBack: () => context.pop(),
          ),
          CachedDataNotice(
            screen: AdminReportsRepository.harvestCacheScreen(_period),
            isOnline: _isOnline,
            offlineMessage: l10n.offlineStaffBody,
          ),
          TabBar(
            controller: _tabController,
            labelColor: Theme.of(context).colorScheme.primary,
            unselectedLabelColor: cs.onSurfaceVariant,
            indicatorColor: Theme.of(context).colorScheme.primary,
            labelStyle: GoogleFonts.poppins(
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
            unselectedLabelStyle: GoogleFonts.inter(fontSize: 13),
            tabs: [
              Tab(text: l10n.reportsActivityTrendsTab),
              Tab(text: l10n.reportsBatchesStockTab),
            ],
          ),
          Expanded(
            child: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SkeletonList(),
                  )
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildActivityTab(context, l10n, cs),
                      _buildBatchesTab(context, l10n, cs),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  EdgeInsets get _tabPadding => const EdgeInsets.fromLTRB(
    AppConstants.spacingSafeH,
    AppConstants.spacingGutter,
    AppConstants.spacingSafeH,
    32,
  );

  // ─── Activity & Trends ────────────────────────────────────────────────────

  Widget _buildActivityTab(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    final contributingFarmers = _harvestData.harvests
        .map((h) => h.farmerId)
        .toSet()
        .length;

    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: _tabPadding,
        children: [
          ReportPeriodFilter(period: _period, onSelected: _setPeriod),
          const SizedBox(height: AppConstants.spacingGutter),
          ReportHeroCard(
            title: l10n.reportsHarvestOverview,
            period: _period,
            primaryStats: [
              ReportHeroStat(
                label: l10n.reportsTotalYield,
                value: formatKgTotal(_harvestData.totalYieldKg),
                previous: _previousHarvestData?.totalYieldKg,
                icon: Icons.agriculture_rounded,
                accent: AppConstants.primaryGreen,
              ),
              ReportHeroStat(
                label: l10n.reportsSold,
                value: formatKgTotal(_harvestData.soldKgInPeriod),
                previous: _previousHarvestData?.soldKgInPeriod,
                icon: Icons.sell_rounded,
                accent: AppConstants.buyerBlue,
              ),
            ],
            secondaryStats: [
              ReportHeroStat(
                label: l10n.rptHarvestEntriesStat,
                value: '${_harvestData.harvestCount}',
                icon: Icons.receipt_long_rounded,
                accent: AppConstants.amber,
              ),
              ReportHeroStat(
                label: l10n.rptContributingFarmers,
                value: '$contributingFarmers',
                icon: Icons.groups_rounded,
                accent: AppConstants.warningAmber,
              ),
            ],
            footer: _harvestData.programReceivedCount > 0
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: AppConstants.buyerBlue.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(
                        AppConstants.radiusMd,
                      ),
                      border: Border.all(
                        color: AppConstants.buyerBlue.withValues(alpha: 0.22),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppConstants.buyerBlue.withValues(
                              alpha: 0.12,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusSm,
                            ),
                          ),
                          child: const Icon(
                            Icons.volunteer_activism_rounded,
                            size: 18,
                            color: AppConstants.buyerBlue,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.rptReceivedFromPrograms,
                                style: GoogleFonts.inter(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${_harvestData.programReceivedCount} '
                                '${_harvestData.programReceivedCount == 1 ? 'record' : 'records'} · Not counted in yield',
                                style: GoogleFonts.inter(
                                  fontSize: 11,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          formatKgTotal(_harvestData.programReceivedKg),
                          style: GoogleFonts.poppins(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.buyerBlue,
                          ),
                        ),
                      ],
                    ),
                  )
                : null,
          ),
          const SizedBox(height: AppConstants.spacingSectionV),
          _buildYieldByCrop(l10n),
          if (_harvestData.cropBreakdown.isNotEmpty)
            const SizedBox(height: AppConstants.spacingSectionV),
          ReportTrendCard(
            title: l10n.reportsYieldTrend,
            values: _yieldTrend,
            valueFormatter: (v) => '${v.toStringAsFixed(0)}kg',
          ),
          const SizedBox(height: AppConstants.spacingSectionV),
          _buildHarvestsSection(context, l10n, cs),
        ],
      ),
    );
  }

  Widget _buildYieldByCrop(AppLocalizations l10n) {
    return _buildCompactCropBreakdown(
      title: l10n.reportsYieldByCrop,
      crops: _harvestData.cropBreakdown,
      totalKg: _harvestData.totalYieldKg,
      showAll: _showAllYieldCrops,
      onToggle: () => setState(() => _showAllYieldCrops = !_showAllYieldCrops),
    );
  }

  Widget _buildCompactCropBreakdown({
    required String title,
    String? subtitle,
    required List<CropStockBreakdown> crops,
    required double totalKg,
    required bool showAll,
    required VoidCallback onToggle,
  }) {
    if (crops.isEmpty) return const SizedBox.shrink();
    const limit = 5;
    final visible = showAll || crops.length <= limit
        ? crops
        : crops.take(limit).toList();
    final cs = Theme.of(context).colorScheme;

    return ReportSectionCard(
      title: title,
      icon: Icons.grass_rounded,
      subtitle: subtitle,
      child: Column(
        children: [
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0)
              Divider(height: 14, color: cs.outline.withValues(alpha: 0.10)),
            Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Text(
                    '${i + 1}.',
                    style: GoogleFonts.poppins(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    visible[i].cropName,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatKgTotal(visible[i].totalKg),
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                if (totalKg > 0) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppConstants.primaryGreen.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(
                        AppConstants.radiusFull,
                      ),
                    ),
                    child: Text(
                      '${(visible[i].totalKg / totalKg * 100).toStringAsFixed(0)}%',
                      style: GoogleFonts.inter(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: AppConstants.primaryGreen,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (crops.length > limit) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onToggle,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  showAll ? 'Show less' : 'Show all (${crops.length})',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHarvestsSection(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    final filtered = _filteredHarvests;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.reportsHarvestEntries,
                style: GoogleFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: cs.onSurface,
                ),
              ),
            ),
            if (_harvestData.harvests.isNotEmpty)
              Text(
                l10n.rptShowingCount(
                  filtered.length,
                  _harvestData.harvests.length,
                ),
                style: GoogleFonts.inter(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: AppConstants.spacingSm),
        if (_harvestData.harvests.isNotEmpty) ...[
          ReportSearchField(
            controller: _harvestSearchController,
            hint: l10n.reportsSearchHarvestsWithBatch,
            onChanged: (v) => setState(() => _harvestSearchQuery = v),
          ),
          const SizedBox(height: AppConstants.spacingSm),
          // All, then one chip per crop category that has entries in the
          // period, each with its number of entries.
          ReportFilterChips<String?>(
            options: [
              ReportFilterOption<String?>(
                null,
                l10n.reportsAll,
                count: _harvestData.harvests.length,
              ),
              for (final category in ({
                for (final h in _harvestData.harvests) h.cropCategory,
              }.toList()..sort()))
                ReportFilterOption<String?>(
                  category,
                  localizeBuiltinLabel(l10n, category),
                  count: _harvestData.harvests
                      .where((h) => h.cropCategory == category)
                      .length,
                ),
            ],
            selected: _categoryFilter,
            onSelected: (c) => setState(() => _categoryFilter = c),
          ),
          const SizedBox(height: AppConstants.spacingMd),
        ],
        if (_harvestData.harvests.isEmpty)
          ReportEmptyState(message: l10n.reportsNoHarvestsRecorded)
        else if (filtered.isEmpty)
          ReportEmptyState(message: l10n.rptNoMatches)
        else
          ...filtered.map((h) => _buildHarvestRow(context, h, l10n, cs)),
      ],
    );
  }

  Widget _buildHarvestRow(
    BuildContext context,
    HarvestReportRow harvest,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    return ReportRecordCard(
      onTap: membersAccessAllowed
          ? () => pushFarmerDetails(
              context,
              harvest.farmerId,
              tab: kFarmerDetailsHarvestTab,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  harvest.cropName,
                  style: GoogleFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: cs.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                formatQuantityUnit(harvest.quantityKg, harvest.unit),
                style: GoogleFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: cs.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${harvest.farmerName} • '
            '${DateFormat('MMM d, yyyy').format(harvest.harvestDate)}',
            style: GoogleFonts.inter(fontSize: 11, color: cs.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          // Rotten / Lost: what the Farmer reported as rotten from this harvest.
          if (harvest.hasLoss) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                ShelfLifeTag(
                  label: l10n.shelfFilterRotten,
                  color: AppConstants.errorRed,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.shelfLossLine(
                      formatQuantityUnit(harvest.spoiledKg, harvest.unit),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.rptBatchNumber(formatBatchNumber(harvest.batchNumber)),
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    color: cs.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: () => _viewBatch(harvest),
                icon: const Icon(Icons.inventory_2_outlined, size: 14),
                label: Text(
                  l10n.reportsViewBatch,
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ─── Batches & Stock ──────────────────────────────────────────────────────

  Widget _buildBatchesTab(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: _tabPadding,
        children: [
          ReportSectionCard(
            title: l10n.reportsStockOverview,
            icon: Icons.inventory_2_rounded,
            // Two rows of two equal cards. Each row has a fixed height, so
            // all four cards are the same size on every screen width.
            child: Column(
              children: [
                SizedBox(
                  height: 104,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ReportIconStatCard(
                          icon: Icons.check_circle_rounded,
                          label: l10n.rptStatusAvailable,
                          value: formatKgTotal(_inventoryData.totalAvailableKg),
                          accent: AppConstants.successGreen,
                        ),
                      ),
                      const SizedBox(width: AppConstants.spacingSm),
                      Expanded(
                        child: ReportIconStatCard(
                          icon: Icons.delete_outline_rounded,
                          label: l10n.shelfFilterRotten,
                          value: formatKgTotal(_inventoryData.totalSpoiledKg),
                          accent: AppConstants.errorRed,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSm),
                SizedBox(
                  height: 104,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ReportIconStatCard(
                          icon: Icons.bookmark_rounded,
                          label: l10n.rptCommitted,
                          value: formatKgTotal(_inventoryData.totalReservedKg),
                          accent: AppConstants.buyerBlue,
                        ),
                      ),
                      const SizedBox(width: AppConstants.spacingSm),
                      Expanded(
                        child: ReportIconStatCard(
                          icon: Icons.sell_rounded,
                          label: l10n.reportsSold,
                          value: formatKgTotal(_inventoryData.totalSoldKg),
                          accent: AppConstants.amber,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_inventoryData.lowStockCount > 0) ...[
            const SizedBox(height: AppConstants.spacingMd),
            _buildLowStockAlert(l10n),
          ],
          const SizedBox(height: AppConstants.spacingSectionV),
          _buildStockByCrop(l10n),
          if (_inventoryData.cropBreakdown.isNotEmpty)
            const SizedBox(height: AppConstants.spacingSectionV),
          _buildBatchesSection(context, l10n, cs),
        ],
      ),
    );
  }

  Widget _buildLowStockAlert(AppLocalizations l10n) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppConstants.errorRed.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(color: AppConstants.errorRed.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 16,
            color: AppConstants.errorRed,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.reportsLowStockAlert(_inventoryData.lowStockCount),
              style: GoogleFonts.inter(
                fontSize: 12,
                color: AppConstants.errorRed,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStockByCrop(AppLocalizations l10n) {
    return _buildCompactCropBreakdown(
      title: l10n.reportsStockByCrop,
      subtitle: l10n.rptStatusAvailable,
      crops: _inventoryData.cropBreakdown,
      totalKg: _inventoryData.totalAvailableKg,
      showAll: _showAllStockCrops,
      onToggle: () => setState(() => _showAllStockCrops = !_showAllStockCrops),
    );
  }

  Widget _buildBatchesSection(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    final filtered = _filteredBatches;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.reportsInventoryBatches,
                style: GoogleFonts.poppins(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                  color: cs.onSurface,
                ),
              ),
            ),
            if (_inventoryData.batches.isNotEmpty)
              Text(
                l10n.rptShowingCount(
                  filtered.length,
                  _inventoryData.batches.length,
                ),
                style: GoogleFonts.inter(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: AppConstants.spacingSm),
        if (_inventoryData.batches.isNotEmpty) ...[
          ReportSearchField(
            controller: _inventorySearchController,
            hint: l10n.reportsSearchBatches,
            onChanged: (v) => setState(() => _inventorySearchQuery = v),
          ),
          const SizedBox(height: AppConstants.spacingSm),
          ReportFilterChips<_BatchStatusFilter>(
            options: [
              for (final s in _BatchStatusFilter.values)
                ReportFilterOption(
                  s,
                  s.label(l10n),
                  count: _inventoryData.batches.where(s.matches).length,
                ),
            ],
            selected: _statusFilter,
            onSelected: (s) => setState(() => _statusFilter = s),
          ),
          const SizedBox(height: AppConstants.spacingMd),
        ],
        if (_inventoryData.batches.isEmpty)
          ReportEmptyState(message: l10n.reportsNoInventoryYet)
        else if (filtered.isEmpty)
          ReportEmptyState(message: l10n.rptNoMatches)
        else
          ...filtered.map((b) => _buildBatchRow(context, b, l10n, cs)),
      ],
    );
  }

  ({String label, Color color}) _batchStatus(
    AppLocalizations l10n,
    String status,
  ) {
    switch (status) {
      case 'low_stock':
        return (label: l10n.rptStatusLowStock, color: AppConstants.errorRed);
      case 'reserved':
        return (label: l10n.rptStatusCommitted, color: AppConstants.buyerBlue);
      case 'sold_out':
        return (label: l10n.rptStatusSoldOut, color: AppConstants.mutedSlate);
      case 'withdrawn':
        return (label: l10n.rptStatusWithdrawn, color: AppConstants.mutedBrown);
      default:
        return (
          label: l10n.rptStatusAvailable,
          color: AppConstants.successGreen,
        );
    }
  }

  Widget _buildBatchRow(
    BuildContext context,
    InventoryReportRow batch,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    final status = _batchStatus(l10n, batch.status);

    return ReportRecordCard(
      borderColor: batch.isLowStock
          ? AppConstants.errorRed.withValues(alpha: 0.3)
          : null,
      onTap: membersAccessAllowed
          ? () => pushFarmerDetails(
              context,
              batch.farmerId,
              tab: kFarmerDetailsHarvestTab,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${batch.cropName} • ${formatBatchNumber(batch.batchNumber)}',
                      style: GoogleFonts.poppins(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: cs.onSurface,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      batch.farmerName,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (batch.hasLoss)
                ReportStatusPill(
                  label: l10n.shelfFilterRotten,
                  color: AppConstants.errorRed,
                )
              else
                ReportStatusPill(label: status.label, color: status.color),
            ],
          ),
          const SizedBox(height: AppConstants.spacingMd),
          Row(
            children: [
              _batchStat(
                l10n.reportsHarvestedQty,
                formatQuantityUnit(batch.quantityKg, batch.unit),
                cs,
              ),
              _batchStat(
                l10n.rptStatusAvailable,
                formatQuantityUnit(batch.availableKg, batch.unit),
                cs,
              ),
              _batchStat(
                l10n.rptCommitted,
                formatQuantityUnit(batch.reservedKg, batch.unit),
                cs,
              ),
              _batchStat(
                l10n.reportsSold,
                formatQuantityUnit(batch.soldKg, batch.unit),
                cs,
              ),
            ],
          ),
          // Condition, the way the Farmer's Manage Inventory shows it: a Good
          // batch carries its shelf-life line; a Rotten/Lost one carries the
          // quantity that was lost.
          if (batch.isGood && (batch.shelfLife?.isTracked ?? false)) ...[
            const SizedBox(height: AppConstants.spacingSm),
            ShelfLifeLine(shelfLife: batch.shelfLife),
          ],
          if (batch.hasLoss) ...[
            const SizedBox(height: AppConstants.spacingSm),
            Row(
              children: [
                Icon(
                  Icons.delete_outline_rounded,
                  size: 14,
                  color: AppConstants.errorRed,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    l10n.shelfLossLine(
                      formatQuantityUnit(batch.spoiledKg, batch.unit),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: AppConstants.errorRed,
                    ),
                  ),
                ),
              ],
            ),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _viewHarvest(batch),
              icon: const Icon(Icons.agriculture_outlined, size: 14),
              label: Text(
                l10n.reportsViewHarvest,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.primary,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _batchStat(String label, String value, ColorScheme cs) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(fontSize: 10, color: cs.onSurfaceVariant),
          ),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              fontWeight: FontWeight.w600,
              fontSize: 11,
              color: cs.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
