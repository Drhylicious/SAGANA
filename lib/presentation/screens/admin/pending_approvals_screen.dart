import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../data/models/listing_edit_request_model.dart';
import '../../../data/repositories/admin_listing_repository.dart';
import '../../widgets/edit_request_widgets.dart';
import '../../../routes/app_routes.dart';
import '../../../core/utils/listing_order.dart';
import '../../widgets/choice_filter_modal.dart';
import '../../widgets/filter_icon_button.dart';
import '../../widgets/listing_filter_modal.dart'
    show MarketplaceFilterBar, MarketplaceFilterOption, ListingMarketBadge;
import '../../widgets/listing_status_badge.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/table_change_watcher.dart';
import '../../widgets/cached_data_notice.dart';

class PendingApprovalsScreen extends StatefulWidget {
  const PendingApprovalsScreen({super.key});

  @override
  State<PendingApprovalsScreen> createState() => _PendingApprovalsScreenState();
}

class _PendingApprovalsScreenState extends State<PendingApprovalsScreen>
    with WidgetsBindingObserver {
  final _repo = AdminListingRepository();
  StreamSubscription<bool>? _connectivitySub;
  final _searchCtrl = TextEditingController();

  // Fetched once (the full pending/approved/rejected outcome set), then
  // filtered entirely client-side below — switching status chips or
  // typing a search term no longer re-hits the network, matching Order
  // Management's already-smooth filtering instead of visibly reloading
  // on every tap. See M-marketplace-8.
  List<AdminListingModel> _allListings = [];

  // Farmer requests to change a PUBLISHED listing. The listing itself stays as it
  // is until one of these is approved.
  List<ListingEditRequest> _edits = [];
  // 0 = All (new listings and edited listings together, each clearly labelled),
  // 1 = New Listings, 2 = Edited Listings.
  int _tab = 0;
  // The All tab's decision chips: null | pending | approved | disapproved.
  String? _allFilter;
  // null = All; otherwise pending | approved | rejected | cancelled.
  String? _editFilter;
  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  bool _hasLoadedOnce = false;

  String _searchQuery = '';
  // null = All. The chips filter by the Manager's approval decision, whatever
  // the listing's market; a Sold Out listing was approved, so it is Approved.
  ListingApproval? _approvalFilter;
  TableChangeWatcher? _stockWatcher;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((v) {
          if (!mounted) return;
          final cameOnline = v && !_isOnline;
          setState(() => _isOnline = v);
          if (cameOnline) _load();
        });
    AppTheme.applySystemOverlay(context);
    _searchCtrl.addListener(
      () => setState(() => _searchQuery = _searchCtrl.text),
    );
    _load();
    _stockWatcher = TableChangeWatcher(
      tables: const ['marketplace_listings', 'orders', 'listing_edit_requests'],
      onChange: () {
        if (mounted) _load();
      },
    )..start();
  }

  // Reload when the app returns to the foreground so decisions made on
  // another device show up without a restart.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stockWatcher?.dispose();
    _connectivitySub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!_hasLoadedOnce) setState(() => _isLoading = true);
    final results = await Future.wait([
      _repo.fetchReviewListings(),
      _repo.fetchEditRequests(),
    ]);
    final listings = results[0] as List<AdminListingModel>;
    if (!mounted) return;
    setState(() {
      _edits = results[1] as List<ListingEditRequest>;
      _allListings = listings;
      _isLoading = false;
      _hasLoadedOnce = true;
    });
  }

  // How many listings each approval chip holds, from the loaded records.
  Map<ListingApproval, int> get _approvalCounts {
    final counts = <ListingApproval, int>{};
    for (final l in _allListings) {
      final a = listingApprovalOf(l.status);
      if (a != null) counts[a] = (counts[a] ?? 0) + 1;
    }
    return counts;
  }

  List<AdminListingModel> get _filtered {
    Iterable<AdminListingModel> list = _approvalFilter == null
        ? _allListings
        : _allListings.where(
            (l) => listingApprovalOf(l.status) == _approvalFilter,
          );
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      list = list.where(
        (l) =>
            l.cropName.toLowerCase().contains(q) ||
            l.farmerName.toLowerCase().contains(q) ||
            (l.variety?.toLowerCase().contains(q) ?? false),
      );
    }
    // Pending first, then Approved, Disapproved last; newest first inside each
    // group. Applied after the filter and the search.
    return orderForApprovals(list);
  }

  int _editCount(String? status) => status == null
      ? _edits.length
      : _edits.where((e) => e.status == status).length;

  // Waiting requests first, then the decided ones; newest first inside each.
  List<ListingEditRequest> get _filteredEdits {
    Iterable<ListingEditRequest> list = _editFilter == null
        ? _edits
        : _edits.where((e) => e.status == _editFilter);
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      list = list.where(
        (e) =>
            e.cropName.toLowerCase().contains(q) ||
            e.farmerName.toLowerCase().contains(q) ||
            (e.variety?.toLowerCase().contains(q) ?? false),
      );
    }
    int editGroup(ListingEditRequest e) {
      if (e.isPending) return 0;
      if (e.status == 'approved') return 1;
      return 2; // rejected or cancelled at the bottom
    }

    final grouped = stableGroupSort<ListingEditRequest>(list, editGroup);
    final firstDecided = grouped.indexWhere((e) => !e.isPending);
    final end = firstDecided < 0 ? grouped.length : firstDecided;
    // Pending requests: newest first, followed by approved, then rejected/cancelled.
    return [
      ...newestFirst(grouped.sublist(0, end), (e) => e.createdAt),
      ...grouped.sublist(end),
    ];
  }

  void _openListing(AdminListingModel listing) => context
      .push(
        AppRoutes.listingReview,
        // Approve / disapprove stays on the pending ones. A decided listing opens
        // read-only.
        extra: listing.isPending
            ? listing.id
            : {'listingId': listing.id, 'readOnly': true},
      )
      .then((_) => _load());

  void _openEdit(ListingEditRequest e) => context
      .push(AppRoutes.listingEditRequest, extra: e.id)
      .then((_) => _load());

  // The decision a new listing / an edit stands at, on one scale, so the All tab
  // can filter both kinds with the same chips. A cancelled edit has none.
  String? _decisionOfListing(AdminListingModel l) =>
      switch (listingApprovalOf(l.status)) {
        ListingApproval.pending => 'pending',
        ListingApproval.approved => 'approved',
        ListingApproval.disapproved => 'disapproved',
        ListingApproval.withdrawn => 'withdrawn',
        null => null,
      };

  String? _decisionOfEdit(ListingEditRequest e) => switch (e.status) {
    'pending' => 'pending',
    'approved' => 'approved',
    'rejected' => 'disapproved',
    _ => null,
  };

  bool _matchesSearch(String crop, String farmer, String? variety) {
    if (_searchQuery.isEmpty) return true;
    final q = _searchQuery.toLowerCase();
    return crop.toLowerCase().contains(q) ||
        farmer.toLowerCase().contains(q) ||
        (variety?.toLowerCase().contains(q) ?? false);
  }

  int _allCount(String? decision) {
    if (decision == null) return _allListings.length + _edits.length;
    return _allListings.where((l) => _decisionOfListing(l) == decision).length +
        _edits.where((e) => _decisionOfEdit(e) == decision).length;
  }

  Widget _allSection(
    AppLocalizations l10n,
    ColorScheme cs,
    SaganaColors sagana,
  ) {
    // Pending (0) -> Approved (1) -> Disapproved (2) -> Withdrawn (3), newest first inside each group.
    int groupOfDecision(String? d) {
      if (d == 'pending') return 0;
      if (d == 'disapproved') return 2;
      if (d == 'withdrawn') return 3;
      return 1;
    }

    final entries =
        <({int group, DateTime at, Widget Function() card})>[
          for (final l in _allListings)
            if ((_allFilter == null || _decisionOfListing(l) == _allFilter) &&
                _matchesSearch(l.cropName, l.farmerName, l.variety))
              (
                group: groupOfDecision(_decisionOfListing(l)),
                at: l.createdAt,
                card: () => _PendingListingCard(
                  listing: l,
                  cs: cs,
                  sagana: sagana,
                  onTap: () => _openListing(l),
                ),
              ),
          for (final e in _edits)
            if ((_allFilter == null || _decisionOfEdit(e) == _allFilter) &&
                _matchesSearch(e.cropName, e.farmerName, e.variety))
              (
                group: e.status == 'cancelled'
                    ? 2
                    : groupOfDecision(_decisionOfEdit(e)),
                at: e.createdAt,
                card: () => _EditRequestCard(
                  request: e,
                  cs: cs,
                  sagana: sagana,
                  onTap: () => _openEdit(e),
                ),
              ),
        ]..sort((a, b) {
          final byGroup = a.group.compareTo(b.group);
          if (byGroup != 0) return byGroup;
          return b.at.compareTo(a.at);
        });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarketplaceFilterBar<String?>(
          selected: _allFilter,
          onSelected: (v) => setState(() => _allFilter = v),
          options: [
            MarketplaceFilterOption(
              value: null,
              label: l10n.farmerMgmtAllFilter,
              count: _allCount(null),
              color: cs.primary,
            ),
            MarketplaceFilterOption(
              value: 'pending',
              label: l10n.listingFilterPending,
              count: _allCount('pending'),
              color: AppConstants.warningAmber,
            ),
            MarketplaceFilterOption(
              value: 'approved',
              label: l10n.listingStateApproved,
              count: _allCount('approved'),
              color: AppConstants.successGreen,
            ),
            MarketplaceFilterOption(
              value: 'disapproved',
              label: l10n.listingStateDisapproved,
              count: _allCount('disapproved'),
              color: AppConstants.errorRed,
            ),
            MarketplaceFilterOption(
              value: 'withdrawn',
              label: l10n.listingStateWithdrawn,
              count: _allCount('withdrawn'),
              color: AppConstants.mutedSlate,
            ),
          ],
        ),
        const SizedBox(height: 20),
        if (entries.isEmpty)
          _EmptyPendingState(
            cs: cs,
            sagana: sagana,
            hasActiveFilter: _searchQuery.isNotEmpty || _allFilter != null,
          )
        else
          for (final e in entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: e.card(),
            ),
      ],
    );
  }

  // The kind of approval shown: All, New Listings or Edited Listings. It sits behind the
  // filter button beside the search bar, the same way Order Management filters by source.
  Future<void> _openFilter() async {
    final l10n = AppLocalizations.of(context);
    final result = await showChoiceFilterModal<int>(
      context,
      title: l10n.paFilterTitle,
      subtitle: l10n.paFilterSubtitle,
      sectionLabel: l10n.paFilterType,
      selected: _tab,
      resetTo: 0,
      choices: [
        FilterChoice<int>(
          0,
          '${l10n.lePendingTabAll} (${_allListings.length + _edits.length})',
        ),
        FilterChoice<int>(
          1,
          '${l10n.lePendingTabNew} (${_allListings.length})',
        ),
        FilterChoice<int>(2, '${l10n.lePendingTabEdits} (${_edits.length})'),
      ],
    );
    if (result != null && mounted) setState(() => _tab = result.value);
  }

  Widget _editRequestsSection(
    AppLocalizations l10n,
    ColorScheme cs,
    SaganaColors sagana,
  ) {
    final list = _filteredEdits;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MarketplaceFilterBar<String?>(
          selected: _editFilter,
          onSelected: (v) => setState(() => _editFilter = v),
          options: [
            MarketplaceFilterOption(
              value: null,
              label: l10n.farmerMgmtAllFilter,
              count: _editCount(null),
              color: cs.primary,
            ),
            for (final s in const [
              'pending',
              'approved',
              'rejected',
              'cancelled',
            ])
              MarketplaceFilterOption(
                value: s,
                label: editRequestStatusLabel(l10n, s),
                count: _editCount(s),
                color: editRequestStatusColor(s),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (list.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
            decoration: BoxDecoration(
              color: sagana.cardBackground,
              borderRadius: BorderRadius.circular(AppConstants.radiusLg),
              border: Border.all(color: cs.outline.withValues(alpha: 0.10)),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  size: 48,
                  color: cs.outline.withValues(alpha: 0.40),
                ),
                const SizedBox(height: 12),
                Text(
                  l10n.leEmptyEdits,
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ],
            ),
          )
        else
          ...list.map(
            (e) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _EditRequestCard(
                request: e,
                cs: cs,
                sagana: sagana,
                onTap: () => _openEdit(e),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          _TopBar(sagana: sagana, cs: cs),
          CachedDataNotice(
            screen: 'listings_all_all_all_all',
            isOnline: _isOnline,
            offlineMessage: AppLocalizations.of(
              context,
            ).offlineFeaturesUnavailable,
          ),
          Expanded(
            child: RefreshIndicator(
              color: Theme.of(context).colorScheme.primary,
              onRefresh: _load,
              child: _isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(16),
                      child: SkeletonList(),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                      children: [
                        // Search, and the shared filter button beside it (All, New Listings or
                        // Edited Listings): the same design as Order Management. A Farmer's change
                        // to a published listing is a different decision from approving a brand-new
                        // listing, so they can be shown apart.
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                decoration: InputDecoration(
                                  hintText: l10n.marketplaceSearchHint,
                                  prefixIcon: const Icon(Icons.search_rounded),
                                  suffixIcon: _searchQuery.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            size: 18,
                                          ),
                                          onPressed: () => _searchCtrl.clear(),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilterIconButton(
                              buttonKey: const Key('approvalFilterButton'),
                              dotKey: const Key('approvalFilterDot'),
                              semanticLabel: l10n.paFilterTitle,
                              active: _tab != 0,
                              onTap: _openFilter,
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        if (_tab == 0)
                          _allSection(l10n, cs, sagana)
                        else if (_tab == 2)
                          _editRequestsSection(l10n, cs, sagana)
                        else ...[
                          // ── Approval chips — instant, client-side switching ──
                          MarketplaceFilterBar<ListingApproval?>(
                            selected: _approvalFilter,
                            onSelected: (v) =>
                                setState(() => _approvalFilter = v),
                            options: [
                              MarketplaceFilterOption(
                                value: null,
                                label: l10n.farmerMgmtAllFilter,
                                count: _allListings.length,
                                color: cs.primary,
                              ),
                              for (final a in const [
                                ListingApproval.pending,
                                ListingApproval.approved,
                                ListingApproval.disapproved,
                                ListingApproval.withdrawn,
                              ])
                                MarketplaceFilterOption(
                                  value: a,
                                  label: switch (a) {
                                    ListingApproval.pending =>
                                      l10n.listingFilterPending,
                                    ListingApproval.approved =>
                                      l10n.listingStateApproved,
                                    ListingApproval.disapproved =>
                                      l10n.listingStateDisapproved,
                                    ListingApproval.withdrawn =>
                                      l10n.listingStateWithdrawn,
                                  },
                                  count: _approvalCounts[a] ?? 0,
                                  color: listingApprovalColor(context, a),
                                ),
                            ],
                          ),
                          const SizedBox(height: 20),

                          // ── List / empty state ────────────────────────────
                          if (_filtered.isEmpty)
                            _EmptyPendingState(
                              cs: cs,
                              sagana: sagana,
                              hasActiveFilter:
                                  _searchQuery.isNotEmpty ||
                                  _approvalFilter != null,
                            )
                          else
                            ..._filtered.map(
                              (listing) => Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: _PendingListingCard(
                                  listing: listing,
                                  cs: cs,
                                  sagana: sagana,
                                  onTap: () => _openListing(listing),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Top App Bar ──────────────────────────────────────────────────────────────
class _TopBar extends StatelessWidget {
  final SaganaColors sagana;
  final ColorScheme cs;
  const _TopBar({required this.sagana, required this.cs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SubPageTopBar(
      title: l10n.pendingApprovalsTitle,
      onBack: () => context.pop(),
    );
  }
}

// ─── Pending Listing Card ─────────────────────────────────────────────────────
class _PendingListingCard extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  final SaganaColors sagana;
  final VoidCallback onTap;

  const _PendingListingCard({
    required this.listing,
    required this.cs,
    required this.sagana,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final card = Container(
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: cs.outline.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 8),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (listing.listingPhotoUrl != null)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppConstants.radiusLg),
              ),
              child: AspectRatio(
                aspectRatio: 16 / 7,
                child: Image.network(
                  listing.listingPhotoUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                      _PhotoPlaceholder(cs: cs, cropName: listing.cropName),
                ),
              ),
            )
          else
            ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(AppConstants.radiusLg),
              ),
              child: _PhotoPlaceholder(cs: cs, cropName: listing.cropName),
            ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        listing.variety != null
                            ? '${listing.cropName} — ${listing.variety}'
                            : listing.cropName,
                        style: GoogleFonts.poppins(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    ListingStatusBadge.forApproval(
                      context,
                      status: listing.status,
                    ),
                  ],
                ),
                // Market and stock pills wrap onto their own line, so the
                // title and the approval badge never get squeezed on a
                // narrow phone.
                if (listing.marketType != null || listing.hasStockWarning) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (listing.marketType != null)
                        ListingMarketBadge(marketType: listing.marketType),
                      if (listing.hasStockWarning)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: cs.errorContainer.withValues(alpha: 0.50),
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusFull,
                            ),
                          ),
                          child: Text(
                            AppLocalizations.of(context).enhStock107,
                            style: GoogleFonts.inter(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: cs.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppConstants.primaryContainer,
                      ),
                      child: Center(
                        child: Text(
                          listing.farmerName.isNotEmpty
                              ? listing.farmerName[0].toUpperCase()
                              : 'F',
                          style: GoogleFonts.poppins(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        listing.farmerName,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: cs.onSurface,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      listing.submittedLabel,
                      style: GoogleFonts.inter(fontSize: 11, color: cs.outline),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Was a Row with a Spacer pushing _PriceIndicator to the far
                // right — on a narrow card, the two fixed-width _InfoChips
                // plus the indicator's own text ("X.X% vs market") could
                // together exceed the available width with nothing able to
                // shrink, overflowing past the edge. Wrap lets the indicator
                // drop to a second line instead of being clipped.
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _InfoChip(
                      icon: Icons.payments_outlined,
                      label: formatPricePerUnit(
                        listing.pricePerKg,
                        listing.unit,
                      ),
                      cs: cs,
                    ),
                    _InfoChip(
                      icon: Icons.scale_outlined,
                      label: listingQuantityLabel(
                        l10n,
                        status: listing.status,
                        remainingKg: listing.remainingKg,
                        volumeKg: listing.volumeKg,
                        unit: listing.unit,
                      ),
                      cs: cs,
                    ),
                    if (listing.priceDiffPercent != null)
                      _PriceIndicator(listing: listing, cs: cs),
                  ],
                ),
                const SizedBox(height: 12),
                Divider(height: 1, color: cs.outline.withValues(alpha: 0.10)),
                const SizedBox(height: 12),
                // Quick-Approve removed — approval now only happens inside
                // Listing Review, where the admin has the full pricing/
                // stock/farmer context in front of them before deciding.
                // Review is the one remaining action, full width.
                SizedBox(
                  width: double.infinity,
                  child: GestureDetector(
                    onTap: onTap,
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      decoration: BoxDecoration(
                        border: Border.all(color: cs.primary),
                        borderRadius: BorderRadius.circular(
                          AppConstants.radiusMd,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            listing.isPending
                                ? Icons.rate_review_outlined
                                : Icons.visibility_outlined,
                            size: 16,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 6),
                          Flexible(child: Text(
                            listing.isPending
                                ? l10n.pendingApprovalsReviewAction
                                : l10n.listingApprovalsViewDetails,
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          )),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return SoldOutGrey(
      active: listing.isRejected,
      child: Opacity(
        opacity: listing.isRejected ? 0.65 : 1.0,
        child: GestureDetector(
          onTap: onTap,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (listing.hasStockWarning)
                ClipRRect(
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(AppConstants.radiusLg),
                  ),
                  child: Container(width: 4, color: cs.error),
                ),
              Expanded(child: card),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhotoPlaceholder extends StatelessWidget {
  final ColorScheme cs;
  final String cropName;
  const _PhotoPlaceholder({required this.cs, required this.cropName});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 100,
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.eco_outlined,
              size: 32,
              color: cs.outline.withValues(alpha: 0.40),
            ),
            const SizedBox(height: 4),
            Text(
              cropName,
              style: GoogleFonts.inter(fontSize: 11, color: cs.outline),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final ColorScheme cs;
  const _InfoChip({required this.icon, required this.label, required this.cs});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppConstants.radiusSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: cs.onSurfaceVariant),
          const SizedBox(width: 4),
          Flexible(child: Text(
            label,
            style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          )),
        ],
      ),
    );
  }
}

class _PriceIndicator extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  const _PriceIndicator({required this.listing, required this.cs});

  @override
  Widget build(BuildContext context) {
    final pct = listing.priceDiffPercent!;
    final isBelow = pct < 0;
    final color = listing.isPriceWithinMarketRange
        ? AppConstants.successGreen
        : cs.error;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          isBelow ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
          size: 14,
          color: color,
        ),
        Flexible(child: Text(
          AppLocalizations.of(
            context,
          ).enhVsMarket((pct.abs().toStringAsFixed(1)).toString()),
          style: GoogleFonts.inter(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        )),
      ],
    );
  }
}

// ─── Empty State ──────────────────────────────────────────────────────────────
class _EmptyPendingState extends StatelessWidget {
  final ColorScheme cs;
  final SaganaColors sagana;
  final bool hasActiveFilter;
  const _EmptyPendingState({
    required this.cs,
    required this.sagana,
    this.hasActiveFilter = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: cs.outline.withValues(alpha: 0.10)),
      ),
      child: Column(
        children: [
          Icon(
            hasActiveFilter
                ? Icons.search_off_rounded
                : Icons.check_circle_outline_rounded,
            size: 48,
            color: (hasActiveFilter ? cs.outline : AppConstants.successGreen)
                .withValues(alpha: 0.40),
          ),
          const SizedBox(height: 14),
          Text(
            hasActiveFilter
                ? l10n.marketplaceNoListingsFiltered
                : l10n.pendingApprovalsAllCaughtUp,
            style: GoogleFonts.poppins(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            hasActiveFilter
                ? l10n.offerCoopTryDifferentFilter
                : l10n.pendingApprovalsNoneWaiting,
            style: GoogleFonts.inter(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

// ─── Edit Request Card ────────────────────────────────────────────────────────
// A Farmer's proposed change to a published listing: what would change, in one
// glance (old → new), without opening it.
class _EditRequestCard extends StatelessWidget {
  final ListingEditRequest request;
  final ColorScheme cs;
  final SaganaColors sagana;
  final VoidCallback onTap;

  const _EditRequestCard({
    required this.request,
    required this.cs,
    required this.sagana,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final r = request;
    final unit = r.unit;
    final name = (r.variety ?? '').trim().isEmpty
        ? r.cropName
        : '${r.cropName} — ${r.variety}';
    final when = DateFormat.yMMMd(
      Localizations.localeOf(context).toString(),
    ).add_jm();

    Widget change(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: GoogleFonts.inter(fontSize: 12.5, color: cs.onSurface),
            ),
          ),
        ],
      ),
    );

    final changes = <Widget>[
      if (r.changesQuantity)
        change(
          Icons.scale_outlined,
          l10n.wfDetailQuantity(
            formatQuantityUnit(r.shownQuantity, unit),
            formatQuantityUnit(r.proposedQuantity, unit),
          ),
        ),
      if (r.changesPrice)
        change(
          Icons.payments_outlined,
          l10n.wfDetailPrice(
            formatPricePerUnit(r.shownPrice, unit),
            formatPricePerUnit(r.proposedPrice, unit),
          ),
        ),
      if (r.changesDescription)
        change(Icons.notes_rounded, l10n.wfDetailDescription),
      if (r.changesPhoto)
        change(Icons.photo_camera_outlined, l10n.wfDetailPhoto),
    ];

    final isDisapproved = r.status == 'rejected';
    final photoUrl = (r.proposedPhotoUrl ?? '').trim().isNotEmpty
        ? r.proposedPhotoUrl
        : (r.currentPhotoUrl ?? '').trim().isNotEmpty
            ? r.currentPhotoUrl
            : r.originalPhotoUrl;
    final farmerInitial = r.farmerName.trim().isNotEmpty
        ? r.farmerName.trim()[0].toUpperCase()
        : '?';

    return SoldOutGrey(
      active: isDisapproved,
      child: Opacity(
        opacity: isDisapproved ? 0.65 : 1.0,
        child: Container(
          decoration: BoxDecoration(
            color: sagana.cardBackground,
            borderRadius: BorderRadius.circular(AppConstants.radiusLg),
            border: Border.all(color: cs.outline.withValues(alpha: 0.10)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (photoUrl != null && photoUrl.trim().isNotEmpty)
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppConstants.radiusLg),
                  ),
                  child: AspectRatio(
                    aspectRatio: 16 / 7,
                    child: Image.network(
                      photoUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) =>
                          _PhotoPlaceholder(cs: cs, cropName: r.cropName),
                    ),
                  ),
                )
              else
                ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppConstants.radiusLg),
                  ),
                  child: _PhotoPlaceholder(cs: cs, cropName: r.cropName),
                ),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ListingStatusBadge.forApproval(
                          context,
                          status: r.status,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppConstants.buyerBlue.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.edit_note_rounded,
                            size: 13,
                            color: AppConstants.buyerBlue,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.leEditRequestBadge,
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppConstants.buyerBlue,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 11,
                          backgroundColor: cs.primary,
                          child: Text(
                            farmerInitial,
                            style: GoogleFonts.poppins(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: cs.onPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            r.farmerName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        Text(
                          when.format(r.createdAt),
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            color: cs.outline,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _InfoChip(
                          icon: Icons.payments_outlined,
                          label: formatPricePerUnit(r.proposedPrice, unit),
                          cs: cs,
                        ),
                        _InfoChip(
                          icon: Icons.scale_outlined,
                          label: formatQuantityUnit(r.proposedQuantity, unit),
                          cs: cs,
                        ),
                      ],
                    ),
                    if (changes.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      ...changes,
                    ],
                    const SizedBox(height: 12),
                    Divider(
                      height: 1,
                      color: cs.outline.withValues(alpha: 0.10),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: GestureDetector(
                        onTap: onTap,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusMd,
                            ),
                            border: Border.all(
                              color: cs.primary.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                r.isPending
                                    ? Icons.rate_review_outlined
                                    : Icons.visibility_outlined,
                                size: 17,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                r.isPending
                                    ? l10n.pendingApprovalsReviewAction
                                    : l10n.listingApprovalsViewDetails,
                                style: GoogleFonts.poppins(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
