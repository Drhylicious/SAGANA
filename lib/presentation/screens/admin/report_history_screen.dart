import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../data/models/export_model.dart';
import '../../../data/services/hive_service.dart';
import '../../../data/services/report_download_service.dart';
import '../../../data/services/staff_permission_service.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/loan_choice_chip.dart';
import '../../widgets/report_summary_widgets.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/view_only_banner.dart';

/// Report History — Admin.
/// Pushed above the shell. Route: /admin/reports/history
///
/// Single organized archive for all previously generated and exported reports
/// (PDF and CSV), replacing the duplicate Recent Reports / Recent Exports lists.
class ReportHistoryScreen extends StatefulWidget {
  const ReportHistoryScreen({super.key});

  @override
  State<ReportHistoryScreen> createState() => _ReportHistoryScreenState();
}

class _ReportHistoryScreenState extends State<ReportHistoryScreen> {
  final _downloadService = ReportDownloadService();
  final _searchCtrl = TextEditingController();

  List<ExportHistoryEntry> _entries = [];
  String? _formatFilter; // null = All, 'pdf', 'csv'
  String _search = '';
  bool _isDownloading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _load() {
    final raw = HiveService.getExportHistory();
    setState(() {
      _entries = raw.map(ExportHistoryEntry.fromMap).toList();
    });
  }

  List<ExportHistoryEntry> get _searched {
    final q = _search.trim().toLowerCase();
    if (q.isEmpty) return _entries;
    return _entries.where((e) {
      final haystack = [
        ...e.moduleLabels,
        e.fileName,
        e.periodLabel,
        e.format,
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();
  }

  List<ExportHistoryEntry> get _visible {
    final list = _searched;
    if (_formatFilter == null) return list;
    return list.where((e) => e.format == _formatFilter).toList();
  }

  int _count(String? format) {
    final list = _searched;
    if (format == null) return list.length;
    return list.where((e) => e.format == format).length;
  }

  Future<void> _download(ExportHistoryEntry entry) async {
    if (_isDownloading || !requireManage(context, StaffModule.reports)) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _isDownloading = true);
    try {
      final saved = await _downloadService.save(entry.filePath);
      if (!mounted) return;
      PostActionFeedback.success(context, l10n.exportDownloadSaved(saved));
    } catch (error) {
      if (!mounted) return;
      final code = error is PlatformException ? error.code : 'save_failed';
      final reason = switch (code) {
        'permission_denied' => l10n.exportDownloadPermissionDenied,
        'file_missing' => l10n.exportFileMissing,
        'unsupported_platform' => l10n.exportDownloadUnsupported,
        _ => l10n.exportDownloadError,
      };
      PostActionFeedback.error(context, reason);
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  Future<void> _share(ExportHistoryEntry entry) async {
    if (_isDownloading || !requireManage(context, StaffModule.reports)) return;
    final l10n = AppLocalizations.of(context);
    final file = File(entry.filePath);
    if (!await file.exists()) {
      if (!mounted) return;
      PostActionFeedback.error(context, l10n.exportFileMissing);
      return;
    }
    await Share.shareXFiles([XFile(entry.filePath)]);
  }

  Future<void> _delete(ExportHistoryEntry entry) async {
    if (_isDownloading || !requireManage(context, StaffModule.reports)) return;
    final file = File(entry.filePath);
    if (await file.exists()) {
      await file.delete();
    }
    await HiveService.removeExportHistoryEntry(entry.id);
    if (!mounted) return;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;
    final canManage = canManageModule(StaffModule.reports);
    final visible = _visible;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          SubPageTopBar(
            title: 'Report History',
            onBack: () => context.pop(),
          ),
          const ViewOnlyBanner(module: StaffModule.reports),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingSafeH,
              AppConstants.spacingGutter,
              AppConstants.spacingSafeH,
              0,
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _search = v),
              style: GoogleFonts.inter(fontSize: 14, color: cs.onSurface),
              decoration: InputDecoration(
                hintText: 'Search by report, period, or file name',
                hintStyle: GoogleFonts.inter(fontSize: 13, color: cs.outline),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: cs.outline,
                  size: 22,
                ),
                suffixIcon: _search.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          color: cs.outline,
                          size: 18,
                        ),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _search = '');
                        },
                      )
                    : null,
              ),
            ),
          ),
          SizedBox(
            height: 54,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(
                AppConstants.spacingSafeH,
                8,
                AppConstants.spacingSafeH,
                8,
              ),
              children: [
                LoanChoiceChip(
                  label: '${l10n.reportsAll} (${_count(null)})',
                  selected: _formatFilter == null,
                  selectedColor: AppConstants.primaryGreen,
                  onTap: () => setState(() => _formatFilter = null),
                ),
                const SizedBox(width: 8),
                LoanChoiceChip(
                  label: 'PDF (${_count('pdf')})',
                  selected: _formatFilter == 'pdf',
                  selectedColor: AppConstants.primaryGreen,
                  onTap: () => setState(() => _formatFilter = 'pdf'),
                ),
                const SizedBox(width: 8),
                LoanChoiceChip(
                  label: 'CSV (${_count('csv')})',
                  selected: _formatFilter == 'csv',
                  selectedColor: AppConstants.primaryGreen,
                  onTap: () => setState(() => _formatFilter = 'csv'),
                ),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ReportEmptyState(
                        message: _entries.isEmpty
                            ? l10n.exportNoHistoryYet
                            : 'No matching reports found.',
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(
                      AppConstants.spacingSafeH,
                      4,
                      AppConstants.spacingSafeH,
                      32,
                    ),
                    itemCount: visible.length,
                    itemBuilder: (_, i) => _buildEntryCard(
                      visible[i],
                      l10n,
                      cs,
                      sagana,
                      canManage,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEntryCard(
    ExportHistoryEntry entry,
    AppLocalizations l10n,
    ColorScheme cs,
    SaganaColors sagana,
    bool canManage,
  ) {
    final isPdf = entry.format == 'pdf';
    final enabled = canManage && !_isDownloading;
    final actionStyle = TextButton.styleFrom(
      foregroundColor: cs.primary,
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
    );

    return Container(
      margin: const EdgeInsets.only(bottom: AppConstants.spacingSm),
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingMd,
        AppConstants.spacingMd,
        AppConstants.spacingSm,
        AppConstants.spacingSm,
      ),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(color: cs.outline.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppConstants.radiusSm),
                ),
                child: Icon(
                  isPdf
                      ? Icons.picture_as_pdf_rounded
                      : Icons.table_chart_rounded,
                  color: cs.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppConstants.spacingMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.moduleLabels.join(', '),
                      style: GoogleFonts.poppins(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                        color: cs.onSurface,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${entry.periodLabel} · '
                      '${DateFormat('MMM d, yyyy · h:mm a').format(entry.generatedAt)}',
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.fileName,
                      style: GoogleFonts.inter(
                        fontSize: 10.5,
                        color: cs.outline,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (isPdf ? AppConstants.errorRed : AppConstants.buyerBlue)
                      .withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppConstants.radiusFull),
                ),
                child: Text(
                  entry.format.toUpperCase(),
                  style: GoogleFonts.poppins(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: isPdf
                        ? AppConstants.errorRed
                        : AppConstants.buyerBlue,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: enabled ? () => _download(entry) : null,
                icon: const Icon(Icons.download_rounded, size: 16),
                label: Text(l10n.exportDownloadButton),
                style: actionStyle,
              ),
              TextButton.icon(
                onPressed: enabled ? () => _share(entry) : null,
                icon: const Icon(Icons.ios_share_rounded, size: 16),
                label: Text(l10n.exportShareButton),
                style: actionStyle,
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                color: AppConstants.errorRed,
                tooltip: l10n.exportDeleteButton,
                visualDensity: VisualDensity.compact,
                onPressed: !enabled ? null : () => _delete(entry),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
