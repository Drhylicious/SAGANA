import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../data/models/cart_item_model.dart';
import '../../../core/utils/order_reference.dart';
import '../../../data/repositories/buyer_order_repository.dart';
import '../../../data/repositories/cooperative_order_repository.dart';
import '../../widgets/fulfillment_info_card.dart';
import '../../widgets/order_result_pieces.dart';
import '../../widgets/shared_widgets.dart';

class CartCheckoutResultScreen extends StatelessWidget {
  // Each succeeded item carries the orderId place_order() returned — fed
  // straight into the same OrderReferenceCard Buy Now's Order Success uses.
  // Status is always freshly 'pending' right after placement. The order
  // number the database issued is looked up once by _SucceededOrderCards.
  final List<(CartItemModel, String)> succeeded;
  final List<(CartItemModel, String)> failed;
  // Shared by the whole batch (Checkout only offers one fulfillment
  // choice per checkout), so it's rendered once below the item cards
  // instead of once per item.
  final String? fulfillmentMethod;
  final String? deliveryAddress;
  final String? deliveryContactNumber;
  final String? deliveryRecipientName;
  final String? deliveryLabel;
  final String? deliveryNotes;
  // Phase 9 — farmer-as-buyer has no "My Orders" destination yet (that's
  // Phase 13), so the farmer variant shows only the "back to Marketplace"
  // action instead of both buttons.
  final bool isFarmerContext;

  const CartCheckoutResultScreen({
    super.key,
    required this.succeeded,
    required this.failed,
    this.fulfillmentMethod,
    this.deliveryAddress,
    this.deliveryContactNumber,
    this.deliveryRecipientName,
    this.deliveryLabel,
    this.deliveryNotes,
    this.isFarmerContext = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final allSucceeded = failed.isEmpty;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(
            horizontal: AppConstants.spacingSafeH,
            vertical: 24,
          ),
          children: [
            OfflineStatusCard(
              title: l10n.offlineStatusTitle,
              message: l10n.offlineBuyerBody,
            ),
            const SizedBox(height: 12),
            // Same OrderResultIcon Buy Now's Order Success uses — just a
            // different icon/color for the partial-failure case, not a
            // different treatment altogether.
            Center(
              child: OrderResultIcon(
                icon: allSucceeded ? Icons.check_rounded : Icons.info_rounded,
                color: allSucceeded
                    ? AppConstants.successGreen
                    : AppConstants.warningAmber,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              allSucceeded
                  ? l10n.buyerOrderSuccessTitle
                  : l10n.buyerCheckoutResultPartialTitle(
                      succeeded.length,
                      succeeded.length + failed.length,
                    ),
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              allSucceeded
                  ? l10n.buyerOrderSuccessSubtitle
                  : l10n.buyerCheckoutResultPartialBody,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            if (succeeded.isNotEmpty) ...[
              // Same fixed reading order as Buy Now's Order Success —
              // fulfillment first, then the order(s) — no separate
              // "ORDERED" section caption here either; a list of order
              // cards reads the same way whether there's one of them
              // (Buy Now) or several (Cart).
              if (fulfillmentMethod != null) ...[
                FulfillmentInfoCard(
                  fulfillmentMethod: fulfillmentMethod,
                  deliveryAddress: deliveryAddress,
                  deliveryContactNumber: deliveryContactNumber,
                  deliveryRecipientName: deliveryRecipientName,
                  deliveryLabel: deliveryLabel,
                  deliveryNotes: deliveryNotes,
                ),
                const SizedBox(height: 10),
              ],
              _SucceededOrderCards(succeeded: succeeded),
            ],
            if (failed.isNotEmpty) ...[
              const SizedBox(height: 18),
              Text(
                l10n.buyerCheckoutResultFailedLabel,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.errorRed,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              ...failed.map(
                (f) => _resultRow(
                  f.$1.displayName,
                  f.$2,
                  AppConstants.errorRed,
                  Icons.error_outline_rounded,
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: OrderResultActions(isFarmerContext: isFarmerContext),
    );
  }

  Widget _resultRow(String title, String subtitle, Color color, IconData icon) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: GoogleFonts.inter(fontSize: 13)),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.inter(fontSize: 12, color: color),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One OrderReferenceCard per placed order. The real order number
/// (ORD-YYYYMMDD-XXXX) is read back from the database once; until it arrives,
/// or if it cannot be read, a card shows the order's older reference.
class _SucceededOrderCards extends StatefulWidget {
  final List<(CartItemModel, String)> succeeded;
  const _SucceededOrderCards({required this.succeeded});

  @override
  State<_SucceededOrderCards> createState() => _SucceededOrderCardsState();
}

class _SucceededOrderCardsState extends State<_SucceededOrderCards> {
  Map<String, String> _numbers = const {};

  @override
  void initState() {
    super.initState();
    final tokens = widget.succeeded.map((s) => s.$2).toList();
    Future.wait([
      BuyerOrderRepository().fetchOrderNumbers(
        tokens.where((t) => !isProgramOrderToken(t)).toList(),
      ),
      CooperativeOrderRepository().fetchOrderNumbers(
        tokens.where(isProgramOrderToken).map(programOrderIdOf).toList(),
      ),
    ]).then((r) {
      if (!mounted) return;
      setState(
        () => _numbers = {
          ...r[0],
          // A Cooperative order is keyed here by its token, like the id the checkout handed over.
          for (final e in r[1].entries) programOrderToken(e.key): e.value,
        },
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final succeeded = widget.succeeded;
    return Column(
      children: [
        for (int i = 0; i < succeeded.length; i++) ...[
          OrderReferenceCard(
            orderId: succeeded[i].$2,
            orderNumber: _numbers[succeeded[i].$2],
            status: 'pending',
            photoUrl: succeeded[i].$1.photoUrl,
            displayName: succeeded[i].$1.displayName,
            quantityKg: succeeded[i].$1.quantityKg,
            pricePerKg: succeeded[i].$1.pricePerKg,
            unit: succeeded[i].$1.unit,
            totalPrice: succeeded[i].$1.subtotal,
          ),
          // Only *between* cards, not after the last one — a trailing gap
          // would leave a bigger space before the buttons than Buy Now's
          // single-card screen has.
          if (i < succeeded.length - 1) const SizedBox(height: 10),
        ],
      ],
    );
  }
}
