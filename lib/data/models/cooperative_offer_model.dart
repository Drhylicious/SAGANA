import '../../core/l10n/localized_labels.dart';
import '../../core/utils/quantity_utils.dart';

/// Dedicated model for cooperative_purchase_offers.
///
/// An offer is a negotiation over the PRICE PER KG of a fixed quantity, then a
/// hand-over. The stored status values are 'pending' (the negotiation is open),
/// 'approved' (price agreed; the Farmer delivers), 'delivered' (the Farmer
/// delivered with photo evidence; the Cooperative confirms receipt),
/// 'completed' (receipt confirmed: sold, settled and in cooperative inventory),
/// 'declined' (the Cooperative ended it) and 'cancelled' (the Farmer ended it).
/// While an offer is pending, [lastProposedBy] says who made the latest price,
/// and so who has to answer next. Filter and query logic must always use these
/// stored values, never a display label.
class CooperativeOfferModel {
  final String id;
  final String farmerId;
  final String farmerName;
  final String cropName;
  final double offeredQuantityKg;

  /// The unit every quantity and per-unit price on this offer is measured in
  /// (copied from the batch by the database; the fields keep their old names).
  final String unit;
  final DateTime offeredAt;
  final String? inventoryBatchId;
  final String status; // pending | approved | delivered | completed | declined | cancelled
  final double? confirmedQuantityKg;
  final double? confirmedAmount;
  final String? adminNotes;
  final DateTime? confirmedAt;

  /// The Farmer's first price. Null only for an offer made before price
  /// negotiation existed (the Cooperative then proposes the first price).
  final double? askingPricePerKg;

  /// The latest price on the table, from whichever side proposed it last.
  final double? currentPricePerKg;

  /// The price both sides agreed on; set when the offer is accepted.
  final double? agreedPricePerKg;

  /// 'farmer' or 'cooperative': who proposed [currentPricePerKg].
  final String lastProposedBy;

  /// Starts at 1 and goes up with every counteroffer. Sent back with an accept
  /// or counter so a price that changed in the meantime cannot be accepted.
  final int negotiationRound;

  /// The Farmer's photo evidence of the delivery and when it was marked
  /// delivered; set once the offer is 'delivered'.
  final String? deliveryPhotoUrl;
  final String? deliveryNote;
  final DateTime? deliveredAt;

  /// When the Manager / Officer confirmed the physical receipt; set once the
  /// offer is 'completed'.
  final DateTime? receivedAt;
  final String? receiptNote;

  // Contact details of the Farmer, read by the Manager / Officer only (a Farmer
  // never loads another person's). Null when the Farmer has not given one.
  final String? farmerPhone;
  final String? farmerEmail;

  // Detail-screen-only, left null by the list queries.
  final String? farmerPhotoUrl;
  final String? batchNumber;
  final DateTime? harvestDate;
  final String? category;

  /// True when the linked harvest batch is on shelf-life hold (past expiry
  /// and awaiting Farmer inspection in Manage Inventory). Only applies to
  /// pre-delivery offers (pending / approved).
  final bool isOnShelfHold;

  /// Farmer-initiated cancellation request on an Accepted ('approved') offer
  /// that expired before delivery. Staff can only approve it.
  final DateTime? cancellationRequestedAt;
  final String? cancellationReason;

  const CooperativeOfferModel({
    required this.id,
    required this.farmerId,
    required this.farmerName,
    required this.cropName,
    required this.offeredQuantityKg,
    this.unit = kDefaultUnit,
    required this.offeredAt,
    this.inventoryBatchId,
    required this.status,
    this.confirmedQuantityKg,
    this.confirmedAmount,
    this.adminNotes,
    this.confirmedAt,
    this.askingPricePerKg,
    this.currentPricePerKg,
    this.agreedPricePerKg,
    this.lastProposedBy = 'farmer',
    this.negotiationRound = 1,
    this.deliveryPhotoUrl,
    this.deliveryNote,
    this.deliveredAt,
    this.receivedAt,
    this.receiptNote,
    this.farmerPhone,
    this.farmerEmail,
    this.farmerPhotoUrl,
    this.batchNumber,
    this.harvestDate,
    this.category,
    this.isOnShelfHold = false,
    this.cancellationRequestedAt,
    this.cancellationReason,
  });

  bool get isPending => status == 'pending';
  bool get isApproved => status == 'approved';
  bool get isDelivered => status == 'delivered';
  bool get isCompleted => status == 'completed';
  bool get isDeclined => status == 'declined';
  bool get isCancelled => status == 'cancelled';

  /// True when the Farmer requested cancellation on an expired Accepted offer
  /// and Staff has not approved it yet.
  bool get isCancellationRequested =>
      isApproved && cancellationRequestedAt != null;

  /// The price is agreed (approved, delivered or completed): the figures shown
  /// are the agreed ones, not a proposal.
  bool get isAgreed => isApproved || isDelivered || isCompleted;

  /// Approved: the Farmer has to deliver and upload the photo.
  bool get awaitingDelivery => isApproved;

  /// Delivered: the Manager / Officer has to confirm the physical receipt.
  bool get awaitingReceipt => isDelivered;

  /// Open, and the Cooperative has to answer (the Farmer proposed last).
  bool get awaitingCooperative => isPending && lastProposedBy == 'farmer';

  /// Open, and the Farmer has to answer (the Cooperative proposed last).
  bool get awaitingFarmer => isPending && lastProposedBy == 'cooperative';

  bool get hasPrice => currentPricePerKg != null;

  /// The latest price times the fixed quantity.
  double? get currentTotal => currentPricePerKg == null
      ? null
      : moneyOf(currentPricePerKg!, offeredQuantityKg);

  /// The settled amount once the delivery is confirmed (completed), else null.
  double? get settledAmount => isCompleted ? confirmedAmount : null;

  String get offeredLabel {
    final diff = DateTime.now().difference(offeredAt);
    if (diff.inDays <= 0) return currentL10n().dlOfferedToday;
    if (diff.inDays == 1) return currentL10n().dlOfferedYesterday;
    return currentL10n().dlOfferedDaysAgo(diff.inDays);
  }

  String get harvestedLabel {
    if (harvestDate == null) return '';
    final diff = DateTime.now().difference(harvestDate!);
    if (diff.inDays <= 0) return currentL10n().dlHarvestedToday;
    if (diff.inDays == 1) return currentL10n().dlHarvestedYesterday;
    return currentL10n().dlHarvestedDaysAgo(diff.inDays);
  }

  /// Columns every offer query selects.
  static const String selectColumns =
      'id, farmer_id, crop_name, offered_quantity_kg, unit, offered_at, '
      'inventory_batch_id, status, confirmed_quantity_kg, confirmed_amount, '
      'admin_notes, confirmed_at, asking_price_per_kg, current_price_per_kg, '
      'agreed_price_per_kg, last_proposed_by, negotiation_round, '
      'delivery_photo_url, delivery_note, delivered_at, received_at, receipt_note, '
      'cancellation_requested_at, cancellation_reason';

  static double? _num(dynamic v) => v == null ? null : (v as num).toDouble();

  factory CooperativeOfferModel.fromMap(Map<String, dynamic> map) {
    return CooperativeOfferModel(
      id: map['id'] as String,
      farmerId: map['farmer_id'] as String,
      farmerName: map['farmer_name'] as String? ?? 'Farmer',
      cropName: map['crop_name'] as String? ?? 'Produce',
      offeredQuantityKg: (map['offered_quantity_kg'] as num).toDouble(),
      unit: unitOrDefault(map['unit'] as String?),
      offeredAt: DateTime.parse(map['offered_at'] as String),
      inventoryBatchId: map['inventory_batch_id'] as String?,
      status: map['status'] as String? ?? 'pending',
      confirmedQuantityKg: _num(map['confirmed_quantity_kg']),
      confirmedAmount: _num(map['confirmed_amount']),
      adminNotes: map['admin_notes'] as String?,
      confirmedAt: map['confirmed_at'] != null
          ? DateTime.parse(map['confirmed_at'] as String)
          : null,
      askingPricePerKg: _num(map['asking_price_per_kg']),
      currentPricePerKg: _num(map['current_price_per_kg']),
      agreedPricePerKg: _num(map['agreed_price_per_kg']),
      lastProposedBy: map['last_proposed_by'] as String? ?? 'farmer',
      negotiationRound: (map['negotiation_round'] as num?)?.toInt() ?? 1,
      deliveryPhotoUrl: map['delivery_photo_url'] as String?,
      deliveryNote: map['delivery_note'] as String?,
      deliveredAt: map['delivered_at'] != null
          ? DateTime.parse(map['delivered_at'] as String)
          : null,
      receivedAt: map['received_at'] != null
          ? DateTime.parse(map['received_at'] as String)
          : null,
      receiptNote: map['receipt_note'] as String?,
      farmerPhone: map['farmer_phone'] as String?,
      farmerEmail: map['farmer_email'] as String?,
      farmerPhotoUrl: map['farmer_photo_url'] as String?,
      batchNumber: map['batch_number'] as String?,
      harvestDate: map['harvest_date'] != null
          ? DateTime.parse(map['harvest_date'] as String)
          : null,
      category: map['category'] as String?,
      isOnShelfHold: map['is_on_shelf_hold'] as bool? ?? false,
      cancellationRequestedAt: map['cancellation_requested_at'] != null
          ? DateTime.parse(map['cancellation_requested_at'] as String)
          : null,
      cancellationReason: map['cancellation_reason'] as String?,
    );
  }
}

/// One step of a negotiation, from cooperative_offer_events.
class CooperativeOfferEvent {
  final String id;
  final String offerId;
  final int round;

  /// offered | countered | accepted | declined | cancelled | delivered | received
  final String action;

  /// 'farmer' or 'cooperative'
  final String actorRole;
  final String? actorId;
  final double? pricePerKg;
  final double? quantityKg;
  final String? note;
  final DateTime createdAt;

  const CooperativeOfferEvent({
    required this.id,
    required this.offerId,
    required this.round,
    required this.action,
    required this.actorRole,
    this.actorId,
    this.pricePerKg,
    this.quantityKg,
    this.note,
    required this.createdAt,
  });

  bool get byFarmer => actorRole == 'farmer';

  factory CooperativeOfferEvent.fromMap(Map<String, dynamic> map) {
    return CooperativeOfferEvent(
      id: map['id'] as String,
      offerId: map['offer_id'] as String,
      round: (map['round'] as num).toInt(),
      action: map['action'] as String,
      actorRole: map['actor_role'] as String,
      actorId: map['actor_id'] as String?,
      pricePerKg: (map['price_per_kg'] as num?)?.toDouble(),
      quantityKg: (map['quantity_kg'] as num?)?.toDouble(),
      note: map['note'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    );
  }
}
