import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import '../../data/services/auth_service.dart';
import '../../data/services/hive_service.dart';

/// Shows the one-time welcome Congratulations for a newly onboarded account,
/// worded for [role] ('farmer', 'buyer' or 'officer'). The database decides
/// whether it is still owed (`claim_welcome_congrats` returns true exactly once,
/// and never for an existing account, a password reset or an unapproved Farmer),
/// so calling this on every landing screen visit is safe.
Future<void> maybeShowWelcomeCongratulations(
  BuildContext context, {
  required String role,
}) async {
  if (HiveService.getUserRole() != role) return;
  final owed = await AuthService.claimWelcomeCongratulations();
  if (!owed || !context.mounted) return;
  await showFarmerCongratulationsDialog(context, role: role);
}

/// Shared Congratulations dialog shown when:
///   1. A Farmer taps Continue to SAGANA after approval (Pending Applicant),
///   2. A Manager-created Farmer completes their first login,
///   3. A Buyer or an Officer completes their first login.
/// (The function name is kept; [role] picks the wording.)
Future<bool?> showFarmerCongratulationsDialog(
  BuildContext context, {
  bool showLater = false,
  String role = 'farmer',
}) {
  final l10n = AppLocalizations.of(context);
  final cs = Theme.of(context).colorScheme;
  final badge = role == 'buyer'
      ? l10n.congratsBuyerBadge
      : role == 'officer'
      ? l10n.congratsOfficerBadge
      : l10n.farmerDetailsActiveMemberBadge;
  final body = role == 'buyer'
      ? l10n.congratsBuyerBody
      : role == 'officer'
      ? l10n.congratsOfficerBody
      : l10n.pendingApprovalDialogBody;

  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusXl),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, 28, 24, showLater ? 20 : 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: AppConstants.primaryGreen.withValues(alpha: 0.08),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    color: AppConstants.primaryGreen.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.verified_rounded,
                    size: 32,
                    color: AppConstants.primaryGreen,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: AppConstants.primaryGreen.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppConstants.radiusFull),
              ),
              child: Text(
                badge,
                style: GoogleFonts.inter(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                  color: AppConstants.primaryGreen,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.pendingApprovalDialogTitle,
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                height: 1.55,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(
                  backgroundColor: AppConstants.primaryGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  ),
                ),
                child: Text(
                  l10n.pendingContinueButton,
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (showLater) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    side: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.7),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppConstants.radiusMd,
                      ),
                    ),
                  ),
                  child: Text(
                    l10n.pendingLater,
                    style: GoogleFonts.poppins(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
