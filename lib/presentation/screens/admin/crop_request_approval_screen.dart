import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/l10n/localized_labels.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_error_message.dart';
import '../../../data/models/admin_log_message.dart';
import '../../../data/repositories/admin_activity_repository.dart';
import '../../../data/services/market_types_service.dart';
import '../../../data/services/staff_permission_service.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/management_modal.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/view_only_banner.dart';

// ─── Model ─────────────────────────────────────────────────────────────────

class CropRequestItem {
  final String id;
  final String farmerId;
  final String farmerName;
  final String requestedName;
  final String category;
  final String cropType;

  /// The shelf life (days) the Farmer gave for the crop; it becomes the crop's
  /// shelf life on approval. Null for a request made before this was asked.
  final int? shelfLifeDays;
  final String status;
  final DateTime createdAt;
  final DateTime? reviewedAt;

  const CropRequestItem({
    required this.id,
    required this.farmerId,
    required this.farmerName,
    required this.requestedName,
    required this.category,
    required this.cropType,
    this.shelfLifeDays,
    required this.status,
    required this.createdAt,
    this.reviewedAt,
  });
}

// ─── Repository ────────────────────────────────────────────────────────────

class _CropRequestRepository {
  final SupabaseClient _client = Supabase.instance.client;

  Future<List<CropRequestItem>> fetchByStatus(String status) async {
    try {
      const columns =
          'id, farmer_id, requested_name, category, crop_type, status, created_at, reviewed_at';
      Future<List<Map<String, dynamic>>> read(String cols) => _client
          .from('crop_requests')
          .select(cols)
          .eq('status', status)
          .order('created_at', ascending: status == 'pending');
      List<Map<String, dynamic>> rows;
      try {
        rows = await read('$columns, shelf_life_days');
      } on PostgrestException {
        rows = await read(columns);
      }

      if (rows.isEmpty) return [];

      final farmerIds = rows
          .map((r) => r['farmer_id'] as String)
          .toSet()
          .toList();

      final infoRows = await _client
          .from('user_information')
          .select('user_id, full_name')
          .inFilter('user_id', farmerIds);

      final namesByUserId = <String, String>{
        for (final info in infoRows)
          info['user_id'] as String: info['full_name'] as String? ?? '',
      };

      return rows.map((r) {
        final farmerId = r['farmer_id'] as String;
        return CropRequestItem(
          id: r['id'] as String,
          farmerId: farmerId,
          farmerName: namesByUserId[farmerId] ?? '',
          requestedName: r['requested_name'] as String,
          category: r['category'] as String? ?? 'Other',
          cropType: r['crop_type'] as String? ?? '',
          shelfLifeDays: (r['shelf_life_days'] as num?)?.toInt(),
          status: r['status'] as String,
          createdAt: DateTime.parse(r['created_at'] as String),
          reviewedAt: r['reviewed_at'] != null
              ? DateTime.tryParse(r['reviewed_at'] as String)
              : null,
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  Future<Object?> approve(String requestId, {required String cropType}) async {
    try {
      await _client.rpc(
        'approve_crop_request',
        params: {
          'p_request_id': requestId,
          'p_crop_type': cropType,
        },
      );
      return null;
    } catch (e) {
      return e;
    }
  }

  Future<Object?> setShelfLife(String requestId, int days) async {
    try {
      await _client.rpc(
        'set_crop_request_shelf_life',
        params: {'p_request_id': requestId, 'p_days': days},
      );
      return null;
    } catch (e) {
      return e;
    }
  }
}

// ─── Screen ────────────────────────────────────────────────────────────────

/// Crop Request Approval — Admin.
/// Pushed above the shell. Route: /admin/crops/requests
class CropRequestApprovalScreen extends StatefulWidget {
  const CropRequestApprovalScreen({super.key});

  @override
  State<CropRequestApprovalScreen> createState() =>
      _CropRequestApprovalScreenState();
}

class _CropRequestApprovalScreenState extends State<CropRequestApprovalScreen>
    with SingleTickerProviderStateMixin {
  final _repo = _CropRequestRepository();
  late final TabController _tabController;

  bool _isLoading = true;
  List<CropRequestItem> _pending = [];
  List<CropRequestItem> _approved = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _load();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final results = await Future.wait([
      _repo.fetchByStatus('pending'),
      _repo.fetchByStatus('approved'),
    ]);
    if (!mounted) return;
    setState(() {
      _pending = results[0];
      _approved = results[1]
        ..sort(
          (a, b) => (b.reviewedAt ?? b.createdAt).compareTo(
            a.reviewedAt ?? a.createdAt,
          ),
        );
      _isLoading = false;
    });
  }

  void _showReviewModal(CropRequestItem item) {
    if (!requireManage(context, StaffModule.dashboard)) return;
    final l10n = AppLocalizations.of(context);
    final validCodes = MarketTypes.instance.activeTypes
        .map((t) => t.code)
        .toList();
    final effectiveCropType = validCodes.contains(item.cropType)
        ? item.cropType
        : (MarketTypes.instance.defaultCode ?? item.cropType);

    // Only needed for legacy requests that did not carry a shelf life.
    final needsShelfInput = item.shelfLifeDays == null;
    final shelfCtrl = TextEditingController();
    String? shelfError;
    bool isSaving = false;

    showManagementModal(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final cs = Theme.of(ctx).colorScheme;
            final marketColor = MarketTypeDisplay.color(ctx, effectiveCropType);

            Future<void> handleApprove() async {
              if (needsShelfInput) {
                final days = int.tryParse(shelfCtrl.text.trim());
                if (days == null || days < 1 || days > 3650) {
                  setSheet(
                    () => shelfError = shelfCtrl.text.trim().isEmpty
                        ? l10n.cropMgmtShelfLifeRequired
                        : l10n.cropMgmtShelfLifeInvalid,
                  );
                  return;
                }
                setSheet(() => isSaving = true);
                final failure = await _repo.setShelfLife(item.id, days);
                if (failure != null) {
                  if (!ctx.mounted) return;
                  setSheet(() => isSaving = false);
                  PostActionFeedback.error(ctx, friendlyError(l10n, failure));
                  return;
                }
              }

              setSheet(() => isSaving = true);
              final failure = await _repo.approve(
                item.id,
                cropType: effectiveCropType,
              );
              if (failure == null) {
                AdminActivityRepository().log(
                  module: 'crops',
                  actionType: 'approved',
                  message: AdminLogMessage('adminLogCropRequestApproved', {
                    'farmer': item.farmerName,
                    'crop': item.requestedName,
                  }),
                  referenceId: item.id,
                );
              } else {
                if (!ctx.mounted) return;
                setSheet(() => isSaving = false);
                PostActionFeedback.error(ctx, friendlyError(l10n, failure));
                return;
              }
              if (!ctx.mounted) return;
              Navigator.pop(ctx);
              if (!mounted) return;
              _load();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(l10n.cropRequestApprovedToast),
                  backgroundColor: AppConstants.midGreen,
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }

            return ManagementModalShell(
              title: item.requestedName,
              subtitle:
                  '${item.farmerName.isEmpty ? l10n.enhUnknown : item.farmerName} · ${localizeBuiltinLabel(l10n, item.category)}',
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              l10n.cropRequestCropTypeLabel,
                              style: GoogleFonts.inter(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: marketColor.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(
                                  AppConstants.radiusFull,
                                ),
                              ),
                              child: Text(
                                MarketTypes.instance.label(effectiveCropType),
                                style: GoogleFonts.inter(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: marketColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (item.shelfLifeDays != null) ...[
                          const SizedBox(height: 10),
                          Divider(
                            height: 1,
                            color: cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                l10n.shelfLifeLabel,
                                style: GoogleFonts.inter(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                '${item.shelfLifeDays} ${l10n.shelfDaysUnit}',
                                style: GoogleFonts.poppins(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (needsShelfInput) ...[
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: shelfCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      onChanged: (_) {
                        if (shelfError != null) {
                          setSheet(() => shelfError = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: '${l10n.shelfLifeLabel} *',
                        hintText: l10n.cropMgmtShelfLifeHint,
                        suffixText: l10n.shelfDaysUnit,
                        errorText: shelfError,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.cropMgmtShelfLifeHelp,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.cropRequestApprovingNote,
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            height: 1.45,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              footer: SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: isSaving ? null : handleApprove,
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(l10n.farmerMgmtApproveAction),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: SafeArea(
        child: Column(
          children: [
            SubPageTopBar(
              title: l10n.cropRequestTitle,
              onBack: () => context.pop(),
            ),
            const ViewOnlyBanner(module: StaffModule.dashboard),
            TabBar(
              controller: _tabController,
              labelColor: cs.primary,
              unselectedLabelColor: cs.onSurfaceVariant,
              indicatorColor: cs.primary,
              labelStyle: GoogleFonts.poppins(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: GoogleFonts.poppins(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
              tabs: [
                Tab(text: l10n.cropRequestPendingTab(_pending.length)),
                Tab(text: l10n.cropRequestReviewedTab(_approved.length)),
              ],
            ),
            Expanded(
              child: _isLoading
                  ? const Padding(
                      padding: EdgeInsets.all(16),
                      child: SkeletonList(),
                    )
                  : TabBarView(
                      controller: _tabController,
                      children: [
                        _buildList(_pending, cs, sagana, isPending: true),
                        _buildList(_approved, cs, sagana, isPending: false),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(
    List<CropRequestItem> items,
    ColorScheme cs,
    SaganaColors sagana, {
    required bool isPending,
  }) {
    final l10n = AppLocalizations.of(context);
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isPending
                    ? Icons.inbox_outlined
                    : Icons.check_circle_outline_rounded,
                size: 40,
                color: cs.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 10),
              Text(
                isPending ? l10n.cropRequestNoPending : l10n.cropRequestNoReviewed,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          final item = items[i];
          final statusColor =
              isPending ? AppConstants.amber : AppConstants.successGreen;
          final marketColor = MarketTypeDisplay.color(context, item.cropType);
          final marketLabel = item.cropType.isNotEmpty
              ? MarketTypes.instance.label(item.cropType)
              : null;

          return InkWell(
            onTap: isPending ? () => _showReviewModal(item) : null,
            borderRadius: BorderRadius.circular(AppConstants.radiusLg),
            child: Container(
              padding: const EdgeInsets.all(AppConstants.spacingMd),
              decoration: BoxDecoration(
                color: sagana.cardBackground,
                borderRadius: BorderRadius.circular(AppConstants.radiusLg),
                border: Border(left: BorderSide(color: statusColor, width: 4)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.requestedName,
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w700,
                            fontSize: 14.5,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${item.farmerName.isEmpty ? l10n.enhUnknown : item.farmerName} · ${localizeBuiltinLabel(l10n, item.category)}',
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        if (marketLabel != null || item.shelfLifeDays != null) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (marketLabel != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: marketColor.withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(
                                      AppConstants.radiusFull,
                                    ),
                                  ),
                                  child: Text(
                                    marketLabel,
                                    style: GoogleFonts.inter(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: marketColor,
                                    ),
                                  ),
                                ),
                              if (item.shelfLifeDays != null)
                                Text(
                                  l10n.cropRequestShelfLifeLine(
                                    item.shelfLifeDays!,
                                  ),
                                  style: GoogleFonts.inter(
                                    fontSize: 11.5,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (isPending &&
                      StaffPermissions.instance.canManage(StaffModule.dashboard))
                    Icon(
                      Icons.chevron_right_rounded,
                      color: cs.onSurfaceVariant,
                    )
                  else
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppConstants.successGreen.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(
                          AppConstants.radiusFull,
                        ),
                      ),
                      child: Text(
                        item.status.toUpperCase(),
                        style: GoogleFonts.inter(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppConstants.successGreen,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
