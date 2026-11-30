import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/farmer_registration_address.dart';
import '../../core/l10n/app_localizations.dart';
import 'auth_visuals.dart';

/// The fixed-area address fields, used wherever a Farmer or a Buyer enters an
/// address: Farmer registration, the Pending Applicant details, and My
/// Addresses (add and edit).
///
/// Region, province, city / municipality, barangay and postal code are fixed
/// to the cooperative's service area (MIMAROPA Region, Marinduque, Torrijos,
/// Payanas, 4903): shown prefilled and locked so the person can review them,
/// never editable. Only street, building and house number are typed.
///
/// The locked values are for display. The database writes its own copy of
/// them and ignores what the app sends for these fields.
class FixedFarmerAddressFields extends StatelessWidget {
  const FixedFarmerAddressFields({
    super.key,
    required this.streetController,
    required this.buildingController,
    required this.houseNoController,
    this.note,
    this.allowAllBlank = false,
  });

  /// Replaces the default explanation shown above the locked fields.
  final String? note;

  /// For an address saved before the structured form: leaving Street, Building
  /// and House No. all empty is accepted (the saved address is kept). Filling
  /// any of them makes Street and House No. required again.
  final bool allowAllBlank;

  final TextEditingController streetController;
  final TextEditingController buildingController;
  final TextEditingController houseNoController;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String required(String label) => '$label *';
    bool allBlank() =>
        streetController.text.trim().isEmpty &&
        buildingController.text.trim().isEmpty &&
        houseNoController.text.trim().isEmpty;
    String? requiredValidator(String? v) {
      if (allowAllBlank && allBlank()) return null;
      return (v == null || v.trim().isEmpty)
          ? l10n.registerFieldRequired
          : null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Text(
            note ?? l10n.registerAddressFixedNote,
            style: GoogleFonts.inter(
              fontSize: 12,
              height: 1.5,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const LockedAreaFields(),
        TextFormField(
          controller: streetController,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: authFieldDecoration(
            context: context,
            label: required(l10n.registerStreetLabel),
            icon: Icons.signpost_outlined,
          ),
          validator: requiredValidator,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: buildingController,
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
          controller: houseNoController,
          textInputAction: TextInputAction.done,
          decoration: authFieldDecoration(
            context: context,
            label: required(l10n.registerHouseNoLabel),
            icon: Icons.home_outlined,
          ),
          validator: requiredValidator,
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// The five locked area fields: Region, Province, City / Municipality, Barangay and Postal Code.
/// One widget, used by My Addresses, Farmer registration and the Pending Applicant details, and by
/// Cooperative Details, so the fixed address looks the same everywhere. Pass values to show what
/// the database holds (Cooperative Details); by default they are the fixed Payanas service area.
class LockedAreaFields extends StatelessWidget {
  const LockedAreaFields({
    super.key,
    this.region = FarmerRegistrationAddress.regionName,
    this.province = FarmerRegistrationAddress.provinceName,
    this.city = FarmerRegistrationAddress.cityName,
    this.barangay = FarmerRegistrationAddress.barangayName,
    this.postalCode = FarmerRegistrationAddress.postalCode,
  });

  final String region;
  final String province;
  final String city;
  final String barangay;
  final String postalCode;

  Widget _summaryChip(
    BuildContext context, {
    required String fieldKey,
    required String label,
    required String value,
    required ColorScheme cs,
  }) {
    return Column(
      key: ValueKey('fixed-address-$fieldKey'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          value,
          style: GoogleFonts.inter(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final summaryLine = '$barangay, $city, $province, $region, $postalCode';
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.lock_outline_rounded,
                  size: 16,
                  color: cs.primary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  summaryLine,
                  style: GoogleFonts.inter(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(
            height: 1,
            color: cs.outlineVariant.withValues(alpha: 0.35),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              _summaryChip(
                context,
                fieldKey: 'barangay',
                label: l10n.registerBarangayLabel,
                value: barangay,
                cs: cs,
              ),
              _summaryChip(
                context,
                fieldKey: 'city',
                label: l10n.registerCityLabel,
                value: city,
                cs: cs,
              ),
              _summaryChip(
                context,
                fieldKey: 'province',
                label: l10n.registerProvinceLabel,
                value: province,
                cs: cs,
              ),
              _summaryChip(
                context,
                fieldKey: 'region',
                label: l10n.registerRegionLabel,
                value: region,
                cs: cs,
              ),
              _summaryChip(
                context,
                fieldKey: 'postal',
                label: l10n.registerPostalLabel,
                value: postalCode,
                cs: cs,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
