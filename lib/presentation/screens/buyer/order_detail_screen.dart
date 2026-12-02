import 'dart:async';

import '../../widgets/order_payment_widgets.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/l10n/localized_labels.dart';
import '../../../core/utils/app_error_message.dart';
import '../../../core/utils/db_error_utils.dart';
import '../../../core/utils/quantity_utils.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../data/models/buyer_order_model.dart';
import '../../../data/repositories/buyer_order_repository.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/fulfillment_info_card.dart';
import '../../widgets/coop_offer_widgets.dart' show CoopDeliveryPhoto;
import '../../../core/utils/order_status.dart';
import '../../widgets/management_modal.dart';
import '../../widgets/order_status_style.dart';
import '../../widgets/shared_widgets.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

class OrderDetailScreen extends StatefulWidget {
  final String orderId;
  // Phase 13 — reused as-is for Farmer's "My Orders" (farmer-as-buyer);
  // only the "Browse More" destination below differs, same isFarmerContext
  // pattern as ListingDetailsScreen/CartScreen (Phase 9).
  final bool isFarmerContext;
  const OrderDetailScreen({
    super.key,
    required this.orderId,
    this.isFarmerContext = false,
  });

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  final _repository = BuyerOrderRepository();
  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  BuyerOrderModel? _order;
  StreamSubscription<bool>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged.listen((v) {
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
    final order = await _repository.fetchOrderById(widget.orderId);
    if (!mounted) return;
    setState(() {
      _order = order;
      _isLoading = false;
    });
  }

  Color get _statusColor => orderStatusColor(_order?.status ?? '');

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;

    if (_isLoading) {
      return Scaffold(
        body: Column(
          children: [
            SubPageTopBar(title: '', onBack: () => context.pop()),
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
    if (_order == null) {
      return Scaffold(
        body: Column(
          children: [
            SubPageTopBar(title: '', onBack: () => Navigator.of(context).pop()),
            Expanded(child: Center(child: Text(l10n.buyerOrderDetailNotFound))),
          ],
        ),
      );
    }

    final order = _order!;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,

      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.buyerOrderDetailTitle(order.orderReference),
            onBack: () => Navigator.of(context).pop(),
          ),
          CachedDataNotice(
            screen: 'buyer_order_${widget.orderId}',
            isOnline: _isOnline,
            offlineMessage: l10n.offlineBuyerBody,
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                AppConstants.spacingSafeH,
                8,
                AppConstants.spacingSafeH,
                32,
              ),
              children: [
                // Fulfillment first — how the order arrives is the thing a buyer
                // checking a pending/approved order most wants confirmed, so it
                // leads instead of sitting after the summary/payment info.
                if (order.hasFulfillmentChoice) ...[
                  FulfillmentInfoCard(
                    fulfillmentMethod: order.fulfillmentMethod,
                    deliveryAddress: order.deliveryAddress,
                    deliveryContactNumber: order.deliveryContactNumber,
                    deliveryRecipientName: order.deliveryRecipientName,
                    deliveryLabel: order.deliveryLabel,
                    deliveryNotes: order.deliveryNotes,
                  ),
                  const SizedBox(height: 16),
                ],
                _buildStatusSection(order, l10n),
                const SizedBox(height: 16),
                if (!order.isCancelled) ...[
                  _buildTimeline(order, l10n),
                  const SizedBox(height: 16),
                ],
                _buildProductSection(order, l10n),
                const SizedBox(height: 16),
                _buildOrderSummary(order, l10n),
                const SizedBox(height: 16),
                _buildPaymentInfo(l10n),
                if (order.deliveryPhotoUrl != null) ...[
                  const SizedBox(height: 16),
                  _buildDeliveryPhoto(order, l10n),
                ],
                // The cash is recorded by the cooperative first; only then can receipt be confirmed.
                if (order.isWaitingForPayment) ...[
                  const SizedBox(height: 16),
                  const WaitingForPaymentCard(),
                ],
                if (order.isPaymentRecorded) ...[
                  const SizedBox(height: 16),
                  OrderPaymentCard(
                    paymentStatus: order.paymentStatus,
                    itemsTotal: order.totalPrice,
                    amountCollected: order.amountCollected,
                    deliveryFee: order.deliveryFeeCollected,
                    paidAt: order.paidAt,
                  ),
                ],
                if (order.completionMethod == 'staff') ...[
                  const SizedBox(height: 16),
                  const StaffCompletionCard(showStaffIdentity: false),
                ],
                if (order.canConfirmReceipt) ...[
                  const SizedBox(height: 16),
                  _buildReceivedSection(context, order, l10n),
                ],
                if (order.isPending) ...[
                  const SizedBox(height: 16),
                  _buildCancelSection(context, order, l10n),
                ],
                // Browse More Products doesn't belong once an order is approved —
                // Pickup/Delivery are the only appropriate actions left at that
                // point. Still shown for pending/completed/cancelled orders,
                // where there's no fulfillment choice to make.
                if (!isFulfillmentStatus(order.status)) ...[
                  const SizedBox(height: 20),
                  _buildSupportSection(context, l10n),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Two clearly separated zones, not one paragraph stacked under a small
  // pill: a headline zone (icon + status name + short subtitle) that reads
  // at a glance, and an explanation zone below a divider that's there to
  // be read, not skimmed. A cancelled order additionally surfaces the
  // admin's own typed reason, if any — same "Reason: …" treatment Admin's
  // own detail screen already gives it, so the buyer actually sees why.
  Widget _buildStatusSection(BuyerOrderModel order, AppLocalizations l10n) {
    final subtitle = switch (order.status) {
      'approved' => l10n.buyerOrderDetailStepApproved,
      'ready_for_pickup' => l10n.buyerOrderDetailReadyPickup,
      'out_for_delivery' => l10n.buyerOrderSubtitleOut,
      'delivered' => l10n.buyerOrderSubtitleDelivered,
      'pending' => l10n.buyerOrdersAwaitingReview,
      'completed' => l10n.buyerOrderDetailPickedUp,
      _ => l10n.buyerOrderDetailCancelledStatus,
    };
    final message = switch (order.status) {
      'approved' =>
        order.isDelivery
            ? l10n.buyerOrderMsgApprovedDelivery(AppConstants.cooperativeName)
            : l10n.buyerOrderMsgApprovedPickup(AppConstants.cooperativeName),
      'ready_for_pickup' => l10n.buyerOrderMsgReady,
      'out_for_delivery' => l10n.buyerOrderMsgOut,
      'delivered' => l10n.buyerOrderMsgDelivered,
      'pending' => l10n.buyerOrderDetailMsgPending(
        AppConstants.cooperativeName,
      ),
      'completed' => l10n.buyerOrderDetailMsgCompleted,
      _ => l10n.buyerOrderDetailMsgCancelled,
    };
    final statusIcon = switch (order.status) {
      'approved' => Icons.task_alt_rounded,
      'ready_for_pickup' => Icons.storefront_rounded,
      'out_for_delivery' => Icons.local_shipping_outlined,
      'delivered' => Icons.inventory_2_outlined,
      'pending' => Icons.hourglass_top_rounded,
      'completed' => Icons.check_circle_rounded,
      _ => Icons.cancel_rounded,
    };

    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _statusColor.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(statusIcon, size: 20, color: _statusColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        buyerOrderStatusLabel(order.status, l10n),
                        style: GoogleFonts.poppins(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          color: _statusColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: Theme.of(
              context,
            ).colorScheme.outline.withValues(alpha: 0.10),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    height: 1.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (order.isCancelled &&
                    order.notes != null &&
                    order.notes!.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '${l10n.adminOrderDetailReasonLabel}: ${order.notes}',
                    style: GoogleFonts.inter(
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeline(BuyerOrderModel order, AppLocalizations l10n) {
    // Honest simplification: only "Order Placed" (created_at) and the
    // current status (updated_at) have real timestamps. Everything in
    // between is complete-but-untimestamped; everything after is upcoming.
    // The journey follows the fulfillment method:
    //   pickup    placed, pending, approved, ready for pickup, completed
    //   delivery  placed, pending, approved, out for delivery, delivered, completed
    String label(String status) => switch (status) {
      'pending' => l10n.buyerOrderDetailStepPendingReview,
      'approved' => l10n.buyerOrderDetailStepApproved,
      'ready_for_pickup' => l10n.buyerOrderStepReadyForPickup,
      'out_for_delivery' => l10n.buyerOrderStepOutForDelivery,
      'delivered' => l10n.buyerOrderStepDelivered,
      _ => l10n.buyerOrderDetailStepCompleted,
    };
    final journey = orderJourney(order.fulfillmentMethod);
    final steps = [
      l10n.buyerOrderDetailStepPlaced,
      for (final s in journey) label(s),
    ];
    // index 0 is "Order Placed"; a cancelled order never left it.
    final at = journey.indexOf(order.status);
    final currentIndex = order.isCancelled || at < 0 ? 0 : at + 1;

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.timeline_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Flexible(child: Text(
                l10n.buyerOrderDetailJourney,
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              )),
            ],
          ),
          const SizedBox(height: 16),
          for (int i = 0; i < steps.length; i++)
            _timelineStep(
              label: steps[i],
              isDone: i < currentIndex,
              isCurrent: i == currentIndex,
              isLast: i == steps.length - 1,
              timestamp: i == 0
                  ? _formatDateTime(order.createdAt, l10n)
                  : i == currentIndex
                  ? _formatDateTime(order.updatedAt, l10n)
                  : (i < currentIndex
                        ? null
                        : l10n.buyerOrderDetailPendingTimestamp),
            ),
        ],
      ),
    );
  }

  Widget _timelineStep({
    required String label,
    required bool isDone,
    required bool isCurrent,
    required bool isLast,
    String? timestamp,
  }) {
    final color = isDone || isCurrent
        ? AppConstants.primaryGreen
        : Theme.of(context).colorScheme.outline.withValues(alpha: 0.3);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: isDone
                      ? AppConstants.primaryGreen
                      : (isCurrent
                            ? AppConstants.primaryGreen.withValues(alpha: 0.1)
                            : Colors.transparent),
                  shape: BoxShape.circle,
                  border: isCurrent
                      ? Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2,
                        )
                      : null,
                ),
                child: isDone
                    ? const Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: Colors.white,
                      )
                    : isCurrent
                    ? Center(
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: AppConstants.primaryGreen,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
              ),
              if (!isLast) Expanded(child: Container(width: 2, color: color)),
            ],
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                    color: isDone || isCurrent
                        ? Theme.of(context).colorScheme.onSurface
                        : Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                ),
                if (timestamp != null)
                  Text(
                    timestamp,
                    style: GoogleFonts.inter(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Header (image + crop name only — no cooperative subtitle here; that
  // badge used to sit in exactly the spot a Market Type reads, which
  // read as if "SP3 Agriculture Cooperative" WAS the market type). Below
  // it, Market Type and Category sit side by side as a simple two-up
  // row, then Description underneath — matches the same structure used
  // on the Admin Order Detail screen (that one adds Batch Reference/
  // Freshness on top, since that's admin-only inventory context).
  Widget _buildProductSection(BuyerOrderModel order, AppLocalizations l10n) {
    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppConstants.radiusSm),
                  child: order.listingPhotoUrl != null
                      ? Image.network(
                          order.listingPhotoUrl!,
                          width: 64,
                          height: 64,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) =>
                              Container(
                            width: 64,
                            height: 64,
                            color: AppConstants.limeGreen,
                          ),
                        )
                      : Container(
                          width: 64,
                          height: 64,
                          color: AppConstants.limeGreen,
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    order.displayName,
                    style: GoogleFonts.poppins(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (order.marketType != null || order.category != null) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  if (order.marketType != null)
                    Expanded(
                      child: _miniField(
                        AppLocalizations.of(context).priceMarketTypeLabel,
                        order.marketTypeLabel,
                      ),
                    ),
                  if (order.marketType != null && order.category != null)
                    const SizedBox(width: 20),
                  if (order.category != null)
                    Expanded(
                      child: _miniField(
                        l10n.buyerListingCategory,
                        localizeBuiltinLabel(l10n, order.category!),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (order.description != null && order.description!.isNotEmpty) ...[
            Divider(
              height: 1,
              color: Theme.of(
                context,
              ).colorScheme.outline.withValues(alpha: 0.10),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                order.description!,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _miniField(String label, String value, {bool alignEnd = false}) {
    return Column(
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 10,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: GoogleFonts.poppins(fontSize: 12, fontWeight: FontWeight.w700),
        ),
      ],
    );
  }

  Widget _buildOrderSummary(BuyerOrderModel order, AppLocalizations l10n) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.receipt_long_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Flexible(child: Text(
                l10n.buyerOrderDetailSummary,
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              )),
            ],
          ),
          const SizedBox(height: 12),
          _summaryRow(
            l10n.buyerOrdersQuantityLabel,
            formatQuantityUnit(order.quantityKg, order.unit),
          ),
          _summaryRow(
            l10n.buyerPricePerKg(unitOrDefault(order.unit)),
            formatPesos(order.pricePerKg),
          ),
          const Divider(height: 20),
          _summaryRow(
            l10n.buyerOrdersTotalLabel,
            '₱${order.totalPrice.toStringAsFixed(2)}',
            bold: true,
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.buyerOrderDetailReferenceLabel,
                    style: GoogleFonts.inter(
                      fontSize: 9,
                      letterSpacing: 0.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    order.orderReference,
                    style: GoogleFonts.poppins(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    l10n.buyerOrderDetailDateLabel,
                    style: GoogleFonts.inter(
                      fontSize: 9,
                      letterSpacing: 0.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    AppUtils.formatDate(order.createdAt, l10n.localeName),
                    style: GoogleFonts.poppins(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(
            label,
            style: GoogleFonts.inter(
              fontSize: bold ? 15 : 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: bold
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          )),
          Text(
            value,
            style: GoogleFonts.poppins(
              fontSize: bold ? 18 : 13,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              color: bold
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentInfo(AppLocalizations l10n) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppConstants.gold.withValues(alpha: 0.08),
        border: Border.all(color: AppConstants.gold.withValues(alpha: 0.2)),
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.payments_rounded, color: AppConstants.gold),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.buyerOrderDetailPaymentInfo,
                  style: GoogleFonts.poppins(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.buyerOrderDetailPaymentBody,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Contact/Call SP3 Cooperative and "Need help with this order?" removed
  // per explicit direction — neither is a real, working contact channel
  // (both were snackbar placeholders). Browse More is the one real action
  // left, now in its own bordered container instead of a floating
  // TextButton sitting directly on the page background.
  Widget _buildSupportSection(BuildContext context, AppLocalizations l10n) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.15),
        ),
      ),
      child: TextButton.icon(
        icon: const Icon(Icons.shopping_basket_outlined, size: 18),
        label: Text(l10n.buyerOrderDetailBrowseMore),
        onPressed: () => context.go(
          widget.isFarmerContext
              ? AppRoutes.myListings
              : AppRoutes.marketplaceBrowse,
        ),
      ),
    );
  }

  // The photo the Manager / Officer uploaded as evidence of the delivery.
  Widget _buildDeliveryPhoto(BuyerOrderModel order, AppLocalizations l10n) {
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.photo_camera_outlined,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Flexible(child: Text(
                l10n.buyerOrderDeliveryPhotoTitle,
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              )),
            ],
          ),
          const SizedBox(height: 10),
          CoopDeliveryPhoto(url: order.deliveryPhotoUrl!),
          if (order.deliveredAt != null) ...[
            const SizedBox(height: 8),
            Text(
              _formatDateTime(order.deliveredAt!, l10n),
              style: GoogleFonts.inter(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (order.deliveryEvidenceNote != null &&
              order.deliveryEvidenceNote!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '“${order.deliveryEvidenceNote}”',
              style: GoogleFonts.inter(
                fontSize: 12,
                fontStyle: FontStyle.italic,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Consumer-side "I received it", for a Buyer and for a Farmer who ordered. It
  // completes the order — the only way an order completes — and is where the kg
  // become SOLD in the seller's stock. Offered only on an approved order; the
  // server (confirm_order_received) re-checks the owner and status and refuses a
  // second confirmation.
  Widget _buildReceivedSection(
    BuildContext context,
    BuyerOrderModel order,
    AppLocalizations l10n,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(
          color: AppConstants.primaryGreen.withValues(alpha: 0.30),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.inventory_2_outlined,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.buyerOrderReceivedCardTitle,
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            order.isDelivery
                ? l10n.buyerOrderConfirmAfterDelivered
                : l10n.buyerOrderConfirmAfterReady,
            style: GoogleFonts.inter(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (!_isOnline) ...[
            const SizedBox(height: 6),
            Text(
              l10n.buyerOrderReceivedOffline,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: AppConstants.errorRed,
              ),
            ),
          ],
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: _isOnline ? () => _confirmReceived(order, l10n) : null,
            icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
            label: Text(
              l10n.buyerOrderReceivedAction,
              style: GoogleFonts.poppins(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmReceived(
    BuyerOrderModel order,
    AppLocalizations l10n,
  ) async {
    bool isSaving = false;
    // null = dismissed without confirming (no feedback); otherwise the error
    // text to show, or '' for success.
    String? outcome;
    await showManagementModal(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => ManagementModalShell(
          title: l10n.buyerOrderReceivedDialogTitle,
          body: Text(
            l10n.buyerOrderReceivedDialogBody(
              formatQuantityUnit(order.quantityKg, order.unit),
              order.displayName,
            ),
          ),
          footer: ManagementModalActions(
            primaryLabel: l10n.buyerOrderReceivedConfirm,
            isLoading: isSaving,
            onPrimary: () async {
              if (isSaving) return; // one tap, one confirmation
              setSheet(() => isSaving = true);
              try {
                await _repository.confirmReceived(widget.orderId);
                outcome = '';
              } catch (e) {
                outcome = friendlyErrorMessage(e);
              }
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
            },
          ),
        ),
      ),
    );
    final result = outcome;
    if (result == null || !mounted) return;
    final ok = result.isEmpty;
    if (ok) AppEventService.instance.notify();
    AppToast.show(
      context,
      ok ? l10n.buyerOrderReceivedToast : result,
      isError: !ok,
    );
    _load();
  }

  // Buyer-side cancel. Offered only while the order is still pending: once the
  // cooperative approves it, the order is committed and can only be completed.
  // The server re-checks ownership and status (cancel_my_order), so this is UI only.
  Widget _buildCancelSection(
    BuildContext context,
    BuyerOrderModel order,
    AppLocalizations l10n,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(
          color: AppConstants.errorRed.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.buyerOrderCancelHint,
            style: GoogleFonts.inter(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _isOnline ? () => _confirmCancel(l10n) : null,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppConstants.errorRed,
              side: const BorderSide(color: AppConstants.errorRed),
            ),
            child: Text(
              l10n.buyerOrderCancelAction,
              style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmCancel(AppLocalizations l10n) async {
    final reasonCtrl = TextEditingController();
    bool isSaving = false;
    // Stays null when the sheet is dismissed without cancelling, so no
    // feedback is shown for a dismissal.
    bool? cancelled;
    String? errorMsg;
    await showManagementModal(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => ManagementModalShell(
          title: l10n.buyerOrderCancelTitle,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.buyerOrderCancelBody),
              const SizedBox(height: 14),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: l10n.buyerOrderCancelReasonLabel,
                ),
              ),
            ],
          ),
          footer: ManagementModalActions(
            cancelLabel: l10n.buyerOrderCancelKeep,
            primaryLabel: l10n.buyerOrderCancelAction,
            isDestructive: true,
            isLoading: isSaving,
            onPrimary: () async {
              if (isSaving) return;
              setSheet(() => isSaving = true);
              final reason = reasonCtrl.text.trim();
              try {
                await _repository.cancelMyOrder(
                  widget.orderId,
                  reason: reason.isEmpty ? null : reason,
                );
                cancelled = true;
              } catch (e) {
                cancelled = false;
                errorMsg = friendlyError(l10n, e);
              }
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
            },
          ),
        ),
      ),
    );
    reasonCtrl.dispose();
    final ok = cancelled;
    if (ok == null || !mounted) return;
    AppToast.show(
      context,
      ok ? l10n.buyerOrderCancelDone : (errorMsg ?? l10n.buyerOrderCancelFailed),
      isError: !ok,
    );
    if (ok) {
      AppEventService.instance.notify();
      _load();
    }
  }

  String _formatDateTime(DateTime d, AppLocalizations l10n) {
    final hour = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final ampm = d.hour >= 12 ? 'PM' : 'AM';
    final minute = d.minute.toString().padLeft(2, '0');
    return '${AppUtils.formatDate(d, l10n.localeName)}, $hour:$minute $ampm';
  }
}
