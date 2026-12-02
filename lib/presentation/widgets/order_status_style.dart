import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/utils/order_status.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'management_modal.dart' show adminOrderStatusLabel;

/// Accent colour for a stored order status (see kOrderStatuses). Shared by Buyer,
/// Farmer and Admin order screens
/// so one status reads the same colour everywhere. Cancelled uses the error red:
/// an order that will not be fulfilled. (An old stored 'rejected' is read as
/// cancelled, see canonicalOrderStatus.)
Color orderStatusColor(String status) {
  switch (status) {
    case 'pending':
      return AppConstants.warningAmber;
    case 'approved':
      return AppConstants.successGreen;
    case 'ready_for_pickup':
      return AppConstants.buyerBlue;
    case 'out_for_delivery':
      return AppConstants.programPurple;
    case 'delivered':
      return AppConstants.midGreen;
    case 'completed':
      return AppConstants.successGreen;
    case 'cancelled':
    case 'rejected': // legacy stored value, shown as cancelled
      return AppConstants.errorRed;
    default:
      return AppConstants.outline;
  }
}

/// Buyer- and farmer-facing label for a stored order status. Admin uses
/// adminOrderStatusLabel() in management_modal.dart, which has its own wording.
String buyerOrderStatusLabel(String status, AppLocalizations l10n) {
  switch (status) {
    case 'pending':
      return l10n.buyerOrdersStatusPending;
    case 'approved':
      return l10n.buyerOrdersStatusApproved;
    case 'ready_for_pickup':
      return l10n.orderStatusReadyForPickup;
    case 'out_for_delivery':
      return l10n.orderStatusOutForDelivery;
    case 'delivered':
      return l10n.orderStatusDelivered;
    case 'completed':
      return l10n.buyerOrdersStatusCompleted;
    case 'cancelled':
    case 'rejected': // legacy stored value, shown as cancelled
      return l10n.buyerOrdersStatusCancelled;
    default:
      return status.toUpperCase();
  }
}

/// Step-by-step order progress bar shared by Marketplace and Cooperative
/// Product order detail screens.
class OrderStatusTimeline extends StatelessWidget {
  final String status;
  final String fulfillmentMethod;
  final bool staffView;

  const OrderStatusTimeline({
    super.key,
    required this.status,
    required this.fulfillmentMethod,
    this.staffView = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final journey = orderJourney(fulfillmentMethod);
    final steps = [
      for (final s in journey)
        staffView
            ? adminOrderStatusLabel(l10n, s)
            : buyerOrderStatusLabel(s, l10n),
    ];
    final currentIndex = journey
        .indexOf(canonicalOrderStatus(status))
        .clamp(0, journey.length - 1);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(color: cs.outline.withValues(alpha: 0.14)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: List.generate(steps.length * 2 - 1, (i) {
                if (i.isOdd) {
                  final lineIndex = i ~/ 2;
                  final isDone = lineIndex < currentIndex;
                  return Expanded(
                    child: Container(
                      height: 2,
                      color: isDone
                          ? AppConstants.primaryGreen
                          : cs.outline.withValues(alpha: 0.20),
                    ),
                  );
                }
                final stepIndex = i ~/ 2;
                final isDone = stepIndex <= currentIndex;
                return Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isDone
                        ? AppConstants.primaryGreen
                        : cs.outline.withValues(alpha: 0.25),
                  ),
                );
              }),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: List.generate(steps.length, (stepIndex) {
              final isDone = stepIndex <= currentIndex;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    steps[stepIndex],
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: isDone ? cs.primary : cs.outline,
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }
}
