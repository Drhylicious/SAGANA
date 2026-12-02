import 'dart:async';
import '../../../core/l10n/localized_labels.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../data/models/buyer_listing_model.dart';
import '../../../data/repositories/buyer_marketplace_repository.dart';
import '../../../data/services/cart_service.dart';
import '../../widgets/congratulations_approval_dialog.dart';
import '../../../data/repositories/notification_repository.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/top_bar_spacer.dart';
import '../../widgets/listing_filter_modal.dart'
    show MarketplaceFilterBar, MarketplaceFilterOption;
import '../../../data/services/guest_mode_service.dart';
import '../../widgets/buyer_top_bar.dart';
import '../../widgets/guest_prompt.dart';
import '../../widgets/product_card.dart';
import '../../widgets/skeleton.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/table_change_watcher.dart';
import '../../widgets/cached_data_notice.dart';

class MarketplaceBrowseScreen extends StatefulWidget {
  const MarketplaceBrowseScreen({super.key});

  @override
  State<MarketplaceBrowseScreen> createState() =>
      _MarketplaceBrowseScreenState();
}

class _MarketplaceBrowseScreenState extends State<MarketplaceBrowseScreen> {
  final _repository = BuyerMarketplaceRepository();
  final _cartService = CartService();
  final _notificationRepo = NotificationRepository();
  final _searchController = TextEditingController();

  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  List<BuyerListingModel> _allListings = [];
  String _searchQuery = '';
  String _selectedCategory = 'All';
  int _cartCount = 0;
  int _unreadCount = 0;

  static const _pageSize = 20;
  final _scrollController = ScrollController();
  int _offset = 0;
  TableChangeWatcher? _stockWatcher;
  StreamSubscription<bool>? _connectivitySub;
  bool _hasMore = true;
  bool _isLoadingMore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeShowWelcomeCongratulations(context, role: 'buyer');
    });
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((v) {
          if (mounted) setState(() => _isOnline = v);
        });
    AppEventService.instance.addListener(_onAppEvent);
    _load();
    _loadCartCount();
    _searchController.addListener(() {
      setState(
        () => _searchQuery = _searchController.text.trim().toLowerCase(),
      );
    });
    _scrollController.addListener(_onScroll);
    // Quantity left (and Sold Out listings dropping off) follows the database
    // live. The reload keeps every page already scrolled through.
    // A signed-out guest cannot read the table, so there is nothing to watch.
    if (!GuestModeService.active) {
      _stockWatcher = TableChangeWatcher(
        tables: const ['marketplace_listings'],
        onChange: () {
          if (mounted) _load(silent: true);
        },
      )..start();
    }
  }

  void _onAppEvent() {
    if (!mounted) return;
    _load(silent: true);
    _loadCartCount();
  }

  void _onScroll() {
    if (!_hasMore || _isLoadingMore) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 300) {
      _loadMore();
    }
  }

  Future<void> _loadCartCount() async {
    final count = await _cartService.itemCount();
    if (!mounted) return;
    setState(() => _cartCount = count);
  }

  Future<void> _loadUnreadCount() async {
    final count = await _notificationRepo.fetchUnreadCount();
    if (!mounted) return;
    setState(() => _unreadCount = count);
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    AppEventService.instance.removeListener(_onAppEvent);
    _stockWatcher?.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // Phase 8, item 5: fetchApprovedListings() has supported limit/offset
  // since an earlier backend-only pass (Buyer review finding 2.2), but
  // nothing called it with either until now. _load() is the initial/
  // refresh fetch — always resets back to page one.
  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _isLoading = true);
    // A quiet reload re-reads as many listings as are already on screen, so
    // the list does not jump back to the first page.
    final limit = silent && _offset > _pageSize ? _offset : _pageSize;
    final listings = await _repository.fetchApprovedListings(
      limit: limit,
      offset: 0,
    );
    if (!mounted) return;
    setState(() {
      _allListings = listings;
      _offset = listings.length;
      _hasMore = listings.length == limit;
      _isLoading = false;
    });
  }

  Future<void> _loadMore() async {
    setState(() => _isLoadingMore = true);
    final more = await _repository.fetchApprovedListings(
      limit: _pageSize,
      offset: _offset,
    );
    if (!mounted) return;
    setState(() {
      _allListings = [..._allListings, ...more];
      _offset += more.length;
      _hasMore = more.length == _pageSize;
      _isLoadingMore = false;
    });
  }

  // Only categories actually present among current listings — never a
  // filter chip that's guaranteed to return zero results.
  List<String> get _availableCategories {
    final cats =
        _allListings.map((l) => l.category).whereType<String>().toSet().toList()
          ..sort();
    return ['All', ...cats];
  }

  List<BuyerListingModel> get _filteredListings {
    return _allListings.where((l) {
      final matchesCategory =
          _selectedCategory == 'All' || l.category == _selectedCategory;
      final matchesSearch =
          _searchQuery.isEmpty ||
          l.cropName.toLowerCase().contains(_searchQuery) ||
          (l.variety?.toLowerCase().contains(_searchQuery) ?? false);
      return matchesCategory && matchesSearch;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final filtered = _filteredListings;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: Stack(
        children: [
          Column(
            children: [
              const TopBarSpacer(height: 64),
              CachedDataNotice(
                screen: BuyerMarketplaceRepository.listingsCacheScreen(
                  limit: _pageSize,
                ),
                isOnline: _isOnline,
                offlineMessage: l10n.offlineBuyerBody,
              ),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: RefreshIndicator(
                    onRefresh: _load,
                    child: CustomScrollView(
                      controller: _scrollController,
                      slivers: [
                        SliverToBoxAdapter(child: _buildHeader(l10n)),
                        if (_allListings.isNotEmpty)
                          SliverToBoxAdapter(child: _buildCategoryChips()),
                        if (_isLoading)
                          const SliverFillRemaining(
                            child: Padding(
                              padding: EdgeInsets.all(16),
                              child: SkeletonList(),
                            ),
                          )
                        else if (_allListings.isEmpty)
                          SliverFillRemaining(
                            child: _buildEmptyState(l10n, isFilterEmpty: false),
                          )
                        else if (filtered.isEmpty)
                          SliverFillRemaining(
                            child: _buildEmptyState(l10n, isFilterEmpty: true),
                          )
                        else ...[
                          _buildGrid(filtered),
                          if (_isLoadingMore)
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.symmetric(vertical: 20),
                                child: Center(
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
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
              title: l10n.buyerBrowseTitle,
              unreadCount: _unreadCount,
              // Was fire-and-forget — unreadCount was fetched once in
              // initState() and never re-fetched, so it went stale as soon
              // as a notification was read on the pushed screen, since
              // StatefulShellRoute keeps this tab's State alive rather than
              // rebuilding it on tab switches. Awaiting the push and
              // refreshing on return covers the only way this screen's own
              // read-state actually changes.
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

  Widget _buildHeader(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingSafeH,
        16,
        AppConstants.spacingSafeH,
        12,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              style: GoogleFonts.inter(fontSize: 14),
              decoration: InputDecoration(
                hintText: l10n.buyerBrowseSearchHint,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _searchQuery.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: _searchController.clear,
                      ),
                filled: true,
                fillColor: context.saganaColors.cardBackground,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 0),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _CartIconButton(
            count: _cartCount,
            onTap: () async {
              if (GuestModeService.active) {
                context.promptBuyer(
                  (l) => l.guestCartTitle,
                  (l) => l.guestCartMessage,
                  icon: Icons.shopping_cart_outlined,
                );
                return;
              }
              await context.push(AppRoutes.buyerCart);
              _loadCartCount();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChips() {
    final cats = _availableCategories;
    if (cats.length <= 1) return const SizedBox(height: 12);

    // The header already leaves 12 below the search bar, so 2 more makes the
    // 14 gap the Farmer Marketplace has; 12 here + the grid's 4 makes its 16
    // below the chips.
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 12),
      // The standard "Label (n)" chips. The list loads a page at a time, so a
      // count is the number of listings of that category loaded so far.
      child: MarketplaceFilterBar<String>(
        padding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingSafeH,
        ),
        selected: _selectedCategory,
        onSelected: (cat) => setState(() => _selectedCategory = cat),
        options: [
          for (final cat in cats)
            MarketplaceFilterOption(
              value: cat,
              label: localizeBuiltinLabel(AppLocalizations.of(context), cat),
              count: cat == 'All'
                  ? _allListings.length
                  : _allListings.where((l) => l.category == cat).length,
              color: AppConstants.primaryGreen,
            ),
        ],
      ),
    );
  }

  Widget _buildGrid(List<BuyerListingModel> listings) {
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingSafeH,
        4,
        AppConstants.spacingSafeH,
        100,
      ),
      sliver: SliverGrid(
        // Same grid as every other product screen (see ProductCard).
        gridDelegate: ProductCard.gridDelegate,
        delegate: SliverChildBuilderDelegate(
          (context, i) =>
              _ListingCard(listing: listings[i], onReturn: _loadCartCount),
          childCount: listings.length,
        ),
      ),
    );
  }

  Widget _buildEmptyState(
    AppLocalizations l10n, {
    required bool isFilterEmpty,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.storefront_outlined,
              size: 56,
              color: Theme.of(
                context,
              ).colorScheme.outline.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            Text(
              isFilterEmpty
                  ? l10n.buyerBrowseNoResultsTitle
                  : l10n.buyerBrowseEmptyTitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isFilterEmpty
                  ? l10n.buyerBrowseNoResultsBody
                  : l10n.buyerBrowseEmptyBody,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Listing Card — the shared ProductCard (same card as the Farmer Marketplace and
// the Product Sales catalog); only the data and the tap are this screen's own.
// ─────────────────────────────────────────────────────────────────────────────

class _ListingCard extends StatelessWidget {
  final BuyerListingModel listing;
  final VoidCallback? onReturn;
  const _ListingCard({required this.listing, this.onReturn});

  void _open(BuildContext context) async {
    await context.push(AppRoutes.listingDetails, extra: listing.id);
    onReturn?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final soldOut = listing.isSoldOut;
    final unavailable = listing.isUnavailable && !soldOut;

    return ProductCard(
      name: listing.displayName,
      imageUrl: listing.listingPhotoUrl,
      priceText: formatPricePerUnit(listing.pricePerKg, listing.unit),
      buyersText: l10n.catBuyers(listing.buyers),
      marketTypeText: listing.marketTypeLabel,
      availableText:
          '${formatQuantityUnit(listing.displayAvailableKg, listing.unit)} ${l10n.buyerBrowseAvailableSuffix}',
      soldText: l10n.buyerBrowseUnitsSold(
        formatQuantityUnit(listing.soldKg, listing.unit),
      ),
      soldOut: soldOut || unavailable,
      badgeLabel: soldOut
          ? l10n.buyerBrowseSoldOut
          : unavailable
          ? l10n.buyerListingUnavailable
          : listing.isLowStock
          ? l10n.buyerBrowseLowStock
          : null,
      badgeColor: (soldOut || unavailable)
          ? AppConstants.errorRed
          : AppConstants.warningAmber,
      onTap: () => _open(context),
    );
  }
}

class _CartIconButton extends StatelessWidget {
  final int count;
  final VoidCallback onTap;
  const _CartIconButton({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          icon: Icon(
            Icons.shopping_cart_outlined,
            color: Theme.of(context).colorScheme.primary,
            size: 26,
          ),
          onPressed: onTap,
        ),
        if (count > 0)
          Positioned(
            top: 6,
            right: 6,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                decoration: BoxDecoration(
                  color: AppConstants.errorRed,
                  borderRadius: BorderRadius.circular(AppConstants.radiusFull),
                  border: Border.all(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    width: 1.5,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  count > 9 ? '9+' : '$count',
                  style: GoogleFonts.inter(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
