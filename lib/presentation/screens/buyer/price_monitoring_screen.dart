import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/l10n/localized_labels.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../data/models/price_record_model.dart';
import '../../../data/repositories/price_management_repository.dart';
import '../../../data/repositories/buyer_marketplace_repository.dart';
import '../../../data/repositories/notification_repository.dart';
import '../../../routes/app_routes.dart';
import '../../../data/services/guest_mode_service.dart';
import '../../widgets/top_bar_spacer.dart';
import '../../widgets/buyer_top_bar.dart';
import '../../widgets/guest_prompt.dart';
import '../../widgets/shared_widgets.dart';
import '../../../data/services/connectivity_service.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/price_display_widgets.dart';
import '../../widgets/listing_filter_modal.dart'
    show MarketplaceFilterBar, MarketplaceFilterOption;
import '../../widgets/skeleton.dart';
import '../../../data/services/market_types_service.dart';
import '../../../data/services/table_change_watcher.dart';

class PriceMonitoringScreen extends StatefulWidget {
  const PriceMonitoringScreen({super.key});

  @override
  State<PriceMonitoringScreen> createState() => _PriceMonitoringScreenState();
}

class _PriceMonitoringScreenState extends State<PriceMonitoringScreen> {
  final _priceRepo = PriceManagementRepository();
  final _marketRepo = BuyerMarketplaceRepository();
  final _notificationRepo = NotificationRepository();
  final _searchController = TextEditingController();

  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  List<PriceRecordModel> _latestPrices = [];
  Set<String> _listedCrops = {};
  int _unreadCount = 0;

  // ─── Exclusive inline expansion ─────────────────────────────────────────
  String? _expandedKey;
  // The crop category shown (null = All).
  String? _categoryFilter;
  List<PriceRecordModel> _trend = [];
  bool _isTrendLoading = false;
  StreamSubscription<bool>? _connectivitySub;
  TableChangeWatcher? _priceWatcher;

  String _cardKey(PriceRecordModel p) => '${p.cropId}_${p.priceType}_${p.unit}';

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged.listen((v) {
      if (mounted) setState(() => _isOnline = v);
    });
    _searchController.addListener(() => setState(() {}));
    _load();
    if (!GuestModeService.active) {
      _priceWatcher = TableChangeWatcher(
        tables: const ['price_records'],
        onChange: () {
          if (mounted) _load();
        },
      )..start();
    }
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _priceWatcher?.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    // The Buyer-visible market filter below needs the market types; a guest's
    // come from the public function and may still be loading.
    if (GuestModeService.active && MarketTypes.instance.types.isEmpty) {
      await MarketTypes.instance.loadPublic();
    }
    final results = await Future.wait([
      _priceRepo.fetchLatestPricePerCrop(),
      _marketRepo.fetchListedCropNames(),
      if (!GuestModeService.active)
        _notificationRepo.fetchUnreadCount()
      else
        Future.value(0),
    ]);
    if (!mounted) return;
    setState(() {
      _latestPrices = results[0] as List<PriceRecordModel>;
      _listedCrops = results[1] as Set<String>;
      _unreadCount = results[2] as int;
      _isLoading = false;
    });
  }

  // Separate, dedicated unread-count refresh — matches the one screen in
  // this whole set (MarketplaceBrowseScreen) that already had this
  // correctly isolated, rather than re-running the full price load just to
  // refresh a badge.
  Future<void> _loadUnreadCount() async {
    final count = await _notificationRepo.fetchUnreadCount();
    if (!mounted) return;
    setState(() => _unreadCount = count);
  }

  List<PriceRecordModel> get _filteredPrices {
    final query = _searchController.text.trim().toLowerCase();
    return _latestPrices.where((p) {
      // Buyers see Public Market prices only: a farmer-only market's prices are
      // not shown here, whatever the data layer returned.
      if (!MarketTypes.instance.isBuyerVisible(p.priceType)) return false;
      if (query.isNotEmpty && !p.cropName.toLowerCase().contains(query)) {
        return false;
      }
      return true;
    }).toList();
  }

  Future<void> _toggleExpand(PriceRecordModel price) async {
    final key = _cardKey(price);
    if (_expandedKey == key) {
      setState(() => _expandedKey = null);
      return;
    }
    setState(() {
      _expandedKey = key;
      _isTrendLoading = true;
      _trend = [];
    });
    // The trend is that crop's history in the market and unit of the card
    // tapped. A Buyer's card is always a Public Market price; the filter below
    // keeps a saved offline copy honest too.
    final priceType = price.priceType;
    final trend = (await _priceRepo.fetchTrendForCrop(
      price.cropId,
      priceType: priceType,
      unit: price.unit,
    )).where((p) => MarketTypes.instance.isBuyerVisible(p.priceType)).toList();
    // Another card may have been opened while this one was loading.
    if (!mounted || _expandedKey != key) return;
    setState(() {
      _trend = trend;
      _isTrendLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final filtered = _filteredPrices;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: Stack(
        children: [
          Column(
            children: [
              const TopBarSpacer(height: 64),
              CachedDataNotice(
                screen: 'latest_prices',
                isOnline: _isOnline,
                offlineMessage: l10n.offlineBuyerBody,
              ),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: _isLoading
                      ? const Padding(
                          padding: EdgeInsets.all(16),
                          child: SkeletonList(),
                        )
                      : Column(
                          children: [
                            _buildSearchRow(l10n),
                            const SizedBox(height: 8),
                            Expanded(
                              child: _latestPrices.isEmpty
                                  ? _buildEmptyState(l10n)
                                  : filtered.isEmpty
                                  ? _buildNoResultsState(l10n)
                                  : _buildPriceList(l10n, filtered),
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: BuyerTopBar(
              title: l10n.buyerPriceTitle,
              unreadCount: _unreadCount,
              onNotificationTap: () async {
                if (GuestModeService.active) {
                  context.promptGuest(
                    (l) => l.guestNotificationsTitle,
                    (l) => l.guestNotificationsMessage,
                    icon: Icons.notifications_none_rounded,
                  );
                  return;
                }
                await context.push(AppRoutes.buyerNotifications);
                _loadUnreadCount();
              },
              enableMenu: true,
            ),
          ),
        ],
      ),
    );
  }

  // Plain full-width search field, no separate filter-icon affordance —
  // matches Farmer's View Market Rates screen exactly, which filters only
  // by search text and the market-type chip row below.
  Widget _buildSearchRow(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingSafeH,
        8,
        AppConstants.spacingSafeH,
        0,
      ),
      child: AppTextField(
        controller: _searchController,
        label: l10n.buyerPriceSearchLabel,
        hint: l10n.buyerPriceSearchHint,
        prefixIcon: Icons.search,
      ),
    );
  }

  // A summary header (which market, how many crops, how fresh), then the
  // crops grouped under their category.
  Widget _buildPriceList(
    AppLocalizations l10n,
    List<PriceRecordModel> filtered,
  ) {
    final groups = groupPricesByCategory<PriceRecordModel>(
      filtered,
      (p) => p.cropCategory,
      l10n.buyerPriceCategoryOther,
    );
    // The chosen category, unless a search left it with no crops: then All.
    final category = groups.any((g) => g.key == _categoryFilter)
        ? _categoryFilter
        : null;
    final shown = [
      for (final group in groups)
        if (category == null || group.key == category) ...group.value,
    ];
    final markets = filtered.map((p) => p.priceType).toSet();
    final title = markets.length == 1
        ? l10n.buyerPriceHeaderTitle(MarketTypes.instance.label(markets.first))
        : l10n.buyerPriceTitle;
    final newestSource = shown.isNotEmpty ? shown : filtered;
    final newest = newestSource
        .map((p) => p.recordedAt)
        .reduce((a, b) => a.isAfter(b) ? a : b);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingSafeH,
          8,
          AppConstants.spacingSafeH,
          100,
        ),
        children: [
          PriceMarketHeader(
            title: title,
            subtitle: l10n.buyerPriceHeaderSubtitle,
            cropCount: shown.length,
            updated: AppUtils.formatRelativeTime(newest, l10n),
          ),
          const SizedBox(height: 14),
          MarketplaceFilterBar<String?>(
            options: [
              MarketplaceFilterOption<String?>(
                value: null,
                label: l10n.farmerMgmtAllFilter,
                count: filtered.length,
                color: AppConstants.primaryGreen,
              ),
              for (final group in groups)
                MarketplaceFilterOption<String?>(
                  value: group.key,
                  label: localizeBuiltinLabel(l10n, group.key),
                  count: group.value.length,
                  color: AppConstants.primaryGreen,
                ),
            ],
            selected: category,
            onSelected: (c) => setState(() {
              _categoryFilter = c;
              _expandedKey = null;
            }),
          ),
          const SizedBox(height: 14),
          for (int i = 0; i < shown.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _CropCard(
              price: shown[i],
              isExpanded: _cardKey(shown[i]) == _expandedKey,
              isListed: _listedCrops.contains(shown[i].cropName.toLowerCase()),
              trend: _trend,
              isTrendLoading: _isTrendLoading,
              onTap: () => _toggleExpand(shown[i]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(AppLocalizations l10n) {
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.trending_up_rounded,
                      size: 56,
                      color: Theme.of(
                        context,
                      ).colorScheme.outline.withValues(alpha: 0.5),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.buyerPriceEmptyTitle,
                      style: GoogleFonts.poppins(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      l10n.buyerPriceEmptyBody,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoResultsState(AppLocalizations l10n) {
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.search_off_rounded,
                      size: 48,
                      color: Theme.of(
                        context,
                      ).colorScheme.outline.withValues(alpha: 0.5),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.buyerPriceNoResultsTitle,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: () => setState(() {
                        _searchController.clear();
                        _categoryFilter = null;
                      }),
                      child: Text(
                        l10n.buyerPriceClearFilters,
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Collapsed/expanded crop card — exclusive inline expansion
// ─────────────────────────────────────────────────────────────────────────────

class _CropCard extends StatelessWidget {
  final PriceRecordModel price;
  final bool isExpanded;
  final bool isListed;
  final List<PriceRecordModel> trend;
  final bool isTrendLoading;
  final VoidCallback onTap;

  const _CropCard({
    required this.price,
    required this.isExpanded,
    required this.isListed,
    required this.trend,
    required this.isTrendLoading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return GestureDetector(
      onTap: onTap,
      child: AnimatedSize(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        child: Container(
          padding: const EdgeInsets.all(14),
          // Same flatCardDecoration Farmer's Market Rates tile uses — only the
          // expanded-state accent border is Buyer-specific (this card expands
          // in place; Farmer's pushes to a detail screen instead, so it has no
          // equivalent state to mark).
          decoration: flatCardDecoration(context).copyWith(
            border: isExpanded
                ? Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.5,
                  )
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildHeader(context, l10n),
              if (isExpanded) ...[
                const SizedBox(height: 10),
                _buildStatusTag(context, l10n),
                const SizedBox(height: 14),
                PriceTrendPanel(
                  trend: trend,
                  isLoading: isTrendLoading,
                  current: price,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // Image, crop name and freshness on the left; the price (the thing a Buyer
  // is here for) right-aligned with its change since the previous entry.
  // Every price on this screen is a Public Market price, so the card carries
  // no per-card market badge — the header above the list names the market.
  Widget _buildHeader(BuildContext context, AppLocalizations l10n) {
    final cs = Theme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        PriceCropThumb(
          imageUrl: price.cropImageUrl,
          color: MarketTypeDisplay.color(context, price.priceType),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                price.cropName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.priceUpdatedPrefix(
                  AppUtils.formatRelativeTime(price.recordedAt, l10n),
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        PriceAmountColumn(price: price),
        const SizedBox(width: 4),
        Icon(
          isExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          color: cs.outline,
          size: 22,
        ),
      ],
    );
  }

  Widget _buildStatusTag(BuildContext context, AppLocalizations l10n) {
    final color = isListed
        ? AppConstants.successGreen
        : Theme.of(context).colorScheme.outline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppConstants.radiusSm),
      ),
      child: Text(
        isListed ? l10n.buyerPriceListedTag : l10n.buyerPriceNotListedTag,
        style: GoogleFonts.inter(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
