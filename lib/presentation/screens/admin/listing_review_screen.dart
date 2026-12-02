import '../../widgets/view_only_banner.dart';
import '../../../data/services/staff_permission_service.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/market_types_service.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/utils/app_error_message.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../data/repositories/admin_listing_repository.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/top_bar_spacer.dart';
import '../../widgets/listing_filter_modal.dart' show ListingMarketBadge;
import '../../widgets/listing_status_badge.dart';
import '../../widgets/shelf_life_widgets.dart';
import '../../widgets/management_modal.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

class ListingReviewScreen extends StatefulWidget {
  final String listingId;
  // When true (opened from All Listings), this screen never shows the
  // Approve/Request Changes/Reject actions even for a pending listing —
  // those actions are exclusive to Pending Review. See M-marketplace-2.
  final bool readOnly;
  const ListingReviewScreen({
    super.key,
    required this.listingId,
    this.readOnly = false,
  });

  @override
  State<ListingReviewScreen> createState() => _ListingReviewScreenState();
}

class _ListingReviewScreenState extends State<ListingReviewScreen>
    with WidgetsBindingObserver {
  final _repo = AdminListingRepository();

  AdminListingModel? _listing;
  bool _isLoading = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    AppTheme.applySystemOverlay(context);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // The quantity left on a listing changes whenever an order is placed,
  // cancelled or completed (possibly on another device), so come back to the
  // current figures when the app returns to the foreground. Opening the
  // screen and pulling down to refresh also reload.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_isSaving) {
      _load(showSpinner: false);
    }
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (showSpinner) setState(() => _isLoading = true);
    final listing = await _repo.fetchListingById(widget.listingId);
    if (!mounted) return;
    setState(() {
      // A failed quiet refresh keeps what is on screen instead of blanking it.
      if (listing != null || showSpinner) _listing = listing;
      _isLoading = false;
    });
  }

  // ── Decision actions ────────────────────────────────────────────────────────

  Future<void> _confirmApprove() async {
    if (!requireManage(context, StaffModule.marketplace)) return;
    final l10n = AppLocalizations.of(context);
    bool isSaving = false;
    await showManagementModal(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          return ManagementModalShell(
            title: l10n.listingReviewApproveTitle,
            subtitle: l10n.listingReviewApproveSubtitle,
            body: Text(l10n.listingReviewApproveBody),
            footer: ManagementModalActions(
              primaryLabel: l10n.listingReviewApprovePublishAction,
              isDestructive: false,
              isLoading: isSaving,
              onPrimary: () async {
                setSheet(() => isSaving = true);
                setState(() => _isSaving = true);
                String? error;
                try {
                  await _repo.approveListing(widget.listingId);
                } catch (e) {
                  error = friendlyError(
                    l10n,
                    e,
                    null,
                    l10n.listingReviewApproveFailed,
                  );
                }
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                if (!mounted) return;
                if (error == null) {
                  _showSnack(l10n.listingReviewApprovedToast, isSuccess: true);
                  context.pop(true);
                } else {
                  setState(() => _isSaving = false);
                  _showSnack(error);
                }
              },
            ),
          );
        },
      ),
    );
  }

  void _showRejectSheet() {
    if (!requireManage(context, StaffModule.marketplace)) return;
    final l10n = AppLocalizations.of(context);
    _showNoteModal(
      title: l10n.listingReviewRejectTitle,
      hint: l10n.listingReviewRejectHint,
      actionLabel: l10n.listingReviewConfirmRejectionAction,
      isDestructive: true,
      onConfirm: (reason) =>
          _repo.rejectListing(listingId: widget.listingId, reason: reason),
      successMessage: l10n.listingReviewRejectedToast,
      failureMessage: l10n.listingReviewRejectFailed,
    );
  }

  /// Shared note-input modal for Request Changes / Reject — both need a
  /// required text reason before submitting. Mirrors the confirm-modal
  /// pattern used in AdminOrderDetailScreen's _runAction.
  Future<void> _showNoteModal({
    required String title,
    required String hint,
    required String actionLabel,
    required bool isDestructive,
    required Future<void> Function(String note) onConfirm,
    required String successMessage,
    required String failureMessage,
  }) async {
    final l10n = AppLocalizations.of(context);
    final noteCtrl = TextEditingController();
    bool isSaving = false;
    await showManagementModal(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          return ManagementModalShell(
            title: title,
            body: TextFormField(
              controller: noteCtrl,
              maxLines: 4,
              autofocus: true,
              decoration: InputDecoration(hintText: hint),
            ),
            footer: ManagementModalActions(
              primaryLabel: actionLabel,
              isDestructive: isDestructive,
              isLoading: isSaving,
              onPrimary: () async {
                if (noteCtrl.text.trim().isEmpty) {
                  AppToast.show(ctx, l10n.listingReviewEnterNote, isError: true);
                  return;
                }
                setSheet(() => isSaving = true);
                String? error;
                try {
                  await onConfirm(noteCtrl.text.trim());
                } catch (e) {
                  error = friendlyError(l10n, e, null, failureMessage);
                }
                if (!ctx.mounted) return;
                Navigator.pop(ctx);
                if (!mounted) return;
                if (error == null) {
                  _showSnack(successMessage, isSuccess: true);
                  context.pop(true);
                } else {
                  _showSnack(error);
                }
              },
            ),
          );
        },
      ),
    );
  }

  void _showSnack(String msg, {bool isSuccess = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.inter(fontSize: 13)),
        backgroundColor: isSuccess
            ? AppConstants.midGreen
            : AppConstants.charcoal,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final cs = Theme.of(context).colorScheme;

    if (_isLoading) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: Column(
          children: [
            SubPageTopBar(title: '', onBack: () => Navigator.of(context).pop()),
            const Expanded(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: SkeletonList(),
              ),
            ),
          ],
        ),
      );
    }

    if (_listing == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,

        body: Column(
          children: [
            SubPageTopBar(title: '', onBack: () => Navigator.of(context).pop()),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: cs.outline,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.listingReviewNotFound,
                      style: GoogleFonts.poppins(
                        fontSize: 15,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final listing = _listing!;
    final isPending = listing.isPending;
    final showActions = isPending && !widget.readOnly;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          // ── Scrollable content ──────────────────────────────────────
          // Actions used to be a Positioned bar pinned above the scroll
          // content — it stayed fixed on screen while everything scrolled
          // underneath it, reading as "following" the scroll rather than
          // sitting in its normal place. Moved inline at the end of the
          // list instead, same fix already applied to Buyer Listing
          // Details' cart bar.
          Column(
            children: [
              const TopBarSpacer(height: 64),
              Expanded(
                child: RefreshIndicator(
                  color: Theme.of(context).colorScheme.primary,
                  onRefresh: () => _load(showSpinner: false),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                    children: [
                      // ── Hero / listing overview ───────────────────────
                      _HeroSection(listing: listing, cs: cs, sagana: sagana),
                      const SizedBox(height: 14),

                      // ── Availability & status (placed naturally with details) ─
                      ListingStatusHeader(
                        status: listing.status,
                        remainingKg: listing.remainingKg,
                        volumeKg: listing.volumeKg,
                        unit: listing.unit,
                      ),
                      const SizedBox(height: 16),

                      // ── Pricing Analysis ──────────────────────────────
                      _SectionCard(
                        icon: Icons.payments_outlined,
                        title: l10n.listingReviewPricingAnalysisTitle,
                        cs: cs,
                        sagana: sagana,
                        child: _PricingAnalysis(listing: listing, cs: cs),
                      ),
                      const SizedBox(height: 14),

                      // ── Inventory Validation ──────────────────────────
                      _SectionCard(
                        icon: Icons.inventory_2_outlined,
                        title: l10n.listingReviewInventoryValidationTitle,
                        cs: cs,
                        sagana: sagana,
                        child: _InventoryValidation(listing: listing, cs: cs),
                      ),
                      const SizedBox(height: 14),

                      // ── Crop Roster, Harvest & Submission Details ─────
                      _SectionCard(
                        icon: Icons.eco_outlined,
                        title: AppLocalizations.of(context).lrOriginSectionTitle,
                        cs: cs,
                        sagana: sagana,
                        child: _OriginAndSubmissionDetails(
                          listing: listing,
                          cs: cs,
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ── Farmer Context ────────────────────────────────
                      _SectionCard(
                        icon: Icons.person_outlined,
                        title: l10n.listingReviewFarmerContextTitle,
                        cs: cs,
                        sagana: sagana,
                        child: _FarmerContext(listing: listing, cs: cs),
                      ),

                      // ── Existing admin notes (if any) ─────────────────
                      if (listing.adminNotes != null &&
                          listing.adminNotes!.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        _SectionCard(
                          icon: Icons.sticky_note_2_outlined,
                          title: l10n.listingReviewAdminNotesTitle,
                          cs: cs,
                          sagana: sagana,
                          child: _AdminNotesCard(
                            notes: listing.adminNotes!,
                            cs: cs,
                          ),
                        ),
                      ],

                      // ── Who did what, and when (staff only) ───────────
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: () => context.push(
                          AppRoutes.adminListingHistory,
                          extra: {
                            'listingId': listing.id,
                            'title':
                                listing.canonicalCropName ?? listing.cropName,
                          },
                        ),
                        icon: const Icon(Icons.history_rounded, size: 18),
                        label: Text(l10n.leViewHistory),
                      ),

                      // ── Decision actions (inline, scrolls with content) ─
                      if (showActions) ...[
                        const SizedBox(height: 24),
                        _ReviewActions(
                          isSaving: _isSaving,
                          onApprove: _confirmApprove,
                          onReject: _showRejectSheet,
                        ),
                      ] else if (isPending && widget.readOnly) ...[
                        const SizedBox(height: 24),
                        _ReadOnlyStatus(
                          listing: listing,
                          forcedReadOnly: true,
                          cs: cs,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),

          // ── Top App Bar ─────────────────────────────────────────────
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _TopAppBar(
              // "<Crop> Review", from the listing's own crop (the canonical
              // crop_master name when it resolved, else the name it was listed
              // under). No crop names are written in the code.
              title: l10n.listingReviewCropTitle(
                listing.canonicalCropName ?? listing.cropName,
              ),
              onBack: () => context.pop(false),
              sagana: sagana,
              cs: cs,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Top App Bar
// ─────────────────────────────────────────────────────────────────────────────

class _TopAppBar extends StatelessWidget {
  final String title;
  final VoidCallback onBack;
  final SaganaColors sagana;
  final ColorScheme cs;

  const _TopAppBar({
    required this.title,
    required this.onBack,
    required this.sagana,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    return SubPageTopBar(title: title, onBack: onBack);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Hero Section
// ─────────────────────────────────────────────────────────────────────────────

class _HeroSection extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  final SaganaColors sagana;

  const _HeroSection({
    required this.listing,
    required this.cs,
    required this.sagana,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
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
          // Photo
          ClipRRect(
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppConstants.radiusLg),
            ),
            child: Stack(
              children: [
                SizedBox(
                  height: 200,
                  width: double.infinity,
                  child: listing.listingPhotoUrl != null
                      ? Image.network(
                          listing.listingPhotoUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => _PhotoFallback(cs: cs),
                        )
                      : _PhotoFallback(cs: cs),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  listing.variety != null
                      ? '${listing.cropName} — ${listing.variety}'
                      : listing.cropName,
                  style: GoogleFonts.poppins(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.category_outlined,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Flexible(child: Text(
                          listing.cropName,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        )),
                      ],
                    ),
                    if (listing.marketType != null)
                      ListingMarketBadge(marketType: listing.marketType),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.calendar_today_outlined,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Flexible(child: Text(
                          listing.submittedLabel,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        )),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // Farmer avatar + name
                Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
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
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        listing.farmerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      fit: FlexFit.loose,
                      child: Text(
                        AppLocalizations.of(context).enhBatch(
                          (listing.id.substring(0, 8).toUpperCase()).toString(),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 11,
                          color: cs.outline,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PhotoFallback extends StatelessWidget {
  final ColorScheme cs;
  const _PhotoFallback({required this.cs});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.eco_outlined,
          size: 48,
          color: cs.outline.withValues(alpha: 0.35),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Section Card wrapper
// ─────────────────────────────────────────────────────────────────────────────

class _SectionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget child;
  final ColorScheme cs;
  final SaganaColors sagana;

  const _SectionCard({
    required this.icon,
    required this.title,
    required this.child,
    required this.cs,
    required this.sagana,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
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
          Row(
            children: [
              Icon(icon, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Flexible(child: Text(
                title,
                style: GoogleFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              )),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Pricing Analysis
// ─────────────────────────────────────────────────────────────────────────────

class _PricingAnalysis extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  const _PricingAnalysis({required this.listing, required this.cs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hasRef = listing.marketRefPricePerKg != null;
    final pct = listing.priceDiffPercent;

    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: _PriceBox(
                label: l10n.listingReviewFarmersAsking,
                price: listing.pricePerKg,
                unit: listing.unit,
                cs: cs,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _PriceBox(
                label: hasRef
                    ? l10n.listingReviewMarketRefDA
                    : l10n.listingReviewNoMarketRef,
                price: listing.marketRefPricePerKg,
                unit: listing.unit,
                cs: cs,
                muted: !hasRef,
              ),
            ),
          ],
        ),
        if (hasRef && pct != null) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: listing.isPriceWithinMarketRange
                  ? AppConstants.successGreen.withValues(alpha: 0.08)
                  : AppConstants.errorRed.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
              border: Border.all(
                color: listing.isPriceWithinMarketRange
                    ? AppConstants.successGreen.withValues(alpha: 0.25)
                    : AppConstants.errorRed.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  listing.isPriceWithinMarketRange
                      ? Icons.check_circle_rounded
                      : Icons.warning_amber_rounded,
                  size: 18,
                  color: listing.isPriceWithinMarketRange
                      ? AppConstants.successGreen
                      : AppConstants.errorRed,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    listing.isPriceWithinMarketRange
                        ? l10n.listingReviewWithinMarketRange
                        : l10n.listingReviewPriceDeviates,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: listing.isPriceWithinMarketRange
                          ? AppConstants.successGreen
                          : AppConstants.errorRed,
                    ),
                  ),
                ),
                Text(
                  '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)}%',
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: listing.isPriceWithinMarketRange
                        ? AppConstants.successGreen
                        : AppConstants.errorRed,
                  ),
                ),
              ],
            ),
          ),
        ] else if (!hasRef) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            ),
            child: Text(
              l10n.listingReviewNoMarketRefAvailable(listing.cropName),
              style: GoogleFonts.inter(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _PriceBox extends StatelessWidget {
  final String label;
  final double? price;
  final String unit;
  final ColorScheme cs;
  final bool muted;
  const _PriceBox({
    required this.label,
    this.price,
    this.unit = kDefaultUnit,
    required this.cs,
    this.muted = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 11, color: cs.outline),
          ),
          const SizedBox(height: 4),
          price != null
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      '₱${price!.toStringAsFixed(2)}',
                      style: GoogleFonts.poppins(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: muted ? cs.onSurfaceVariant : cs.onSurface,
                      ),
                    ),
                    Text(
                      '/${unitOrDefault(unit)}',
                      style: GoogleFonts.inter(fontSize: 12, color: cs.outline),
                    ),
                  ],
                )
              : Text(
                  '—',
                  style: GoogleFonts.poppins(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: cs.outline,
                  ),
                ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Inventory Validation
// ─────────────────────────────────────────────────────────────────────────────

class _InventoryValidation extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  const _InventoryValidation({required this.listing, required this.cs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hasBatch = listing.batchAvailableKg != null;
    final hasWarning = listing.hasStockWarning;

    return Column(
      children: [
        _ValidationRow(
          label: l10n.listingReviewListingQuantity,
          value: formatQuantityUnit(listing.volumeKg, listing.unit),
          cs: cs,
          valueColor: cs.onSurface,
        ),
        const SizedBox(height: 8),
        _ValidationRow(
          label: l10n.listingReviewBatchAvailable,
          value: hasBatch
              ? formatQuantityUnit(listing.batchAvailableKg!, listing.unit)
              : l10n.listingReviewNoBatchLinked,
          cs: cs,
          valueColor: hasWarning
              ? cs.error
              : (hasBatch ? AppConstants.successGreen : cs.outline),
        ),
        if (listing.priceUpdateRequired) ...[
          const SizedBox(height: 10),
          ShelfLifeNote(
            text: l10n.priceUpdateRequiredStaffNote(
              listing.priceUpdateRule!.min.toStringAsFixed(2),
              listing.priceUpdateRule!.max.toStringAsFixed(2),
              listing.priceUpdateRule!.unit,
            ),
            color: cs.error,
            icon: Icons.price_change_outlined,
          ),
        ],
        // Shelf life of the harvest being listed (never shown to Buyers).
        if (listing.batchShelfLife?.isTracked ?? false) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.shelfLifeLabel,
            value: shelfLifeStatusText(l10n, listing.batchShelfLife),
            cs: cs,
            valueColor: shelfLifeColor(
              context,
              listing.batchShelfLife!.stage,
            ),
          ),
        ],
        if (listing.isShelfUnavailable || listing.isShelfDiscounted) ...[
          const SizedBox(height: 10),
          ShelfLifeNote(
            text: listing.isShelfUnavailable
                ? l10n.shelfStaffUnavailableNote
                : l10n.shelfStaffDiscountedNote(
                    (listing.shelfLife?.preDiscountPrice ?? listing.pricePerKg)
                        .toStringAsFixed(2),
                  ),
            color: listing.isShelfUnavailable
                ? cs.error
                : AppConstants.warningAmber,
            icon: Icons.timelapse_rounded,
          ),
        ],
        if (hasBatch) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: hasWarning
                  ? 1.0
                  : (listing.volumeKg / listing.batchAvailableKg!).clamp(
                      0.0,
                      1.0,
                    ),
              minHeight: 6,
              backgroundColor: cs.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation(
                hasWarning ? cs.error : AppConstants.successGreen,
              ),
            ),
          ),
        ],
        if (hasWarning) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.errorContainer.withValues(alpha: 0.30),
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
              border: Border.all(color: cs.error.withValues(alpha: 0.20)),
            ),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: cs.error, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l10n.listingReviewQuantityExceeds(
                      formatQuantityUnit(listing.stockSurplus, listing.unit),
                    ),
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else if (hasBatch) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.successGreen.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
              border: Border.all(
                color: AppConstants.successGreen.withValues(alpha: 0.20),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_outline_rounded,
                  color: AppConstants.successGreen,
                  size: 18,
                ),
                const SizedBox(width: 10),
                // Expanded, not a bare Text: the Tagalog sentence is ~20%
                // longer than the English source and this Row had no width
                // guard, so it overflowed horizontally instead of wrapping.
                // Expanded (not Flexible+ellipsis) since this is a full
                // status message the admin needs to read in full.
                Expanded(
                  child: Text(
                    l10n.listingReviewQuantityWithinStock,
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppConstants.successGreen,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (!hasBatch) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppConstants.warningAmber.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            ),
            child: Text(
              l10n.listingReviewNoBatchLinkedNote,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _OriginAndSubmissionDetails extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  const _OriginAndSubmissionDetails({required this.listing, required this.cs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final desc = (listing.description ?? '').trim();
    final variety = (listing.variety ?? '').trim();
    final marketLabel = listing.marketType != null
        ? MarketTypes.instance.label(listing.marketType!)
        : null;

    final dateFmt = DateFormat('MMM d, y');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ValidationRow(
          label: l10n.lrCropRosterLabel,
          value: listing.canonicalCropName ?? listing.cropName,
          cs: cs,
          valueColor: cs.onSurface,
        ),
        if (listing.cropCategory != null && listing.cropCategory!.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrCategoryLabel,
            value: listing.cropCategory!,
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        if (variety.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrVarietyLabel,
            value: variety,
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        if (marketLabel != null && marketLabel.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrMarketTypeLabel,
            value: marketLabel,
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        if (listing.batchNumber != null && listing.batchNumber!.isNotEmpty) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrHarvestBatchLabel,
            value: formatBatchNumber(listing.batchNumber),
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        if (listing.harvestDate != null) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrHarvestDateLabel,
            value: dateFmt.format(listing.harvestDate!.toLocal()),
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        if (listing.harvestedQty != null) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.lrOriginalHarvestedLabel,
            value: formatQuantityUnit(listing.harvestedQty!, listing.unit),
            cs: cs,
            valueColor: cs.onSurface,
          ),
        ],
        const SizedBox(height: 8),
        _ValidationRow(
          label: l10n.lrSubmittedOnLabel,
          value: dateFmt.format(listing.createdAt.toLocal()),
          cs: cs,
          valueColor: cs.onSurface,
        ),
        if (listing.status == 'withdrawn' && listing.updatedAt != null) ...[
          const SizedBox(height: 8),
          _ValidationRow(
            label: l10n.listingStateWithdrawn,
            value: dateFmt.format(listing.updatedAt!.toLocal()),
            cs: cs,
            valueColor: AppConstants.mutedSlate,
          ),
        ],
        if (desc.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            l10n.lrFarmerDescriptionLabel,
            style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            desc,
            style: GoogleFonts.inter(
              fontSize: 12.5,
              height: 1.45,
              color: cs.onSurface,
            ),
          ),
        ],
      ],
    );
  }
}

class _ValidationRow extends StatelessWidget {
  final String label;
  final String value;
  final ColorScheme cs;
  final Color valueColor;
  const _ValidationRow({
    required this.label,
    required this.value,
    required this.cs,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    // Flexible + ellipsis: translated labels ("Dami ng Listahan", "Available
    // na Batch") run longer than the English source, and this Row (used
    // for both validation lines) has no other slack next to the value.
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(fontSize: 13, color: cs.onSurfaceVariant),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: GoogleFonts.poppins(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: valueColor,
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Farmer Context
// ─────────────────────────────────────────────────────────────────────────────

class _FarmerContext extends StatelessWidget {
  final AdminListingModel listing;
  final ColorScheme cs;
  const _FarmerContext({required this.listing, required this.cs});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        // Submission stats
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(AppConstants.radiusMd),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _StatCell(
                      value: '${listing.farmerTotalSubmissions}',
                      label: l10n.listingReviewSubmissions,
                      color: cs.onSurface,
                      cs: cs,
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 36,
                    color: cs.outline.withValues(alpha: 0.12),
                  ),
                  Expanded(
                    child: _StatCell(
                      value: '${listing.farmerApprovedCount}',
                      label: l10n.buyerOrderDetailStepApproved,
                      color: AppConstants.successGreen,
                      cs: cs,
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 36,
                    color: cs.outline.withValues(alpha: 0.12),
                  ),
                  Expanded(
                    child: _StatCell(
                      value: '${listing.farmerRejectedCount}',
                      label: l10n.farmerMgmtStatusRejectedLabel,
                      color: cs.error,
                      cs: cs,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Divider(height: 1, color: cs.outline.withValues(alpha: 0.10)),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      l10n.listingReviewApprovalRate,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${listing.farmerApprovalRate}%',
                    style: GoogleFonts.poppins(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: cs.primary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // Outstanding loan
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: listing.farmerOutstandingLoan > 0
                ? cs.errorContainer.withValues(alpha: 0.20)
                : AppConstants.successGreen.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            border: Border.all(
              color: listing.farmerOutstandingLoan > 0
                  ? cs.error.withValues(alpha: 0.20)
                  : AppConstants.successGreen.withValues(alpha: 0.20),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  l10n.listingReviewOutstandingLoan,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(fontSize: 13, color: cs.onSurface),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                listing.farmerOutstandingLoan > 0
                    ? '₱${listing.farmerOutstandingLoan.toStringAsFixed(2)}'
                    : l10n.farmerMgmtLoanNone,
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: listing.farmerOutstandingLoan > 0
                      ? cs.error
                      : AppConstants.successGreen,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatCell extends StatelessWidget {
  final String value;
  final String label;
  final Color color;
  final ColorScheme cs;
  const _StatCell({
    required this.value,
    required this.label,
    required this.color,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: GoogleFonts.poppins(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        Text(
          label,
          style: GoogleFonts.inter(fontSize: 11, color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Admin Notes Card
// ─────────────────────────────────────────────────────────────────────────────

class _AdminNotesCard extends StatelessWidget {
  final String notes;
  final ColorScheme cs;
  const _AdminNotesCard({required this.notes, required this.cs});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppConstants.warningAmber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(
          color: AppConstants.warningAmber.withValues(alpha: 0.25),
        ),
      ),
      child: Text(
        notes,
        style: GoogleFonts.inter(fontSize: 13, color: cs.onSurface),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Review Footer (for pending listings)
// ─────────────────────────────────────────────────────────────────────────────

class _ReviewActions extends StatelessWidget {
  final bool isSaving;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  const _ReviewActions({
    required this.isSaving,
    required this.onApprove,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Same two-action, stacked layout as Farmer's Submission Success
    // screen (primary action full-width on top, destructive action
    // red-outlined below) instead of the previous 3-way split with
    // Request Changes squeezed in between.
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          child: GestureDetector(
            onTap: (isSaving || !ConnectivityService.instance.isOnline)
                ? null
                : onApprove,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 15),
              decoration: BoxDecoration(
                color: isSaving
                    ? AppConstants.successGreen.withValues(alpha: 0.50)
                    : AppConstants.successGreen,
                borderRadius: BorderRadius.circular(AppConstants.radiusLg),
                boxShadow: [
                  BoxShadow(
                    color: AppConstants.successGreen.withValues(alpha: 0.25),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: isSaving
                  ? const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 8),
                        Flexible(child: Text(
                          l10n.listingReviewApproveTitle,
                          style: GoogleFonts.poppins(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        )),
                      ],
                    ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: (isSaving || !ConnectivityService.instance.isOnline)
                ? null
                : onReject,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppConstants.errorRed,
              side: BorderSide(
                color: AppConstants.errorRed.withValues(alpha: 0.50),
              ),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppConstants.radiusLg),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.cancel_outlined,
                  size: 18,
                  color: AppConstants.errorRed,
                ),
                const SizedBox(width: 8),
                Flexible(child: Text(
                  l10n.listingReviewRejectTitle,
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppConstants.errorRed,
                  ),
                )),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Read-Only Status (for approved / sold / rejected listings)
// ─────────────────────────────────────────────────────────────────────────────

class _ReadOnlyStatus extends StatelessWidget {
  final AdminListingModel listing;
  // True when this is actually a pending listing being shown without actions
  // because it was opened from All Listings (not because its status is
  // genuinely terminal), so the copy does not say "no action needed".
  final bool forcedReadOnly;
  final ColorScheme cs;

  const _ReadOnlyStatus({
    required this.listing,
    this.forcedReadOnly = false,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // The status itself is shown at the top of the screen (ListingStatusHeader);
    // this is only the note about whether anything can be done here.
    final state = listingStateOf(
      status: listing.status,
      remainingKg: listing.remainingKg,
    );
    final stateLabel = state == null
        ? listing.status
        : listingStateLabel(l10n, state);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: cs.outline.withValues(alpha: 0.15)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: cs.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              forcedReadOnly
                  ? l10n.listingReviewOpenFromPending
                  : l10n.listingReviewStatusNoAction(stateLabel.toLowerCase()),
              style: GoogleFonts.inter(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
