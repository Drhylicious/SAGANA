import 'dart:async';
import '../../../core/theme/sagana_colors.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../data/models/shelf_life_model.dart';
import '../../../data/repositories/shelf_life_repository.dart';
import '../../widgets/shelf_life_widgets.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/utils/db_error_utils.dart';
import '../../../core/utils/listing_edit_utils.dart';
import '../../../core/utils/navigation_utils.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../data/models/inventory_batch_model.dart';
import '../../../data/models/listing_edit_request_model.dart';
import '../../../data/models/marketplace_listing_model.dart';
import '../../../data/repositories/inventory_repository.dart';
import '../../../data/repositories/listing_repository.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/server_only.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/edit_request_widgets.dart';
import '../../widgets/listing_status_badge.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/top_bar_spacer.dart';

/// Farmer > Listing > Edit Listing.
///
/// A Farmer can change the quantity, asking price and description of their own
/// listing while it is Pending Approval or Available (approved with quantity
/// left). Nothing else is editable: the crop and the unit are fixed (the unit is
/// the one recorded on the harvest), and the listing photo is always the Farmer's
/// Crop Roster photo, so it is shown here but never changed.
///
/// A listing still Pending Approval is updated directly. A PUBLISHED listing is
/// never updated live: the edit is submitted for the Manager / Officer to approve
/// (`request_listing_edit`), and buyers keep seeing the listing exactly as it is
/// until then. This form checks the same rules as the database first so the
/// Farmer gets a plain answer, and bounds the quantity to what the batch can give.
class EditListingScreen extends StatefulWidget {
  final MarketplaceListingModel listing;
  const EditListingScreen({super.key, required this.listing});

  @override
  State<EditListingScreen> createState() => _EditListingScreenState();
}

class _EditListingScreenState extends State<EditListingScreen> {
  final _listingRepo = ListingRepository();
  final _inventoryRepo = InventoryRepository();

  late MarketplaceListingModel _listing;
  final _quantityController = TextEditingController();
  final _priceController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _quantityFocus = FocusNode();
  final _priceFocus = FocusNode();

  InventoryBatchModel? _batch;
  ListingPriceRule? _priceRule;

  /// The open edit request for this listing, if there is one (approved listings only).
  ListingEditRequest? _pending;
  bool _loading = true;
  bool _saving = false;
  bool _isOnline = ConnectivityService.instance.isOnline;
  StreamSubscription<bool>? _connectivitySub;

  String get _unit => unitOrDefault(_listing.unit);

  /// What buyers have already ordered. The new quantity must stay above it.
  double get _ordered =>
      roundQuantity(_listing.volumeKg - _listing.remainingKg);

  /// The most the listing can become: today's quantity plus what the batch still
  /// has free. Null until the batch has loaded (the database decides then).
  double? get _maxQuantity => _batch == null
      ? null
      : roundQuantity(_listing.volumeKg + _batch!.availableKg);

  /// A published listing is changed only through a request that a Manager or
  /// Officer approves; a listing still waiting for approval is edited directly.
  bool get _requestMode => _listing.isLive;

  bool get _editable =>
      _listing.isPending ||
      (_listing.isLive && _listing.remainingKg > 0 && _pending == null);

  @override
  void initState() {
    super.initState();
    _listing = widget.listing;
    _fillFrom(_listing);
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged.listen((online) {
      if (mounted) setState(() => _isOnline = online);
    });
    for (final pair in [
      (_quantityFocus, _quantityController),
      (_priceFocus, _priceController),
    ]) {
      pair.$1.addListener(() {
        if (pair.$1.hasFocus && pair.$2.text.isNotEmpty) {
          pair.$2.selection = TextSelection(
            baseOffset: 0,
            extentOffset: pair.$2.text.length,
          );
        }
      });
    }
    _load();
  }

  void _fillFrom(MarketplaceListingModel l) {
    _quantityController.text = formatQuantity(l.volumeKg);
    _priceController.text = l.pricePerKg.toStringAsFixed(2);
    _descriptionController.text = l.description ?? '';
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _quantityController.dispose();
    _priceController.dispose();
    _descriptionController.dispose();
    _quantityFocus.dispose();
    _priceFocus.dispose();
    super.dispose();
  }

  /// Starts from the live listing and batch, not the copy the list was holding:
  /// orders may have come in, or the Manager may have acted, since it opened.
  Future<void> _load() async {
    final fresh = await _listingRepo.fetchListing(widget.listing.id);
    ListingEditRequest? pending;
    if ((fresh ?? widget.listing).isLive) {
      final requests = await _listingRepo.fetchMyEditRequests(
        widget.listing.id,
      );
      for (final r in requests) {
        if (r.isPending) pending = r;
      }
    }
    InventoryBatchModel? batch;
    final batchId = (fresh ?? widget.listing).inventoryBatchId;
    if (batchId != null) batch = await _inventoryRepo.fetchBatchById(batchId);
    // The price rule from Price Management (and, for a listing carrying the
    // shelf-life discount, the lower limit that goes with it).
    final rule = batchId == null
        ? null
        : await ShelfLifeRepository().fetchPriceRule(
            batchId,
            listingId: widget.listing.id,
          );
    if (!mounted) return;
    setState(() {
      _priceRule = rule;
      if (fresh != null) {
        _listing = fresh;
        _fillFrom(fresh);
      }
      // If a fixed reference price is active, sync the locked field to the
      // live reference price instead of trapping an outdated asking price.
      if (rule != null && rule.isLocked) {
        _priceController.text = rule.max.toStringAsFixed(2);
      }
      _batch = batch;
      _pending = pending;
      _loading = false;
    });
  }

  String _problemText(AppLocalizations l, ListingEditProblem problem) {
    switch (problem) {
      case ListingEditProblem.quantity:
        return quantityErrorText(
              _quantityController.text,
              max: _maxQuantity ?? kMaxQuantity,
              unit: _unit,
              label: AppLocalizations.of(context).issueLoanQuantity,
            ) ??
            AppLocalizations.of(context).retQtyInvalid;
      case ListingEditProblem.quantityNotAboveOrdered:
        return l.editListingQtyTooLow(formatQuantityUnit(_ordered, _unit));
      case ListingEditProblem.price:
        return priceErrorText(
              _priceController.text,
              label: AppLocalizations.of(context).enhAskingPrice,
            ) ??
            AppLocalizations.of(context).enhEnterAValidAskingPrice;
      case ListingEditProblem.description:
        return l.editListingDescriptionRequired;
    }
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    if (_saving) return;
    if (!ConnectivityService.instance.isOnline) {
      AppToast.show(context, l.editListingOffline, isError: true);
      return;
    }

    final result = checkListingEdit(
      quantityText: _quantityController.text,
      priceText: _priceController.text,
      description: _descriptionController.text,
      orderedQuantity: _ordered,
      maxQuantity: _maxQuantity,
    );
    if (!result.isValid) {
      AppToast.show(context, _problemText(l, result.problem!), isError: true);
      return;
    }
    if (!listingEditChanged(
      quantity: result.quantity!,
      price: result.price!,
      description: result.description!,
      currentQuantity: _listing.volumeKg,
      currentPrice: _listing.pricePerKg,
      currentDescription: _listing.description,
    )) {
      AppToast.show(context, l.editListingNoChanges);
      return;
    }
    // A changed price must follow the Price Management rule (the database
    // refuses it too). An unchanged price is never re-checked.
    final rule = _priceRule;
    final priceChanged =
        (result.price! * 100).round() != (_listing.pricePerKg * 100).round();
    if (rule != null && priceChanged && !rule.allows(result.price!)) {
      AppToast.show(context, listingPriceRuleText(context, rule), isError: true);
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    if (_requestMode) {
      await _sendRequest(l, result);
      return;
    }
    try {
      await _listingRepo.updateListing(
        listingId: _listing.id,
        quantity: result.quantity!,
        pricePerUnit: result.price!,
        description: result.description!,
      );
      if (!mounted) return;
      AppToast.show(context, l.editListingSaved);
      context.popRoute(true);
    } on ServerOnlyException {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.show(context, l.editListingOffline, isError: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      // The database's own sentence ("Not enough available quantity in this
      // batch.", "This listing is sold out ...") is written for the reader.
      final readable = readableDatabaseMessage(e);
      AppToast.show(context, readable ?? l.editListingFailed, isError: true);
    }
  }

  /// A published listing: the edit is submitted to the Manager / Officer. The
  /// live listing is not changed and no stock moves until they approve it.
  Future<void> _sendRequest(
    AppLocalizations l,
    ListingEditResult result,
  ) async {
    try {
      await _listingRepo.requestEdit(
        listingId: _listing.id,
        quantity: result.quantity!,
        pricePerUnit: result.price!,
        description: result.description!,
      );
      if (!mounted) return;
      AppToast.show(context, l.leRequestSent);
      context.popRoute(true);
    } on ServerOnlyException {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.show(context, l.editListingOffline, isError: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.show(
        context,
        readableDatabaseMessage(e) ?? l.leRequestFailed,
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: context.saganaColors.scaffoldBackground,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Column(
            children: [
              const TopBarSpacer(height: 72),
              if (!_isOnline) OfflineStatusCard(message: l.editListingOffline),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _notice(l),
                            const SizedBox(height: 16),
                            if (_editable) _form(l) else _notEditable(l),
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
            child: FarmerTopBar(
              title: l.editListingTitle,
              onBack: () => Navigator.of(context).pop(),
              hideProfileAvatar: true,
              onProfileTap: () {},
              onNotificationTap: () {},
              showNotificationButton: false,
            ),
          ),
        ],
      ),
    );
  }

  Widget _notice(AppLocalizations l) {
    final approved = _listing.isLive;
    final color = approved
        ? AppConstants.successGreen
        : AppConstants.warningAmber;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: color.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            approved
                ? Icons.check_circle_outline_rounded
                : Icons.hourglass_top_rounded,
            color: color,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              approved ? l.editListingApprovedNote : l.editListingPendingNote,
              style: GoogleFonts.inter(
                fontSize: 12,
                height: 1.4,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _notEditable(AppLocalizations l) {
    if (_pending != null) {
      return EditRequestNotice(
        text: '${l.lePendingBannerTitle}. ${l.lePendingBannerBody}',
      );
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: flatCardDecoration(context),
      child: Text(
        l.editListingNotEditable,
        style: GoogleFonts.inter(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _form(AppLocalizations l) {
    final qty = double.tryParse(_quantityController.text.trim()) ?? 0;
    final price = double.tryParse(_priceController.text.trim()) ?? 0;
    final max = _maxQuantity;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: flatCardDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(l.editListingFieldProduct),
          const SizedBox(height: 8),
          _locked(_listing.displayName),
          const SizedBox(height: 6),
          Text(
            l.editListingCropLocked,
            style: GoogleFonts.inter(
              fontSize: 11,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label(l.editListingFieldQuantity(_unit)),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _quantityController,
                      focusNode: _quantityFocus,
                      onChanged: (_) => setState(() {}),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [DecimalInputFormatter(max: max)],
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                      decoration: _decoration(hint: '0.00', suffix: _unit),
                    ),
                    const SizedBox(height: 4),
                    if (max != null)
                      Text(
                        l.editListingMaxHint(formatQuantityUnit(max, _unit)),
                        style: _hint,
                      ),
                    if (_ordered > 0)
                      Text(
                        l.editListingOrdered(
                          formatQuantityUnit(_ordered, _unit),
                        ),
                        style: _hint,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label(l.editListingFieldPrice),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _priceController,
                      focusNode: _priceFocus,
                      // A Fixed Price (Price Management) cannot be typed over.
                      readOnly: _priceRule?.isLocked ?? false,
                      onChanged: (_) => setState(() {}),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: const [DecimalInputFormatter()],
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        color: (_priceRule?.isLocked ?? false)
                            ? Theme.of(context).colorScheme.onSurfaceVariant
                            : Theme.of(context).colorScheme.onSurface,
                      ),
                      decoration: _decoration(
                        hint: '0.00',
                        prefix: '₱',
                        suffix: '/$_unit',
                      ),
                    ),
                    if (_priceRule != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, left: 2),
                        child: ListingPriceRuleNote(rule: _priceRule!),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: AppConstants.primaryGreen.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(
                  l.editListingEstimatedTotal,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                )),
                Text(
                  formatPesos(moneyOf(qty, price)),
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _label(l.editListingFieldDescription),
              const SizedBox(width: 4),
              Text(
                '*',
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.errorRed,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _descriptionController,
            onChanged: (_) => setState(() {}),
            minLines: 3,
            maxLines: 5,
            maxLength: 300,
            style: GoogleFonts.inter(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurface,
            ),
            decoration: _decoration(hint: l.editListingDescriptionHint)
                .copyWith(
                  counterStyle: GoogleFonts.inter(
                    fontSize: 10,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
          ),
          const SizedBox(height: 8),
          _label(l.editListingFieldPhoto),
          const SizedBox(height: 8),
          _photo(l),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: (_saving || !_isOnline) ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppConstants.primaryGreen,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                ),
                elevation: 0,
              ),
              child: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(
                      _requestMode ? l.leSubmitRequest : l.editListingSave,
                      style: GoogleFonts.poppins(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// The listing photo is the Farmer's Crop Roster photo: shown, never edited here.
  Widget _photo(AppLocalizations l) {
    final url = _listing.photoUrl;
    final image = (url != null && url.isNotEmpty)
        ? Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _placeholder(),
          )
        : _placeholder();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(width: double.infinity, height: 140, child: image),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 13,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(width: 6),
            Expanded(child: Text(l.leFieldPhotoLocked, style: _hint)),
          ],
        ),
      ],
    );
  }

  Widget _placeholder() => Container(
    color: context.adaptiveSurface(AppConstants.infoBlueBg),
    alignment: Alignment.center,
    child: Icon(
      Icons.eco_rounded,
      color: Theme.of(context).colorScheme.primary,
      size: 32,
    ),
  );

  TextStyle get _hint => GoogleFonts.inter(
    fontSize: 10.5,
    fontWeight: FontWeight.w600,
    color: Theme.of(context).colorScheme.outline,
  );

  Widget _label(String text) => Text(
    text,
    style: GoogleFonts.poppins(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  Widget _locked(String value) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(AppConstants.radiusLg),
      border: Border.all(
        color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.20),
      ),
    ),
    child: Row(
      children: [
        Icon(
          Icons.lock_outline_rounded,
          size: 16,
          color: Theme.of(context).colorScheme.outline,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            style: GoogleFonts.inter(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurface,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        ListingStatusBadge.forListing(
          context,
          status: _pending != null ? 'pending_review' : _listing.status,
          remainingKg: _listing.remainingKg,
        ),
      ],
    ),
  );

  InputDecoration _decoration({
    required String hint,
    String? prefix,
    String? suffix,
  }) {
    OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppConstants.radiusLg),
      borderSide: BorderSide(color: c, width: w),
    );
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.inter(
        fontSize: 14,
        color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.50),
      ),
      prefixText: prefix,
      prefixStyle: GoogleFonts.inter(
        fontSize: 13,
        color: Theme.of(context).colorScheme.outline,
      ),
      suffixText: suffix,
      suffixStyle: GoogleFonts.inter(
        fontSize: 12,
        color: Theme.of(context).colorScheme.outline,
      ),
      filled: true,
      fillColor: context.saganaColors.cardBackground,
      border: border(
        Theme.of(context).colorScheme.outline.withValues(alpha: 0.20),
      ),
      enabledBorder: border(
        Theme.of(context).colorScheme.outline.withValues(alpha: 0.20),
      ),
      focusedBorder: border(AppConstants.primaryGreen, 2),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    );
  }
}
