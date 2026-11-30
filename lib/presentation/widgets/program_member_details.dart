import '../../core/utils/member_access.dart';
import 'package:intl/intl.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/utils/quantity_utils.dart';
import '../../data/models/farmer_profile_model.dart';
import '../../data/models/program_model.dart';
import '../../data/repositories/farmer_details_repository.dart';
import '../../data/repositories/program_repository.dart';
import 'management_modal.dart';
import 'request_card.dart';

/// One member's participation in one program, opened from Manage Members. Read-only:
/// the actions (distribute, review, receive a return) stay on the member's card.
///
/// What it shows depends on the program:
///  * every program: who the Farmer is (contact, farm), when they asked to join and who
///    approved it, and a link to the full Farmer profile (which Managers and Officers
///    can already open);
///  * Distribution: what was given (the Inventory item's unit), the outcome the Farmer
///    reported, its evidence review and field verification, and the Harvest Return or
///    the cooperative's decision for a failed one;
///  * Product Sales: the member discount, how many orders, the total spent, what the
///    discount saved, and the latest purchases.
Future<void> showProgramMemberDetails(
  BuildContext context, {
  required CooperativeProgram program,
  required ProgramMember member,
  String? itemUnit,
  String? itemName,
  ProgramMemberOutcome? outcome,
  ProgramSaleShare? share,
  List<ProgramSaleShare> shares = const [],
  ProgramRepository? repo,
  FarmerDetailsRepository? farmerRepo,
}) {
  return showManagementModal<void>(
    context: context,
    builder: (ctx) => ManagementModalShell(
      title: AppLocalizations.of(ctx).memDetailsTitle,
      body: ProgramMemberDetails(
        program: program,
        member: member,
        itemUnit: itemUnit,
        itemName: itemName,
        outcome: outcome,
        share: share,
        shares: shares,
        repo: repo ?? ProgramRepository(),
        farmerRepo: farmerRepo ?? FarmerDetailsRepository(),
      ),
    ),
  );
}

class ProgramMemberDetails extends StatefulWidget {
  final CooperativeProgram program;
  final ProgramMember member;
  final String? itemUnit;
  final String? itemName;
  final ProgramMemberOutcome? outcome;
  final ProgramSaleShare? share;
  final List<ProgramSaleShare> shares;
  final ProgramRepository repo;
  final FarmerDetailsRepository farmerRepo;

  const ProgramMemberDetails({
    super.key,
    required this.program,
    required this.member,
    required this.repo,
    required this.farmerRepo,
    this.itemUnit,
    this.itemName,
    this.outcome,
    this.share,
    this.shares = const [],
  });

  @override
  State<ProgramMemberDetails> createState() => _ProgramMemberDetailsState();
}

class _ProgramMemberDetailsState extends State<ProgramMemberDetails> {
  bool _loading = true;
  FarmerProfileModel? _profile;
  MemberJoinInfo? _join;
  List<ProgramPurchase> _purchases = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  // Each part loads on its own, so one that fails leaves the rest on screen (and the
  // view never stays on its spinner).
  Future<T> _safe<T>(Future<T> Function() load, T fallback) async {
    try {
      return await load();
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _load() async {
    final m = widget.member;
    final profile = _safe<FarmerProfileModel?>(
      () => widget.farmerRepo.fetchFarmerProfile(m.farmerId),
      null,
    );
    final join = _safe<MemberJoinInfo?>(
      () => widget.repo.fetchMemberJoinInfo(widget.program.id, m.farmerId),
      null,
    );
    final purchases = widget.program.isSalesProgram
        ? _safe<List<ProgramPurchase>>(
            () =>
                widget.repo.fetchMemberPurchases(widget.program.id, m.farmerId),
            const [],
          )
        : Future<List<ProgramPurchase>>.value(const []);
    final p = await profile;
    final j = await join;
    final pu = await purchases;
    if (!mounted) return;
    setState(() {
      _profile = p;
      _join = j;
      _purchases = pu;
      _loading = false;
    });
  }

  static String _date(DateTime d) {
    final months = DateFormat.MMM().dateSymbols.SHORTMONTHS;
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  String _role(AppLocalizations l10n, String? role) =>
      role == 'officer' ? l10n.staffRoleOfficer : l10n.staffRoleManager;

  Widget _section(String title, List<Widget> children) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: GoogleFonts.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: cs.primary,
            ),
          ),
          const SizedBox(height: 4),
          ...children,
        ],
      ),
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Text(
      text,
      style: GoogleFonts.inter(
        fontSize: 12,
        height: 1.4,
        fontStyle: FontStyle.italic,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  // ── sections ──────────────────────────────────────────────────────────────

  Widget _header(AppLocalizations l10n) {
    final m = widget.member;
    final cs = Theme.of(context).colorScheme;
    final initials = m.farmerName
        .trim()
        .split(' ')
        .where((p) => p.isNotEmpty)
        .map((p) => p[0])
        .take(2)
        .join()
        .toUpperCase();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: AppConstants.primaryContainer,
            child: Text(
              initials.isEmpty ? '?' : initials,
              style: GoogleFonts.poppins(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.farmerName,
                  style: GoogleFonts.poppins(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  widget.program.programName,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _contactAndJoining(AppLocalizations l10n) {
    final m = widget.member;
    final p = _profile;
    final j = _join;
    final phone = (p?.phoneNumber ?? '').trim();
    final farm = (p?.farmAddress ?? '').trim();
    // The e-mail is shown only when it has been verified (the same rule the profile uses:
    // the contact e-mail equals the last address proven with a code). Unverified: not shown.
    final email = (p != null && p.isContactEmailVerified)
        ? (p.contactEmail ?? '').trim()
        : '';
    return _section(l10n.memDetailsJoining, [
      RequestDetailRow(
        label: l10n.memDetailsContact,
        value: phone.isEmpty ? l10n.memDetailsNone : phone,
      ),
      if (email.isNotEmpty)
        RequestDetailRow(
          key: const Key('memberVerifiedEmail'),
          label: l10n.memDetailsEmail,
          value: email,
        ),
      RequestDetailRow(
        label: l10n.memDetailsFarm,
        value: farm.isEmpty ? l10n.memDetailsNone : farm,
      ),
      if (j?.requestedAt != null)
        RequestDetailRow(
          label: l10n.memDetailsRequestedOn,
          value: _date(j!.requestedAt!),
        ),
      RequestDetailRow(label: l10n.reqEnrolledOn, value: _date(m.enrolledAt)),
      if (j != null && j.reviewedAt != null)
        RequestDetailRow(
          label: l10n.memDetailsApprovedBy,
          value: j.reviewerName == null
              ? _date(j.reviewedAt!)
              : l10n.memDetailsByLine(
                  j.reviewerName!,
                  _role(l10n, j.reviewerRole),
                  _date(j.reviewedAt!),
                ),
        )
      else if (j == null)
        _note(l10n.reqEnrolledDirect),
    ]);
  }

  Widget _distribution(AppLocalizations l10n) {
    final m = widget.member;
    final unit = (m.distributedUnit ?? widget.itemUnit)?.trim();
    final name = m.distributedItemName ?? widget.itemName;
    final what = [
      if (m.quantityGiven != null) formatQuantityGrouped(m.quantityGiven!),
      if (unit != null && unit.isNotEmpty) unit,
      if (name != null && name.isNotEmpty) name,
    ].join(' ');
    return _section(l10n.memDetailsDistribution, [
      if (!m.isDistributed)
        _note(l10n.memDetailsNotYetReceived)
      else
        RequestDetailRow(
          label: l10n.memDetailsReceived,
          value: '$what · ${_date(m.distributedAt!)}',
          emphasize: true,
        ),
      if (widget.outcome != null) ...[
        if (widget.outcome!.batchNumber.isNotEmpty)
          RequestDetailRow(
            label: 'Batch Number',
            value: widget.outcome!.batchNumber,
          ),
        RequestDetailRow(
          label: 'Status',
          value: switch (widget.outcome!.itemStatus) {
            DistributedItemStatus.rottenLost => l10n.shelfFilterRotten,
            DistributedItemStatus.unavailable => l10n.shelfTagUnavailable,
            DistributedItemStatus.soldOut => l10n.listingStateSoldOut,
            DistributedItemStatus.available => widget.outcome!.isAvailableOnMarketplace
                ? (widget.outcome!.marketLinkingActive
                    ? '${l10n.listingStateAvailable} · Market Linking'
                    : '${l10n.listingStateAvailable} · Listed (${formatQuantity(widget.outcome!.listedQty)} ${widget.outcome!.unit})')
                : l10n.listingStateAvailable,
          },
        ),
        RequestDetailRow(
          label: 'Sold / Remaining',
          value:
              '${formatQuantity(widget.outcome!.soldQty)} ${widget.outcome!.unit} sold · ${formatQuantity(widget.outcome!.remainingQty)} ${widget.outcome!.unit} remaining',
        ),
        if (widget.outcome!.rottenQty > 0)
          RequestDetailRow(
            label: 'Rotten / Lost',
            value:
                '${formatQuantity(widget.outcome!.rottenQty)} ${widget.outcome!.unit}',
          ),
      ],
      ...() {
        final allShares = widget.shares.isNotEmpty
            ? widget.shares
            : [if (widget.share != null) widget.share!];
        if (allShares.isNotEmpty) {
          final totalGross = allShares.fold<double>(
            0,
            (sum, s) => sum + s.grossAmount,
          );
          final totalOwed = allShares.fold<double>(
            0,
            (sum, s) => sum + s.amountOwed,
          );
          final unpaidOwed = allShares
              .where((s) => !s.isPaid)
              .fold<double>(0, (sum, s) => sum + s.amountOwed);
          final pct = allShares.first.sharePercent;
          final statusText = unpaidOwed <= 0
              ? 'Paid'
              : (unpaidOwed < totalOwed
                    ? '₱${unpaidOwed.toStringAsFixed(2)} Unpaid'
                    : 'Unpaid');
          return <Widget>[
            RequestDetailRow(
              label: 'Gross Sale',
              value: '₱${totalGross.toStringAsFixed(2)}',
            ),
            RequestDetailRow(
              label: 'Cooperative Share (${formatQuantity(pct)}%)',
              value: '₱${totalOwed.toStringAsFixed(2)} · $statusText',
              emphasize: true,
            ),
            if (allShares.length > 1)
              for (final s in allShares)
                RequestDetailRow(
                  label:
                      '${formatQuantity(s.quantitySold)} ${s.unit} · Gross ₱${s.grossAmount.toStringAsFixed(2)}',
                  value:
                      '₱${s.amountOwed.toStringAsFixed(2)} · ${s.isPaid ? 'Paid' : 'Unpaid'}',
                ),
          ];
        }
        if (widget.program.hasCooperativeShare) {
          return <Widget>[
            RequestDetailRow(
              label: 'Cooperative Share',
              value: '${formatQuantity(widget.program.cooperativeSharePercent)}%',
            ),
          ];
        }
        return const <Widget>[];
      }(),
    ]);
  }

  Widget _purchasesSection(AppLocalizations l10n) {
    final all = _purchases;
    // Only completed orders count as spent (handed over, cash recorded, confirmed).
    final paid = all.where((p) => p.status == 'completed').toList();
    final spent = paid.fold<double>(0, (s, p) => s + p.totalAmount);
    final saved = paid.fold<double>(0, (s, p) => s + p.discountAmount);
    final last = all.isEmpty ? null : all.first;
    String peso(double v) => '₱${v.toStringAsFixed(2)}';
    return _section(l10n.memDetailsPurchases, [
      if (widget.program.hasMemberDiscount)
        RequestDetailRow(
          label: l10n.reqMembership,
          value: l10n.catMemberBenefitEnrolled(
            formatQuantity(widget.program.memberDiscountPercent),
          ),
        ),
      if (all.isEmpty)
        _note(l10n.memDetailsNoPurchases)
      else ...[
        RequestDetailRow(label: l10n.memDetailsOrders, value: '${all.length}'),
        RequestDetailRow(
          label: l10n.memDetailsSpent,
          value: peso(spent),
          emphasize: true,
        ),
        if (saved > 0)
          RequestDetailRow(label: l10n.memDetailsSaved, value: peso(saved)),
        if (last != null)
          RequestDetailRow(
            label: l10n.memDetailsLastPurchase,
            value: _date(last.requestedAt),
          ),
        const SizedBox(height: 8),
        Text(
          l10n.memDetailsRecent,
          style: GoogleFonts.inter(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        for (final p in all.take(5))
          RequestDetailRow(
            label: '${formatQuantity(p.quantity)} ${p.unit} ${p.itemName}'
                .trim(),
            value: '${peso(p.netAmount)} · ${_statusLabel(l10n, p.status)}',
          ),
      ],
    ]);
  }

  String _statusLabel(AppLocalizations l10n, String s) =>
      adminOrderStatusLabel(l10n, s);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isSales = widget.program.isSalesProgram;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(l10n),
        _contactAndJoining(l10n),
        if (isSales) ...[
          _purchasesSection(l10n),
        ] else ...[
          _distribution(l10n),
        ],
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const Key('memberViewProfile'),
            icon: const Icon(Icons.person_outline_rounded, size: 18),
            label: Text(l10n.memDetailsViewProfile),
            onPressed: () {
              final id = widget.member.farmerId;
              final router = GoRouter.of(context);
              Navigator.of(context).pop();
              router.push(farmerDetailsLocation(id));
            },
          ),
        ),
      ],
    );
  }
}
