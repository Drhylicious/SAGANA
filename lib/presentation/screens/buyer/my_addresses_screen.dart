import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_error_message.dart';
import '../../../data/models/buyer_address_model.dart';
import '../../../data/repositories/buyer_address_repository.dart';
import '../../../data/services/hive_service.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/shared_widgets.dart';
import '../../../data/services/connectivity_service.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

/// My Addresses — a peer to Edit Profile/Recent Activity off the drawer,
/// shared by Buyer and Farmer (farmer-as-buyer uses the same address book,
/// same convention as the shared Buyer marketplace/checkout code). Reached
/// by push, not a bottom-nav tab root, so this uses the plain AppBar shell
/// (matching BuyerRecentActivityScreen) rather than the drawer+top-bar
/// shell the four root tabs use.
class MyAddressesScreen extends StatefulWidget {
  const MyAddressesScreen({super.key});

  @override
  State<MyAddressesScreen> createState() => _MyAddressesScreenState();
}

class _MyAddressesScreenState extends State<MyAddressesScreen> {
  final _repo = BuyerAddressRepository();
  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  List<BuyerAddressModel> _addresses = [];
  StreamSubscription<bool>? _connectivitySub;

  String _offlineMessage(AppLocalizations l10n) {
    try {
      return HiveService.getUserRole() == 'farmer'
          ? l10n.offlineFarmerBody
          : l10n.offlineBuyerBody;
    } catch (_) {
      return l10n.offlineBuyerBody;
    }
  }

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((v) {
          if (mounted) setState(() => _isOnline = v);
        });
    _load();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final addresses = await _repo.fetchAddresses();
    if (!mounted) return;
    setState(() {
      _addresses = addresses;
      _isLoading = false;
    });
  }

  Future<void> _addOrEdit([BuyerAddressModel? existing]) async {
    final saved = await context.push<bool>(
      AppRoutes.addEditAddress,
      extra: existing,
    );
    if (saved == true) _load();
  }

  Future<void> _setDefault(BuyerAddressModel address) async {
    final l10n = AppLocalizations.of(context);
    if (!_isOnline) {
      AppToast.show(context, _offlineMessage(l10n));
      return;
    }
    try {
      await _repo.setDefaultAddress(address.id);
      if (mounted) _load();
    } catch (e) {
      if (mounted) AppToast.show(context, friendlyError(l10n, e), isError: true);
    }
  }

  Future<void> _delete(BuyerAddressModel address) async {
    final l10n = AppLocalizations.of(context);
    if (!_isOnline) {
      AppToast.show(context, _offlineMessage(l10n));
      return;
    }
    final confirmed = await AppDialog.show<bool>(
      context: context,
      child: _DeleteAddressConfirmDialog(label: address.label),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _repo.deleteAddress(address.id);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.buyerAddressDeleted)));
      _load();
    } catch (e) {
      if (mounted) AppToast.show(context, friendlyError(l10n, e), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,

      floatingActionButton: FloatingActionButton.extended(
        heroTag: null, onPressed: () => _addOrEdit(),
        backgroundColor: AppConstants.primaryGreen,
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: Text(
          l10n.buyerAddressesAddNew,
          style: GoogleFonts.poppins(
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.buyerAddressesTitle,
            onBack: () => Navigator.of(context).pop(),
          ),
          CachedDataNotice(
            screen: 'buyer_addresses',
            isOnline: _isOnline,
            offlineMessage: _offlineMessage(l10n),
          ),
          Expanded(
            child: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SkeletonList(),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: _addresses.isEmpty
                        ? _buildEmptyState(l10n)
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(
                              AppConstants.spacingSafeH,
                              16,
                              AppConstants.spacingSafeH,
                              96,
                            ),
                            itemCount: _addresses.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 12),
                            itemBuilder: (context, i) => _AddressTile(
                              address: _addresses[i],
                              onEdit: () => _addOrEdit(_addresses[i]),
                              onSetDefault: () => _setDefault(_addresses[i]),
                              onDelete: () => _delete(_addresses[i]),
                            ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(AppLocalizations l10n) {
    return ListView(
      padding: const EdgeInsets.symmetric(
        horizontal: AppConstants.spacingSafeH,
        vertical: 80,
      ),
      children: [
        Icon(
          Icons.location_off_outlined,
          size: 48,
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.6),
        ),
        const SizedBox(height: 12),
        Text(
          l10n.buyerAddressesEmptyTitle,
          textAlign: TextAlign.center,
          style: GoogleFonts.poppins(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.buyerAddressesEmptyBody,
          textAlign: TextAlign.center,
          style: GoogleFonts.inter(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _AddressTile extends StatelessWidget {
  final BuyerAddressModel address;
  final VoidCallback onEdit;
  final VoidCallback onSetDefault;
  final VoidCallback onDelete;

  const _AddressTile({
    required this.address,
    required this.onEdit,
    required this.onSetDefault,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: AppConstants.cardBorder,
        boxShadow: AppConstants.cardShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Name / Phone on one row, address underneath, then
                // Label • Default underneath that — same general shape as
                // a standard delivery-address summary, not the previous
                // label-badge-first stack.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        address.recipientName?.trim().isNotEmpty == true
                            ? address.recipientName!
                            : address.label,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (address.contactNumber != null) ...[
                      const SizedBox(width: 10),
                      Text(
                        address.contactNumber!,
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  address.addressLine,
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurface,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Flexible(child: Text(
                      address.label,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    )),
                    if (address.isDefault) ...[
                      Text(
                        '  •  ',
                        style: GoogleFonts.inter(
                          fontSize: 11.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        l10n.buyerAddressesDefaultBadge,
                        style: GoogleFonts.inter(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.successGreen,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            icon: Icon(
              Icons.more_vert_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            onSelected: (value) {
              switch (value) {
                case 'default':
                  onSetDefault();
                  break;
                case 'edit':
                  onEdit();
                  break;
                case 'delete':
                  onDelete();
                  break;
              }
            },
            itemBuilder: (context) => [
              if (!address.isDefault)
                PopupMenuItem(
                  value: 'default',
                  child: Text(l10n.buyerAddressesSetDefault),
                ),
              PopupMenuItem(
                value: 'edit',
                child: Text(l10n.buyerAddressesEdit),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(l10n.buyerAddressesDelete),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeleteAddressConfirmDialog extends StatelessWidget {
  final String label;
  const _DeleteAddressConfirmDialog({required this.label});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 32),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: context.saganaColors.cardBackground,
          borderRadius: BorderRadius.circular(AppConstants.radiusLg),
          border: AppConstants.cardBorder,
          boxShadow: AppConstants.cardShadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.buyerAddressesDeleteConfirmTitle,
              style: GoogleFonts.poppins(
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l10n.buyerAddressesDeleteConfirmBody(label),
              style: GoogleFonts.inter(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(l10n.cancel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: PrimaryButton(
                    label: l10n.buyerAddressesDelete,
                    height: 44,
                    onPressed: () => Navigator.pop(context, true),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
