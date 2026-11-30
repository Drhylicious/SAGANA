import '../../core/l10n/localized_labels.dart';
import '../../core/utils/contact_email.dart';
import 'farmer_member_model.dart' show MemberStatus, MemberStatusExt;

class FarmerProfileModel {
  final String userId;
  final String fullName;
  // The name as entered in separate fields. Null for an account created before
  // the name was split (those names are not split automatically).
  final String? surname;
  final String? firstName;
  final String? middleInitial;
  final String? suffix;
  final String? email; // synthetic auth address (username@sagana.local)
  final String? contactEmail; // optional real email, entered by the farmer
  // The last email address whose ownership was proven with a code. The contact
  // email is Verified only while it equals this.
  final String? verifiedContactEmail;
  final String? phoneNumber;
  final String? profilePhotoUrl;

  // Farm basics
  final String? farmName;
  final String? farmAddress;    // full one-line address (composed on save)
  // The typed parts of the farm address. Barangay Payanas, Torrijos, Marinduque,
  // MIMAROPA 4903 are fixed, so they are not stored per farm. Null for a farm
  // saved before the structured form, which only has [farmAddress].
  final String? farmStreet;
  final String? farmBuilding;
  final String? farmHouseNo;
  final double? landAreaHectares;
  final int? yearsFarming;

  // Map coordinates
  final double? farmLatitude;
  final double? farmLongitude;

  // Agricultural characteristics
  // farmOwnershipType now stores the human-readable name directly (e.g.
  // 'Owned'), sourced from the farm_ownership_types lookup table — see
  // supabase_schema_farm_ownership_types.sql — not the old lowercase
  // codes. soilType/waterSource remain the original lowercase codes;
  // their edit UI was removed (Farm Characteristics → Primary Crops) but
  // the columns and any existing values are untouched.
  final String? farmOwnershipType;
  final String? soilType;          // sandy | clay | loam | volcanic | mixed
  final String? waterSource;       // rain_fed | irrigated | well | river | mixed

  final double capitalShares;
  final DateTime? dateOfBirth; // farmer personal info (Phase B), nullable
  final String? gender;        // male | female | prefer_not_to_say
  final DateTime? memberSince;
  final bool isVerified;
  final String
  accountStatus; // raw user_roles.status — 'active'|'suspended'|'pending'|'rejected'|'draft'
  final DateTime? lastActiveAt; // for the derived Inactive indicator (Issue 5)
  final String? rejectionReason;
  final String? suspensionReason;
  final List<String> primaryCrops;
  final String? proofOfResidencyUrl;
  final String? proofOfResidencyName;
  final String? proofOfFarmingUrl;
  final String? proofOfFarmingName;
  final String? validIdUrl;
  final String? validIdName;
  final DateTime? bylawsAgreedAt;
  final DateTime? orientationAgreedAt;

  const FarmerProfileModel({
    required this.userId,
    required this.fullName,
    this.surname,
    this.firstName,
    this.middleInitial,
    this.suffix,
    this.email,
    this.contactEmail,
    this.verifiedContactEmail,
    this.phoneNumber,
    this.profilePhotoUrl,
    this.farmName,
    this.farmAddress,
    this.farmStreet,
    this.farmBuilding,
    this.farmHouseNo,
    this.landAreaHectares,
    this.yearsFarming,
    this.farmLatitude,
    this.farmLongitude,
    this.farmOwnershipType,
    this.soilType,
    this.waterSource,
    required this.capitalShares,
    this.dateOfBirth,
    this.gender,
    this.memberSince,
    required this.isVerified,
    this.accountStatus = 'active',
    this.lastActiveAt,
    this.rejectionReason,
    this.suspensionReason,
    required this.primaryCrops,
    this.proofOfResidencyUrl,
    this.proofOfResidencyName,
    this.proofOfFarmingUrl,
    this.proofOfFarmingName,
    this.validIdUrl,
    this.validIdName,
    this.bylawsAgreedAt,
    this.orientationAgreedAt,
  });

  bool get isActive => accountStatus == 'active';

  /// The contact email has been proven with a code (and has not changed since).
  bool get isContactEmailVerified => ContactEmail.isVerified(
    contactEmail: contactEmail,
    signInEmail: email,
    verifiedEmail: verifiedContactEmail,
  );

  /// Derived 6-value status (Active/Inactive/Suspended/Pending/Rejected/
  /// Draft) — same derivation the Members list uses (Issue 5 / Phase C).
  MemberStatus get memberStatus =>
      MemberStatusExt.derive(accountStatus, lastActiveAt);

  // ─── Computed helpers ────────────────────────────────────────────────────────

  bool get hasPhoto => profilePhotoUrl != null && profilePhotoUrl!.isNotEmpty;
  bool get hasCoordinates => farmLatitude != null && farmLongitude != null;

  /// The farm address was saved through the structured form.
  bool get hasStructuredFarmAddress =>
      (farmStreet?.trim().isNotEmpty ?? false) &&
      (farmHouseNo?.trim().isNotEmpty ?? false);

  String? get dateOfBirthLabel {
    if (dateOfBirth == null) return null;
    return '${dateOfBirth!.year}-${dateOfBirth!.month.toString().padLeft(2, '0')}-${dateOfBirth!.day.toString().padLeft(2, '0')}';
  }

  /// Human-readable coordinates string (e.g. "13.6302° N, 121.9392° E")
  String get coordinatesLabel {
    if (!hasCoordinates) return currentL10n().dlNotPinned;
    final lat = farmLatitude!;
    final lon = farmLongitude!;
    final latDir = lat >= 0 ? 'N' : 'S';
    final lonDir = lon >= 0 ? 'E' : 'W';
    return '${lat.abs().toStringAsFixed(4)}° $latDir, '
        '${lon.abs().toStringAsFixed(4)}° $lonDir';
  }

  // ─── Profile completion (7 fields) ───────────────────────────────────────────

  static const int _totalFields = 7;

  int get filledFieldCount {
    int count = 0;
    if (hasPhoto) count++;
    if (phoneNumber != null && phoneNumber!.isNotEmpty) count++;
    if (farmName != null && farmName!.isNotEmpty) count++;
    if (farmAddress != null && farmAddress!.isNotEmpty) count++;
    if (landAreaHectares != null) count++;
    if (yearsFarming != null) count++;
    if (primaryCrops.isNotEmpty) count++;
    return count;
  }

  double get completionPercent => filledFieldCount / _totalFields;
  int get completionPercentInt => (completionPercent * 100).round();
  bool get isComplete => filledFieldCount >= _totalFields;

  // ─── Serialization ────────────────────────────────────────────────────────────

  factory FarmerProfileModel.fromMap(Map<String, dynamic> map) {
    return FarmerProfileModel(
      userId:             map['user_id'] as String,
      fullName:           map['full_name'] as String? ?? 'Farmer',
      surname:            map['surname'] as String?,
      firstName:          map['first_name'] as String?,
      middleInitial:      map['middle_initial'] as String?,
      suffix:             map['suffix'] as String?,
      email:              map['email'] as String? ?? map['user_email'] as String?,
      contactEmail:       map['contact_email'] as String?,
      verifiedContactEmail: map['verified_contact_email'] as String?,
      phoneNumber:        map['phone_number'] as String?,
      profilePhotoUrl:    map['profile_photo_url'] as String?,
      farmName:           map['farm_name'] as String?,
      farmAddress:        map['farm_address'] as String?,
      farmStreet:         map['farm_street'] as String?,
      farmBuilding:       map['farm_building'] as String?,
      farmHouseNo:        map['farm_house_no'] as String?,
      landAreaHectares:   map['land_area_hectares'] != null
          ? (map['land_area_hectares'] as num).toDouble()
          : null,
      yearsFarming:       map['years_farming'] as int?,
      farmLatitude:       map['farm_latitude'] != null
          ? (map['farm_latitude'] as num).toDouble()
          : null,
      farmLongitude:      map['farm_longitude'] != null
          ? (map['farm_longitude'] as num).toDouble()
          : null,
      farmOwnershipType:  map['farm_ownership_type'] as String?,
      soilType:           map['soil_type'] as String?,
      waterSource:        map['water_source'] as String?,
      capitalShares:      (map['capital_shares'] as num? ?? 0).toDouble(),
      dateOfBirth:        map['date_of_birth'] != null
          ? DateTime.tryParse(map['date_of_birth'] as String)
          : null,
      gender:             map['gender'] as String?,
      memberSince:        map['member_since'] != null
          ? DateTime.parse(map['member_since'] as String)
          : null,
      isVerified:         map['is_verified'] as bool? ?? false,
      accountStatus:      map['account_status'] as String? ?? 'active',
      lastActiveAt:       map['last_active_at'] != null
          ? DateTime.tryParse(map['last_active_at'] as String)
          : null,
      rejectionReason:    map['rejection_reason'] as String?,
      suspensionReason:   map['suspension_reason'] as String?,
      primaryCrops:
          (map['primary_crops'] as List?)?.map((e) => e.toString()).toList() ??
          [],
      proofOfResidencyUrl:  map['proof_of_residency_url'] as String?,
      proofOfResidencyName: map['proof_of_residency_name'] as String?,
      proofOfFarmingUrl:    map['proof_of_farming_url'] as String?,
      proofOfFarmingName:   map['proof_of_farming_name'] as String?,
      validIdUrl:           map['valid_id_url'] as String?,
      validIdName:          map['valid_id_name'] as String?,
      bylawsAgreedAt:       map['bylaws_agreed_at'] != null
          ? DateTime.tryParse(map['bylaws_agreed_at'] as String)
          : null,
      orientationAgreedAt:  map['orientation_agreed_at'] != null
          ? DateTime.tryParse(map['orientation_agreed_at'] as String)
          : null,
    );
  }
}

// ─── My Programs (farmer-facing view of program_members enrollments) ────────

class MyProgramEntry {
  final String id;
  final String programId;
  final String programName;
  final String? programDescription;
  final String programType;
  final String? distributionCategory;
  final String programPurpose; // 'distribution' | 'sales'
  final String programStatus;
  final String enrollmentStatus;
  final DateTime enrolledAt;
  final String? itemName;
  final String? itemUnit;
  final double? quantityGiven;
  final DateTime? distributedAt;
  final String? programImageUrl;
  final String? itemImageUrl;
  // The item's type from Inventory Management ('seeds_seedlings', 'harvested_produce', or 'non_crop').
  final String? itemType;
  final double cooperativeSharePercent;
  final double memberDiscountPercent;

  const MyProgramEntry({
    required this.id,
    required this.programId,
    required this.programName,
    this.programDescription,
    this.programType = 'other',
    this.distributionCategory,
    this.programPurpose = 'distribution',
    required this.programStatus,
    required this.enrollmentStatus,
    required this.enrolledAt,
    this.itemName,
    this.itemUnit,
    this.quantityGiven,
    this.distributedAt,
    this.programImageUrl,
    this.itemImageUrl,
    this.itemType,
    this.cooperativeSharePercent = 0,
    this.memberDiscountPercent = 0,
  });

  /// Seeds & Seedlings or Harvested Produce (a Crop Master crop); everything else is a Non-Crop Item.
  bool get isCropItem => itemType == 'seeds_seedlings' || itemType == 'harvested_produce';
  bool get isDistributed => distributedAt != null;
  bool get isSalesProgram => programPurpose == 'sales';

  factory MyProgramEntry.fromMap(Map<String, dynamic> m) {
    final program = m['cooperative_programs'] as Map<String, dynamic>? ?? {};
    final item = m['cooperative_inventory'] as Map<String, dynamic>?;
    return MyProgramEntry(
      id: m['id'] as String,
      programId: m['program_id'] as String,
      programName: program['program_name'] as String? ?? 'Program',
      programDescription: program['description'] as String?,
      programType: program['program_type'] as String? ?? 'other',
      distributionCategory: program['distribution_category'] as String?,
      programPurpose: program['program_purpose'] as String? ?? 'distribution',
      programStatus: program['status'] as String? ?? 'active',
      enrollmentStatus: m['status'] as String? ?? 'active',
      enrolledAt: DateTime.parse(m['enrolled_at'] as String),
      // Falls back to the snapshot taken at distribution time — the live
      // join goes null if the inventory item was later deleted
      // (inventory_item_id is ON DELETE SET NULL there), so this keeps a
      // farmer's past distribution record meaningful either way.
      itemName:
          item?['item_name'] as String? ??
          m['distributed_item_name'] as String?,
      itemUnit: item?['unit'] as String? ?? m['distributed_unit'] as String?,
      quantityGiven: m['quantity_given'] != null
          ? (m['quantity_given'] as num).toDouble()
          : null,
      distributedAt: m['distributed_at'] != null
          ? DateTime.parse(m['distributed_at'] as String)
          : null,
      programImageUrl: program['image_url'] as String?,
      itemImageUrl: item?['image_url'] as String?,
      itemType: item?['item_type'] as String?,
      cooperativeSharePercent:
          (program['cooperative_share_percent'] as num?)?.toDouble() ?? 0,
      memberDiscountPercent:
          (program['member_discount_percent'] as num?)?.toDouble() ?? 0,
    );
  }
}