import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import 'management_modal.dart';

/// Step 1 of a Disapprove / Suspend / Restrict flow: the reason, which is
/// required.
///
/// Uses [ManagementModalShell] and [ManagementModalActions]: a header with the
/// title, a labeled reason field, and one footer row with Cancel and the main
/// action side by side. The main action stays off until a reason is typed.
/// Returns the trimmed reason, or null when cancelled or closed.
Future<String?> promptReason({
  required BuildContext context,
  required String title,
  required String hint,
  required String actionLabel,
}) {
  return showManagementModal<String>(
    context: context,
    builder: (ctx) => _ReasonModal(
      title: title,
      hint: hint,
      actionLabel: actionLabel,
    ),
  );
}

/// Owns the text controller, so it is disposed with the modal and not while the
/// closing animation is still showing the field.
class _ReasonModal extends StatefulWidget {
  final String title;
  final String hint;
  final String actionLabel;
  const _ReasonModal({
    required this.title,
    required this.hint,
    required this.actionLabel,
  });

  @override
  State<_ReasonModal> createState() => _ReasonModalState();
}

class _ReasonModalState extends State<_ReasonModal> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final reason = _ctrl.text.trim();
    return ManagementModalShell(
      title: widget.title,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _ctrl,
            autofocus: true,
            minLines: 3,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            style: GoogleFonts.inter(fontSize: 13.5, color: cs.onSurface),
            decoration: InputDecoration(
              hintText: widget.hint,
              hintStyle: GoogleFonts.inter(
                fontSize: 13,
                color: cs.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              filled: true,
              fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.35),
              contentPadding: const EdgeInsets.all(14),
            ),
          ),
        ],
      ),
      footer: ManagementModalActions(
        cancelLabel: AppLocalizations.of(context).farmerMgmtCancel,
        primaryLabel: widget.actionLabel,
        onPrimary: reason.isEmpty ? null : () => Navigator.pop(context, reason),
      ),
    );
  }
}

/// Step 2: the summary to confirm. Back returns false and the main action true;
/// [danger] highlights the summary as destructive and makes the main action red.
/// Closing the modal returns null.
Future<bool?> confirmSummary({
  required BuildContext context,
  required String title,
  required List<String> lines,
  required String actionLabel,
  bool danger = false,
}) {
  return showManagementModal<bool>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      final kvLines = <(String, String)>[];
      final noteLines = <String>[];
      for (final raw in lines) {
        final idx = raw.indexOf(':');
        if (idx > 0 && idx < 24 && idx + 1 < raw.length) {
          kvLines.add((
            raw.substring(0, idx).trim(),
            raw.substring(idx + 1).trim(),
          ));
        } else {
          noteLines.add(raw);
        }
      }

      return ManagementModalShell(
        title: title,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (kvLines.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: danger
                      ? AppConstants.errorRed.withValues(alpha: 0.05)
                      : cs.surfaceContainerHighest.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  border: Border.all(
                    color: danger
                        ? AppConstants.errorRed.withValues(alpha: 0.22)
                        : cs.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < kvLines.length; i++) ...[
                      if (i > 0) ...[
                        const SizedBox(height: 10),
                        Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.3),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Text(
                        kvLines[i].$1,
                        style: GoogleFonts.inter(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        kvLines[i].$2,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.4,
                          color: cs.onSurface,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            for (final note in noteLines) ...[
              SizedBox(height: kvLines.isNotEmpty ? 12 : 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      danger
                          ? Icons.info_outline_rounded
                          : Icons.check_circle_outline_rounded,
                      size: 16,
                      color: danger ? AppConstants.errorRed : cs.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      note,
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
          ],
        ),
        footer: ManagementModalActions(
          cancelLabel: AppLocalizations.of(ctx).farmerMgmtBack,
          onCancel: () => Navigator.pop(ctx, false),
          primaryLabel: actionLabel,
          isDestructive: danger,
          onPrimary: () => Navigator.pop(ctx, true),
        ),
      );
    },
  );
}
