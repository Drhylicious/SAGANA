import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants/app_constants.dart';
import '../../core/constants/farmer_registration_address.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/sagana_colors.dart';
import '../../data/repositories/capital_share_rates_repository.dart';
import '../../data/services/membership_document_service.dart';
import '../../data/services/offline_cache.dart';
import 'app_dropdown_field.dart';
import 'app_multi_select_field.dart';
import 'auth_visuals.dart';

/// Shared lookups for the 5-step Farmer application (works online and from
/// OfflineCache for signed-in staff/farmers).
class FarmerApplicationLookups {
  FarmerApplicationLookups._();

  @visibleForTesting
  static List<String>? debugOwnershipOverride;

  @visibleForTesting
  static List<String>? debugCropsOverride;

  @visibleForTesting
  static double? debugMonthlyContributionOverride;

  static Future<double> fetchMonthlyContributionAmount() async {
    if (debugMonthlyContributionOverride != null) {
      return debugMonthlyContributionOverride!;
    }
    return CapitalShareRatesRepository().fetchMembershipContributionAmount();
  }

  static Future<List<String>> fetchOwnershipTypes() async {
    if (debugOwnershipOverride != null) return debugOwnershipOverride!;
    try {
      final rows = await OfflineCache.load(
        screen: 'farm_ownership_types',
        fetch: () => Supabase.instance.client
            .from('farm_ownership_types')
            .select('name')
            .eq('is_active', true)
            .order('sort_order')
            .order('name'),
      );
      final list = rows
          .map((r) => (r['name'] as String?)?.trim() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
      if (list.isNotEmpty) return list;
    } catch (_) {}
    return const ['Owned', 'Leased', 'Communal'];
  }

  static Future<List<String>> fetchAvailableCrops() async {
    if (debugCropsOverride != null) return debugCropsOverride!;
    try {
      final rows = await OfflineCache.load(
        screen: 'app_crop_master_names',
        fetch: () => Supabase.instance.client
            .from('crop_master')
            .select('crop_name')
            .eq('is_active', true)
            .order('crop_name'),
      );
      return rows
          .map((r) => (r['crop_name'] as String?)?.trim() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }
}

/// Step 2: Farm Information (replaces Address Information).
/// All fields are required except Primary Crops (optional) and Building.
class FarmInformationStepSection extends StatelessWidget {
  final TextEditingController farmNameCtrl;
  final TextEditingController streetCtrl;
  final TextEditingController buildingCtrl;
  final TextEditingController houseNoCtrl;
  final TextEditingController landAreaCtrl;
  final TextEditingController yearsFarmingCtrl;
  final String? ownershipType;
  final List<String> ownershipOptions;
  final ValueChanged<String?> onOwnershipChanged;
  final List<String> availableCrops;
  final List<String> selectedCrops;
  final ValueChanged<String> onToggleCrop;

  const FarmInformationStepSection({
    super.key,
    required this.farmNameCtrl,
    required this.streetCtrl,
    required this.buildingCtrl,
    required this.houseNoCtrl,
    required this.landAreaCtrl,
    required this.yearsFarmingCtrl,
    required this.ownershipType,
    required this.ownershipOptions,
    required this.onOwnershipChanged,
    required this.availableCrops,
    required this.selectedCrops,
    required this.onToggleCrop,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Farm Address
        Text(
          l10n.appFarmAddressTitle,
          style: GoogleFonts.poppins(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: sagana.cardBackground,
            borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            border: Border.all(color: cs.outline.withValues(alpha: 0.22)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.location_on_outlined,
                    size: 18,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${FarmerRegistrationAddress.barangayName}, '
                      '${FarmerRegistrationAddress.cityName}, '
                      '${FarmerRegistrationAddress.provinceName}, '
                      '${FarmerRegistrationAddress.regionName} '
                      '${FarmerRegistrationAddress.postalCode}',
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                        height: 1.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l10n.registerAddressFixedNote,
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  height: 1.4,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: streetCtrl,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: authFieldDecoration(
            context: context,
            label: l10n.appFarmStreetLabel,
            icon: Icons.signpost_outlined,
          ),
          validator: (v) => (v == null || v.trim().isEmpty)
              ? l10n.registerFieldRequired
              : null,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: buildingCtrl,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: authFieldDecoration(
            context: context,
            label: l10n.registerBuildingLabel,
            icon: Icons.apartment_outlined,
          ),
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: houseNoCtrl,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.next,
          decoration: authFieldDecoration(
            context: context,
            label: l10n.appFarmHouseNoLabel,
            icon: Icons.home_outlined,
          ),
          validator: (v) => (v == null || v.trim().isEmpty)
              ? l10n.registerFieldRequired
              : null,
        ),
        const SizedBox(height: 18),

        // 2. Basic Information
        Text(
          l10n.appFarmBasicInfoTitle,
          style: GoogleFonts.poppins(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: farmNameCtrl,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            labelText: l10n.appFarmNameLabel,
            hintText: l10n.appFarmNameHint,
            prefixIcon: const Icon(Icons.agriculture_rounded),
          ),
          validator: (v) => (v == null || v.trim().isEmpty)
              ? l10n.registerFieldRequired
              : null,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: landAreaCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
          ],
          decoration: InputDecoration(
            labelText: l10n.appFarmLandAreaLabel,
            prefixIcon: const Icon(Icons.square_foot_rounded),
          ),
          validator: (v) {
            final raw = (v ?? '').trim();
            if (raw.isEmpty) return l10n.registerFieldRequired;
            final n = double.tryParse(raw);
            if (n == null || n <= 0) return l10n.appFarmInvalidNumber;
            return null;
          },
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: yearsFarmingCtrl,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: l10n.appFarmYearsLabel,
            prefixIcon: const Icon(Icons.timelapse_rounded),
          ),
          validator: (v) {
            final raw = (v ?? '').trim();
            if (raw.isEmpty) return l10n.registerFieldRequired;
            final n = int.tryParse(raw);
            if (n == null || n < 0) return l10n.appFarmInvalidNumber;
            return null;
          },
        ),
        const SizedBox(height: 12),
        AppDropdownField<String>(
          value: ownershipOptions.contains(ownershipType) ? ownershipType : null,
          labelText: l10n.appFarmOwnershipLabel,
          hintText: l10n.appFarmOwnershipHint,
          items: ownershipOptions,
          itemLabel: (v) => v,
          onChanged: onOwnershipChanged,
          validator: (v) => (v == null || v.trim().isEmpty)
              ? l10n.registerFieldRequired
              : null,
        ),
        const SizedBox(height: 18),

        // 3. Primary Crops (multi-select checkbox dropdown)
        Text(
          l10n.appPrimaryCropsLabel,
          style: GoogleFonts.poppins(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          l10n.appPrimaryCropsHint,
          style: GoogleFonts.inter(fontSize: 11.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        if (availableCrops.isEmpty && selectedCrops.isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: sagana.cardBackground,
              borderRadius: BorderRadius.circular(AppConstants.radiusMd),
              border: Border.all(color: cs.outline.withValues(alpha: 0.2)),
            ),
            child: Text(
              l10n.appPrimaryCropsEmpty,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            ),
          )
        else
          AppMultiSelectField(
            values: selectedCrops,
            options: [
              ...availableCrops.where(selectedCrops.toSet().contains),
              ...selectedCrops.where((c) => !availableCrops.contains(c)),
              ...availableCrops.where((c) => !selectedCrops.toSet().contains(c)),
            ],
            hintText: l10n.appPrimaryCropsSelectHint,
            menuMaxHeight: 206,
            onChanged: (next) {
              final prevSet = selectedCrops.toSet();
              final nextSet = next.toSet();
              for (final c in nextSet.difference(prevSet)) {
                onToggleCrop(c);
              }
              for (final c in prevSet.difference(nextSet)) {
                onToggleCrop(c);
              }
            },
          ),
      ],
    );
  }
}

/// Step 3: Upload Documents (Proof of Residency, Proof of Farming, Valid ID).
class UploadDocumentsStepSection extends StatelessWidget {
  final MembershipDocumentPick? residencyDoc;
  final MembershipDocumentPick? farmingDoc;
  final MembershipDocumentPick? validIdDoc;
  final String? existingResidencyName;
  final String? existingFarmingName;
  final String? existingValidIdName;
  final Future<void> Function() onPickResidency;
  final Future<void> Function() onPickFarming;
  final Future<void> Function() onPickValidId;

  const UploadDocumentsStepSection({
    super.key,
    required this.residencyDoc,
    required this.farmingDoc,
    required this.validIdDoc,
    this.existingResidencyName,
    this.existingFarmingName,
    this.existingValidIdName,
    required this.onPickResidency,
    required this.onPickFarming,
    required this.onPickValidId,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DocumentUploadCard(
          title: l10n.appDocResidencyTitle,
          subtitle: l10n.appDocResidencySub,
          doc: residencyDoc,
          existingName: existingResidencyName,
          onPick: onPickResidency,
        ),
        const SizedBox(height: 12),
        _DocumentUploadCard(
          title: l10n.appDocFarmingTitle,
          subtitle: l10n.appDocFarmingSub,
          doc: farmingDoc,
          existingName: existingFarmingName,
          onPick: onPickFarming,
        ),
        const SizedBox(height: 12),
        _DocumentUploadCard(
          title: l10n.appDocValidIdTitle,
          subtitle: l10n.appDocValidIdSub,
          doc: validIdDoc,
          existingName: existingValidIdName,
          onPick: onPickValidId,
        ),
      ],
    );
  }
}

class _DocumentUploadCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final MembershipDocumentPick? doc;
  final String? existingName;
  final Future<void> Function() onPick;

  const _DocumentUploadCard({
    required this.title,
    required this.subtitle,
    required this.doc,
    this.existingName,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;
    final picked = doc?.hasFile ?? false;
    final hasFile = picked || (existingName?.trim().isNotEmpty ?? false);
    final displayName = picked ? doc!.fileName : (existingName ?? '');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(
          color: hasFile
              ? AppConstants.successGreen.withValues(alpha: 0.5)
              : cs.outline.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                hasFile
                    ? Icons.check_circle_rounded
                    : Icons.upload_file_rounded,
                size: 20,
                color: hasFile ? AppConstants.successGreen : cs.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: GoogleFonts.inter(
              fontSize: 11.5,
              color: cs.onSurfaceVariant,
            ),
          ),
          if (hasFile) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppConstants.radiusSm),
              ),
              child: Row(
                children: [
                  Icon(
                    (doc?.isImage ?? false)
                        ? Icons.image_outlined
                        : Icons.description_outlined,
                    size: 16,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onPick,
                  icon: Icon(
                    hasFile ? Icons.swap_horiz_rounded : Icons.attach_file_rounded,
                    size: 16,
                  ),
                  label: Text(
                    hasFile ? l10n.appDocReplaceBtn : l10n.appDocUploadBtn,
                  ),
                ),
              ),
              if (picked) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => MembershipDocumentService.openPreview(
                      context,
                      title: title,
                      bytes: doc!.bytes,
                      url: doc!.uploadedUrl,
                      fileName: doc!.fileName,
                    ),
                    icon: const Icon(Icons.visibility_outlined, size: 16),
                    label: Text(l10n.appDocPreviewBtn),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Step 4: Membership Agreement & Initial Capital Share / Membership Fee.
class MembershipAgreementStepSection extends StatelessWidget {
  final bool agreedBylaws;
  final bool agreedOrientation;
  final bool agreedCapitalFee;
  final double monthlyContributionAmount;
  final ValueChanged<bool> onBylawsChanged;
  final ValueChanged<bool> onOrientationChanged;
  final ValueChanged<bool> onCapitalFeeChanged;

  const MembershipAgreementStepSection({
    super.key,
    required this.agreedBylaws,
    required this.agreedOrientation,
    required this.agreedCapitalFee,
    this.monthlyContributionAmount =
        CapitalShareRates.defaultMonthlyContribution,
    required this.onBylawsChanged,
    required this.onOrientationChanged,
    required this.onCapitalFeeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AgreementCheckboxCard(
          value: agreedBylaws,
          label: l10n.appAgreeBylaws,
          onChanged: onBylawsChanged,
        ),
        const SizedBox(height: 10),
        _AgreementCheckboxCard(
          value: agreedOrientation,
          label: l10n.appAgreeOrientation,
          onChanged: onOrientationChanged,
        ),
        const SizedBox(height: 10),
        _AgreementCheckboxCard(
          value: agreedCapitalFee,
          label: l10n.appCapitalFeeBody(
            CapitalShareRatesRepository.formatPesoAmount(
              monthlyContributionAmount,
            ),
          ),
          onChanged: onCapitalFeeChanged,
        ),
      ],
    );
  }
}

class _AgreementCheckboxCard extends StatelessWidget {
  final bool value;
  final String label;
  final ValueChanged<bool> onChanged;

  const _AgreementCheckboxCard({
    required this.value,
    required this.label,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;
    return InkWell(
      borderRadius: BorderRadius.circular(AppConstants.radiusMd),
      onTap: () => onChanged(!value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: sagana.cardBackground,
          borderRadius: BorderRadius.circular(AppConstants.radiusMd),
          border: Border.all(
            color: value ? cs.primary : cs.outline.withValues(alpha: 0.25),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: value,
              activeColor: cs.primary,
              onChanged: (v) => onChanged(v ?? false),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    height: 1.35,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Read-only card for Pending Applicant Review (Manager/Officer) showing
/// uploaded documents with full-screen previews and Membership Agreement status.
class ApplicantDocumentsAndAgreementCard extends StatelessWidget {
  final String? residencyUrl;
  final String? residencyName;
  final String? farmingUrl;
  final String? farmingName;
  final String? validIdUrl;
  final String? validIdName;
  final DateTime? bylawsAgreedAt;
  final DateTime? orientationAgreedAt;
  final bool showAgreement;

  const ApplicantDocumentsAndAgreementCard({
    super.key,
    this.residencyUrl,
    this.residencyName,
    this.farmingUrl,
    this.farmingName,
    this.validIdUrl,
    this.validIdName,
    this.bylawsAgreedAt,
    this.orientationAgreedAt,
    this.showAgreement = false,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusLg),
        border: Border.all(color: cs.outline.withValues(alpha: 0.14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.appSummaryDocuments,
            style: GoogleFonts.poppins(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          _docRow(
            context,
            label: l10n.appDocResidencyTitle.replaceAll(' *', ''),
            url: residencyUrl,
            name: residencyName,
          ),
          const SizedBox(height: 8),
          _docRow(
            context,
            label: l10n.appDocFarmingTitle.replaceAll(' *', ''),
            url: farmingUrl,
            name: farmingName,
          ),
          const SizedBox(height: 8),
          _docRow(
            context,
            label: l10n.appDocValidIdTitle.replaceAll(' *', ''),
            url: validIdUrl,
            name: validIdName,
          ),
          if (showAgreement) ...[
            const Divider(height: 24),
            Text(
              l10n.appSummaryAgreement,
              style: GoogleFonts.poppins(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            _agreeRow(context, l10n.appAgreeBylaws, bylawsAgreedAt != null),
            const SizedBox(height: 6),
            _agreeRow(
              context,
              l10n.appAgreeOrientation,
              orientationAgreedAt != null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _docRow(
    BuildContext context, {
    required String label,
    required String? url,
    required String? name,
  }) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final hasDoc = url != null && url.trim().isNotEmpty;
    return Row(
      children: [
        Icon(
          hasDoc ? Icons.description_outlined : Icons.hourglass_empty_rounded,
          size: 18,
          color: hasDoc ? cs.primary : cs.outline,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              Text(
                hasDoc ? (name ?? label) : '—',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (hasDoc)
          TextButton.icon(
            onPressed: () => MembershipDocumentService.openPreview(
              context,
              title: label,
              url: url,
              fileName: name,
            ),
            icon: const Icon(Icons.visibility_outlined, size: 16),
            label: Text(l10n.appDocPreviewBtn),
          ),
      ],
    );
  }

  Widget _agreeRow(BuildContext context, String label, bool agreed) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          agreed ? Icons.check_circle_rounded : Icons.cancel_outlined,
          size: 16,
          color: agreed ? AppConstants.successGreen : cs.outline,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: GoogleFonts.inter(fontSize: 12, color: cs.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
