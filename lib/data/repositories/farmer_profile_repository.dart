import 'dart:typed_data';
import '../../core/utils/person_name.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/offline_cache.dart';
import '../models/farmer_profile_model.dart';
import '../services/auth_service.dart';
import '../services/offline_actions.dart';
import '../services/profile_photo_service.dart';
import 'expense_repository.dart';
import 'harvest_repository.dart';
import '../models/activity_text.dart';
import '../models/admin_log_message.dart';

class FarmerProfileRepository {
  final SupabaseClient _client = Supabase.instance.client;
  String get _userId => _client.auth.currentUser!.id;

  // ─── Fetch combined profile ───────────────────────────────────────────────
  // Joins user_information + farmer_profiles + farmer_crops (for primaryCrops)

  Future<FarmerProfileModel?> fetchProfile() async {
    try {
      final userInfoRows = await OfflineCache.load(
        screen: 'profile_user_info',
        fetch: () => _client
            .from('user_information')
            .select()
            .eq('user_id', _userId)
            .limit(1),
      );
      final userInfo = userInfoRows.isEmpty ? null : userInfoRows.first;

      final farmerProfileRows = await OfflineCache.load(
        screen: 'profile_farmer',
        fetch: () => _client
            .from('farmer_profiles')
            .select()
            .eq('user_id', _userId)
            .limit(1),
      );
      final farmerProfile = farmerProfileRows.isEmpty
          ? null
          : farmerProfileRows.first;

      List<String> crops = [];
      try {
        final cropRows = await OfflineCache.load(
          screen: 'profile_crops',
          fetch: () => _client
              .from('farmer_crops')
              .select('crop_name')
              .eq('farmer_id', _userId),
        );
        crops = cropRows.map((r) => r['crop_name'] as String).toList();
      } catch (_) {}

      // capital_shares isn't a column on user_information or
      // farmer_profiles — it lives in member_capital_shares, the same
      // table CapitalContributionRepository reads. Queried
      // directly here (not via that repository) to stay in this
      // repository's existing pattern, matching how fetchOutstandingLoans()
      // reads farmer_loans directly rather than depending on
      // LoanRepository. Value = total_contribution, the same figure Farmer
      // Details and the Member Contribution Report show.
      double capitalShares = 0;
      try {
        final sharesRows = await OfflineCache.load(
          screen: 'profile_capital_balance',
          fetch: () => _client
              .from('member_capital_shares')
              .select('total_contribution')
              .eq('farmer_id', _userId)
              .limit(1),
        );
        final sharesRow = sharesRows.isEmpty ? null : sharesRows.first;
        if (sharesRow != null) {
          // The Capital Share is the real balance (the sum of the capital records).
          // It used to be whole shares x share value, which showed PHP 0.00 for a
          // member who has capital but not yet a full PHP 2,000 share.
          capitalShares = (sharesRow['total_contribution'] as num? ?? 0)
              .toDouble();
        }
      } catch (_) {}

      // account_status isn't a column on user_information or farmer_profiles
      // — it lives in user_roles ('active' | 'pending' | 'suspended'),
      // managed by admin (see supabase_schema_auth.sql). Queried directly
      // here, same pattern as the capital_shares/crops reads above: wrapped
      // independently so a missing/failed read degrades to the model's
      // 'active' default rather than failing the whole profile fetch.
      String accountStatus = 'active';
      try {
        final roleRows = await OfflineCache.load(
          screen: 'profile_account_status',
          fetch: () => _client
              .from('user_roles')
              .select('status')
              .eq('user_id', _userId)
              .limit(1),
        );
        final roleRow = roleRows.isEmpty ? null : roleRows.first;
        if (roleRow != null) {
          accountStatus = roleRow['status'] as String? ?? 'active';
        }
      } catch (_) {}

      if (userInfo == null) return null;

      return FarmerProfileModel.fromMap({
        ...userInfo,
        ...(farmerProfile ?? {}),
        'email': _client.auth.currentUser?.email ?? userInfo['email'] ?? '',
        'primary_crops': crops,
        'capital_shares': capitalShares,
        'account_status': accountStatus,
      });
    } catch (_) {
      return null;
    }
  }

  // ─── Applicant detail edit (draft / rejected / pending) ──────────────────
  //
  // Used by the Pending Applicant screen so an outsider can review and fix
  // their details before submitting (or resubmitting). Deliberately does
  // NOT call requireActiveMembership() — the whole point is that the
  // caller is not active yet. Writes only the applicant-owned fields on
  // user_information + farmer_profiles; RLS still scopes every write to
  // auth.uid(). 18+ is enforced here too.
  Future<void> updateApplicantDetails({
    // The name in parts. Null leaves the name as it is (an account that has
    // not been split yet and whose owner left the name fields empty).
    NameParts? name,
    String? phoneNumber,
    String? contactEmail,
    DateTime? dateOfBirth,
    String? gender,
  }) async {
    if (dateOfBirth != null) {
      final now = DateTime.now();
      final eighteenth = DateTime(
        dateOfBirth.year + 18,
        dateOfBirth.month,
        dateOfBirth.day,
      );
      if (eighteenth.isAfter(now)) {
        throw Exception('You must be at least 18 years old.');
      }
    }

    // Fetched before the writes below since, unlike updateBasicInfo()'s
    // conditional-field pattern, both updates here always fully overwrite
    // every field — a null value passed in genuinely means "clear this
    // field" (the whole draft form resubmits together), so the diff below
    // compares every field unconditionally rather than skipping null
    // inputs. Recording nothing here previously — an applicant's edits
    // (including their very first submission) never appeared anywhere.
    Map<String, dynamic>? beforeUserInfo;
    try {
      beforeUserInfo = await _client
          .from('user_information')
          .select('full_name, phone_number, contact_email')
          .eq('user_id', _userId)
          .maybeSingle();
    } catch (_) {}

    Map<String, dynamic>? beforeFarmerProfile;
    try {
      beforeFarmerProfile = await _client
          .from('farmer_profiles')
          .select('date_of_birth, gender')
          .eq('user_id', _userId)
          .maybeSingle();
    } catch (_) {}

    final newPhone = (phoneNumber != null && phoneNumber.trim().isNotEmpty)
        ? phoneNumber.trim()
        : null;
    final newEmail = (contactEmail != null && contactEmail.trim().isNotEmpty)
        ? contactEmail.trim()
        : null;
    final newDobStr = dateOfBirth?.toIso8601String().split('T').first;

    await _client
        .from('user_information')
        .update({
          // surname / first_name / middle_initial / suffix: the database
          // rebuilds full_name from them.
          if (name != null) ...name.toColumns(),
          'phone_number': newPhone,
          'contact_email': newEmail,
        })
        .eq('user_id', _userId);

    await _client
        .from('farmer_profiles')
        .update({'date_of_birth': newDobStr, 'gender': gender})
        .eq('user_id', _userId);

    final changes = <String>[];
    if (beforeUserInfo != null) {
      if (name != null &&
          (beforeUserInfo['full_name'] as String?) != name.fullName) {
        changes.add('name');
      }
      if ((beforeUserInfo['phone_number'] as String?) != newPhone) {
        changes.add('phone');
      }
      if ((beforeUserInfo['contact_email'] as String?) != newEmail) {
        changes.add('email');
      }
    }
    if (beforeFarmerProfile != null) {
      if ((beforeFarmerProfile['date_of_birth'] as String?) != newDobStr) {
        changes.add('dob');
      }
      if ((beforeFarmerProfile['gender'] as String?) != gender) {
        changes.add('gender');
      }
    }
    if (changes.isEmpty) return;
    try {
      await _client.from('farmer_profile_activity').insert({
        'farmer_id': _userId,
        ...activityRowFields(
          AdminLogMessage('activityProfileUpdated', {
            'fields': changes.join(','),
          }),
        ),
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }

  // ─── Update basic info (name, phone) ───────────────────────────────────────

  /// Saves now, or keeps the change on this device when offline.
  Future<SaveOutcome> updateBasicInfo({
    NameParts? name,
    String? phoneNumber,
    String? contactEmail,
    DateTime? dateOfBirth, // farmer personal info (Phase B) — 18+ enforced
    String? gender, // male | female | prefer_not_to_say
    bool clearDateOfBirth = false,
    bool clearGender = false,
  }) {
    return OfflineActions.run(
      kind: 'farmer_basic_info',
      payload: {
        'name': name?.toColumns(),
        'phoneNumber': phoneNumber,
        'contactEmail': contactEmail,
        'dateOfBirth': encodeDate(dateOfBirth),
        'gender': gender,
        'clearDateOfBirth': clearDateOfBirth,
        'clearGender': clearGender,
      },
      online: () => updateBasicInfoOnline(
        name: name,
        phoneNumber: phoneNumber,
        contactEmail: contactEmail,
        dateOfBirth: dateOfBirth,
        gender: gender,
        clearDateOfBirth: clearDateOfBirth,
        clearGender: clearGender,
      ),
    );
  }

  /// The server write behind updateBasicInfo(). Also run by offline replay.
  Future<void> updateBasicInfoOnline({
    NameParts? name,
    // A one-line name queued by an earlier version of the app, before the name
    // was split into parts. Screens now send [name].
    String? fullName,
    String? phoneNumber,
    String? contactEmail,
    DateTime? dateOfBirth,
    String? gender,
    bool clearDateOfBirth = false,
    bool clearGender = false,
  }) async {
    await AuthService.requireActiveMembership();

    if (dateOfBirth != null) {
      final now = DateTime.now();
      final eighteenth = DateTime(
        dateOfBirth.year + 18,
        dateOfBirth.month,
        dateOfBirth.day,
      );
      if (eighteenth.isAfter(now)) {
        throw Exception('You must be at least 18 years old.');
      }
    }

    // Fetched before any writes below so _logBasicInfoActivity() can tell
    // what actually changed — same reasoning as
    // BuyerProfileRepository._logProfileActivity(): these tables only ever
    // carry current state. Two separate snapshots (user_information vs
    // farmer_profiles) since DOB/gender and name/phone/email live on
    // different tables. Previously only name/phone were captured
    // here at all — email, date of birth, and gender changes were silently
    // invisible to the logger even though this method updates all three
    // (the bug behind a live-testing report of an email change not
    // appearing in Recent Activity).
    Map<String, dynamic>? beforeUserInfo;
    try {
      beforeUserInfo = await _client
          .from('user_information')
          .select('full_name, phone_number, contact_email')
          .eq('user_id', _userId)
          .maybeSingle();
    } catch (_) {}

    Map<String, dynamic>? beforeFarmerProfile;
    try {
      beforeFarmerProfile = await _client
          .from('farmer_profiles')
          .select('date_of_birth, gender')
          .eq('user_id', _userId)
          .maybeSingle();
    } catch (_) {}

    // DOB / gender live on farmer_profiles (farmer personal info).
    final farmerUpdate = <String, dynamic>{
      if (dateOfBirth != null)
        'date_of_birth': dateOfBirth.toIso8601String().split('T').first,
      if (clearDateOfBirth) 'date_of_birth': null,
      if (gender != null) 'gender': gender,
      if (clearGender) 'gender': null,
    };
    if (farmerUpdate.isNotEmpty) {
      await _client
          .from('farmer_profiles')
          .update(farmerUpdate)
          .eq('user_id', _userId);
    }

    if (name != null || fullName != null || phoneNumber != null) {
      final cleanPhone = phoneNumber?.trim();
      await _client
          .from('user_information')
          .update({
            // The parts; the database rebuilds full_name from them.
            if (name != null)
              ...name.toColumns()
            else if (fullName != null)
              'full_name': fullName,
            if (phoneNumber != null)
              'phone_number': (cleanPhone == null || cleanPhone.isEmpty)
                  ? null
                  : cleanPhone,
          })
          .eq('user_id', _userId);
      // Keep saved delivery addresses in sync with the farmer's latest name/phone.
      // buyer_addresses.contact_number is NOT NULL, so skip when phone is cleared.
      final addrSync = <String, dynamic>{
        if (name != null)
          'recipient_name': name.fullName
        else if (fullName != null)
          'recipient_name': fullName,
        if (cleanPhone != null && cleanPhone.isNotEmpty)
          'contact_number': cleanPhone,
      };
      if (addrSync.isNotEmpty) {
        try {
          await _client
              .from('buyer_addresses')
              .update(addrSync)
              .eq('user_id', _userId);
        } catch (_) {}
      }
    }
    // Handles auth.users + auth.identities + contact_email together —
    // see promote_contact_email(). Deliberately not doing a plain column
    // update here anymore; that would silently desync the three.
    if (contactEmail != null) {
      try {
        await _client.rpc(
          'promote_contact_email',
          params: {'p_email': contactEmail},
        );
      } on PostgrestException catch (e) {
        throw Exception(e.message);
      }
    }

    await _logBasicInfoActivity(
      beforeUserInfo: beforeUserInfo,
      beforeFarmerProfile: beforeFarmerProfile,
      newName: name?.fullName ?? fullName,
      newPhone: phoneNumber,
      newEmail: contactEmail,
      newDateOfBirth: dateOfBirth,
      clearDateOfBirth: clearDateOfBirth,
      newGender: gender,
      clearGender: clearGender,
    );
  }

  // Only logs when something genuinely changed — matches
  // BuyerProfileRepository's "not a passive interaction" rule.
  Future<void> _logBasicInfoActivity({
    Map<String, dynamic>? beforeUserInfo,
    Map<String, dynamic>? beforeFarmerProfile,
    String? newName,
    String? newPhone,
    String? newEmail,
    DateTime? newDateOfBirth,
    bool clearDateOfBirth = false,
    String? newGender,
    bool clearGender = false,
  }) async {
    final changes = <String>[];
    if (beforeUserInfo != null) {
      if (newName != null &&
          (beforeUserInfo['full_name'] as String?) != newName) {
        changes.add('name');
      }
      if (newPhone != null &&
          (beforeUserInfo['phone_number'] as String?) != newPhone) {
        changes.add('phone');
      }
      if (newEmail != null &&
          (beforeUserInfo['contact_email'] as String?) != newEmail) {
        changes.add('email');
      }
    }
    if (beforeFarmerProfile != null) {
      final beforeDob = beforeFarmerProfile['date_of_birth'] as String?;
      final newDobStr = newDateOfBirth?.toIso8601String().split('T').first;
      if ((newDateOfBirth != null && beforeDob != newDobStr) ||
          (clearDateOfBirth && beforeDob != null)) {
        changes.add('dob');
      }
      final beforeGender = beforeFarmerProfile['gender'] as String?;
      if ((newGender != null && beforeGender != newGender) ||
          (clearGender && beforeGender != null)) {
        changes.add('gender');
      }
    }
    if (changes.isEmpty) return;
    try {
      await _client.from('farmer_profile_activity').insert({
        'farmer_id': _userId,
        ...activityRowFields(
          AdminLogMessage('activityProfileUpdated', {
            'fields': changes.join(','),
          }),
        ),
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }

  // ─── Farm ownership type options (admin-managed lookup table) ────────────
  // Replaces the previously hardcoded Owned/Leased/Communal list in
  // edit_farm_details_screen.dart, mirroring CategoryRepository's existing
  // inventory_categories/crop_categories pattern (supabase_schema_
  // category_lookup_tables.sql) so the option set lives in one DB table
  // instead of scattered Dart copies.
  Future<List<String>> fetchOwnershipTypes() async {
    try {
      final rows = await OfflineCache.load(
        screen: 'farm_ownership_types',
        fetch: () => _client
            .from('farm_ownership_types')
            .select('name')
            .eq('is_active', true)
            .order('sort_order')
            .order('name'),
      );
      return rows.map((r) => r['name'] as String).toList();
    } catch (_) {
      return [];
    }
  }

  // ─── Update farm details (all fields incl. new ones) ──────────────────────

  /// Saves now, or keeps the change on this device when offline.
  Future<SaveOutcome> updateFarmDetails({
    String? farmName,
    String? farmAddress,
    String? farmStreet,
    String? farmBuilding,
    String? farmHouseNo,
    double? landAreaHectares,
    int? yearsFarming,
    double? farmLatitude,
    double? farmLongitude,
    String? farmOwnershipType,
    String? soilType,
    String? waterSource,
    bool clearLandArea = false,
    bool clearYearsFarming = false,
    bool clearOwnershipType = false,
  }) {
    return OfflineActions.run(
      kind: 'farmer_farm_details',
      payload: {
        'farmName': farmName,
        'farmAddress': farmAddress,
        'farmStreet': farmStreet,
        'farmBuilding': farmBuilding,
        'farmHouseNo': farmHouseNo,
        'landAreaHectares': landAreaHectares,
        'yearsFarming': yearsFarming,
        'farmLatitude': farmLatitude,
        'farmLongitude': farmLongitude,
        'farmOwnershipType': farmOwnershipType,
        'soilType': soilType,
        'waterSource': waterSource,
        'clearLandArea': clearLandArea,
        'clearYearsFarming': clearYearsFarming,
        'clearOwnershipType': clearOwnershipType,
      },
      online: () => updateFarmDetailsOnline(
        farmName: farmName,
        farmAddress: farmAddress,
        farmStreet: farmStreet,
        farmBuilding: farmBuilding,
        farmHouseNo: farmHouseNo,
        landAreaHectares: landAreaHectares,
        yearsFarming: yearsFarming,
        farmLatitude: farmLatitude,
        farmLongitude: farmLongitude,
        farmOwnershipType: farmOwnershipType,
        soilType: soilType,
        waterSource: waterSource,
        clearLandArea: clearLandArea,
        clearYearsFarming: clearYearsFarming,
        clearOwnershipType: clearOwnershipType,
      ),
    );
  }

  /// The server write behind updateFarmDetails(). Also run by offline replay.
  Future<void> updateFarmDetailsOnline({
    String? farmName,
    String? farmAddress,
    String? farmStreet,
    String? farmBuilding,
    String? farmHouseNo,
    double? landAreaHectares,
    int? yearsFarming,
    double? farmLatitude,
    double? farmLongitude,
    String? farmOwnershipType,
    String? soilType,
    String? waterSource,
    bool clearLandArea = false,
    bool clearYearsFarming = false,
    bool clearOwnershipType = false,
  }) async {
    await AuthService.requireActiveMembership();

    // Diffs all 9 fields individually (Item 4 fix — Phase 7 only diffed
    // 3 of 9, with the remaining 6 falling back to a generic "Updated
    // farm details" label). Latitude/longitude are combined into one
    // "farm location" label since a farmer wouldn't think of them as two
    // separate things — everything else gets its own precise label.
    Map<String, dynamic>? before;
    try {
      before = await _client
          .from('farmer_profiles')
          .select(
            'farm_name, farm_address, land_area_hectares, years_farming, '
            'farm_latitude, farm_longitude, farm_ownership_type, soil_type, water_source',
          )
          .eq('user_id', _userId)
          .maybeSingle();
    } catch (_) {}

    final hasAnyFieldToUpdate =
        farmName != null ||
        farmAddress != null ||
        landAreaHectares != null ||
        yearsFarming != null ||
        farmLatitude != null ||
        farmLongitude != null ||
        farmOwnershipType != null ||
        clearLandArea ||
        clearYearsFarming ||
        clearOwnershipType ||
        soilType != null ||
        waterSource != null;

    await _client
        .from('farmer_profiles')
        .update({
          if (farmName != null) 'farm_name': farmName,
          if (farmAddress != null) 'farm_address': farmAddress,
          // The typed parts are replaced together, so a cleared Building is
          // saved as NULL instead of keeping the old value.
          if (farmStreet != null) ...{
            'farm_street': farmStreet,
            'farm_building': farmBuilding,
            'farm_house_no': farmHouseNo,
          },
          if (clearLandArea)
            'land_area_hectares': null
          else if (landAreaHectares != null)
            'land_area_hectares': landAreaHectares,
          if (clearYearsFarming)
            'years_farming': null
          else if (yearsFarming != null)
            'years_farming': yearsFarming,
          if (farmLatitude != null) 'farm_latitude': farmLatitude,
          if (farmLongitude != null) 'farm_longitude': farmLongitude,
          if (clearOwnershipType)
            'farm_ownership_type': null
          else if (farmOwnershipType != null)
            'farm_ownership_type': farmOwnershipType,
          if (soilType != null) 'soil_type': soilType,
          if (waterSource != null) 'water_source': waterSource,
        })
        .eq('user_id', _userId);

    final changes = <String>[];
    if (before != null) {
      if (farmName != null && (before['farm_name'] as String?) != farmName) {
        changes.add('farmName');
      }
      if (farmAddress != null &&
          (before['farm_address'] as String?) != farmAddress) {
        changes.add('farmAddress');
      }
      if (landAreaHectares != null &&
          (before['land_area_hectares'] as num?)?.toDouble() !=
              landAreaHectares) {
        changes.add('landArea');
      }
      if (yearsFarming != null &&
          (before['years_farming'] as num?)?.toInt() != yearsFarming) {
        changes.add('years');
      }
      final latChanged =
          farmLatitude != null &&
          (before['farm_latitude'] as num?)?.toDouble() != farmLatitude;
      final lngChanged =
          farmLongitude != null &&
          (before['farm_longitude'] as num?)?.toDouble() != farmLongitude;
      if (latChanged || lngChanged) {
        changes.add('farmLocation');
      }
      if (farmOwnershipType != null &&
          (before['farm_ownership_type'] as String?) != farmOwnershipType) {
        changes.add('ownership');
      }
      if (soilType != null && (before['soil_type'] as String?) != soilType) {
        changes.add('soil');
      }
      if (waterSource != null &&
          (before['water_source'] as String?) != waterSource) {
        changes.add('water');
      }
    } else if (hasAnyFieldToUpdate) {
      // The before-snapshot couldn't be read (a transient failure, or no
      // matching row) — the update above still ran and can't be assumed
      // to have failed just because this read did. Falls back to a
      // generic label rather than silently logging nothing, which
      // previously let a real, successful save disappear from Recent
      // Activity with no trace (the bug behind a live-testing report).
      changes.add('farmDetails');
    }
    if (changes.isEmpty) return;
    try {
      await _client.from('farmer_profile_activity').insert({
        'farmer_id': _userId,
        ...activityRowFields(
          AdminLogMessage('activityProfileUpdated', {
            'fields': changes.join(','),
          }),
        ),
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }

  // ─── Clear map pin ────────────────────────────────────────────────────────

  Future<void> clearFarmCoordinates() async {
    await AuthService.requireActiveMembership();
    try {
      await _client
          .from('farmer_profiles')
          .update({'farm_latitude': null, 'farm_longitude': null})
          .eq('user_id', _userId);
    } catch (_) {}
  }

  // ─── Outstanding loan amount ──────────────────────────────────────────────

  Future<double> fetchOutstandingLoans() async {
    try {
      // Match LoanRepository.fetchTotalOutstanding(): include 'overdue'
      // loans, not just 'active' ones, so this dashboard figure and the
      // My Loans screen never disagree (Phase 1.3).
      final rows = await _client
          .from('farmer_loans')
          .select('total_value, amount_paid')
          .eq('farmer_id', _userId)
          .neq('status', 'paid');
      double total = 0;
      for (final row in rows) {
        final amount = (row['total_value'] as num? ?? 0).toDouble();
        final paid = (row['amount_paid'] as num? ?? 0).toDouble();
        total += (amount - paid).clamp(0, double.infinity);
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  // ─── This month's expenses ────────────────────────────────────────────────

  Future<double> fetchThisMonthExpenses() async {
    final now = DateTime.now();
    final monthStart = DateTime(now.year, now.month, 1);
    double total = 0;
    try {
      final rows = await _client
          .from('farmer_expenses')
          .select('amount')
          .eq('farmer_id', _userId)
          .eq('is_subsidy', false)
          .gte('expense_date', monthStart.toIso8601String().split('T').first);
      for (final row in rows) {
        total += (row['amount'] as num? ?? 0).toDouble();
      }
    } catch (_) {
      // Falls through to pending-only total below.
    }
    // Merge in Hive-queued offline expenses so this tile can't undercount
    // relative to My Expenses now that expenses queue offline (Phase 2 /
    // U2). Explicitly filters is_subsidy — previously this matched My
    // Expenses' own this-month figure only because addExpense() enforces
    // amount=0 for subsidy rows as an unenforced invariant (Phase 4 /
    // W2); this makes the query correct on its own instead of relying on
    // that.
    for (final e in ExpenseRepository().pendingExpenseModels()) {
      if (!e.isSubsidy && !e.expenseDate.isBefore(monthStart)) {
        total += e.amount;
      }
    }
    return total;
  }

  // ─── Total harvest record count ───────────────────────────────────────────

  Future<int> fetchHarvestRecordCount() async {
    int syncedCount = 0;
    try {
      final rows = await _client
          .from('harvest_records')
          .select('id')
          .eq('farmer_id', _userId)
          .eq('source_type', 'self');
      syncedCount = rows.length;
    } catch (_) {
      // Falls through to the pending-only count below — an offline
      // farmer should still see their queued harvests reflected here.
    }
    // Merge in Hive-queued offline harvests via the same source
    // HarvestRepository uses everywhere else (Home, Harvest Hub), so
    // this tile can't undercount relative to those screens (Phase 2 / U1).
    return syncedCount + HarvestRepository().pendingHarvestModels().length;
  }

  // ─── My Programs ────────────────────────────────────────────────────────────

  Future<List<MyProgramEntry>> fetchMyPrograms() =>
      _fetchProgramEntries(_userId, 'my_programs');

  /// The same records for ANOTHER Farmer: the read-only Programs tab of Farmer Details (Manager / Officer).
  Future<List<MyProgramEntry>> fetchProgramsOf(String farmerId) =>
      _fetchProgramEntries(farmerId, 'fd_my_programs_$farmerId');

  Future<List<MyProgramEntry>> _fetchProgramEntries(
    String farmerId,
    String cacheScreen,
  ) async {
    try {
      const memberCols =
          'id, program_id, status, enrolled_at, quantity_given, distributed_at, '
          'distributed_item_name, distributed_unit, ';
      const programCols =
          'program_name, program_type, description, program_purpose, status, distribution_category, image_url, cooperative_share_percent, member_discount_percent';
      const programColsOld =
          'program_name, program_type, description, program_purpose, status, distribution_category, image_url';
      const itemJoin =
          'cooperative_inventory!inventory_item_id(item_name, unit, image_url, item_type)';
      const itemJoinOld =
          'cooperative_inventory!inventory_item_id(item_name, unit, image_url)';
      final rows = await OfflineCache.load(
        screen: cacheScreen,
        fetch: () async {
          Future<List<Map<String, dynamic>>> read(String select) async =>
              List<Map<String, dynamic>>.from(
                await _client
                    .from('program_members')
                    .select(select)
                    .eq('farmer_id', farmerId)
                    .order('enrolled_at', ascending: false),
              );
          try {
            return await read(
              '${memberCols}cooperative_programs($programCols), $itemJoin',
            );
          } catch (_) {
            try {
              // The Item Type or cooperative_share_percent column is not in the database yet.
              return await read(
                '${memberCols}cooperative_programs($programColsOld), $itemJoinOld',
              );
            } catch (_) {
              return await read(
                '${memberCols}cooperative_programs($programCols), $itemJoinOld',
              );
            }
          }
        },
      );
      return rows.map((r) => MyProgramEntry.fromMap(r)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Everything the cooperative has given this Farmer, from the same program records as My Programs (nothing is
  /// stored a second time): crop items (seeds, seedlings, produce) and non-crop items (tools, livestock,
  /// supplies) alike, through a Free Distribution or a Harvest Return. Newest first.
  Future<List<MyProgramEntry>> fetchMyReceivedItems() async {
    final all = await fetchMyPrograms();
    final items = all.where((p) => p.isDistributed && !p.isSalesProgram).toList()
      ..sort((a, b) => b.distributedAt!.compareTo(a.distributedAt!));
    return items;
  }

  Future<int> fetchMyProgramCount() async {
    try {
      final rows = await _client
          .from('program_members')
          .select('id')
          .eq('farmer_id', _userId)
          .eq('status', 'active');
      return rows.length;
    } catch (_) {
      return 0;
    }
  }

  // ─── Upload profile photo ─────────────────────────────────────────────────
  // Delegates the actual Storage upload to the shared, role-agnostic
  // profile_photo_service.dart — the function that file's own doc comment
  // says exists specifically so this logic isn't duplicated per-role.
  // This method still owns the Farmer-specific part: writing the
  // resulting URL to user_information.
  /// Uploads now, or keeps the photo on this device when offline. A queued
  /// photo has no URL until it syncs.
  Future<PhotoSaveResult> updatePhoto({
    required Uint8List imageBytes,
    required String fileExtension,
  }) async {
    String? url;
    try {
      final outcome = await OfflineActions.run(
        kind: 'farmer_photo',
        payload: {'imageBytes': imageBytes, 'fileExtension': fileExtension},
        online: () async {
          url = await updatePhotoOnline(
            imageBytes: imageBytes,
            fileExtension: fileExtension,
          );
        },
      );
      return PhotoSaveResult(outcome: outcome, url: url);
    } catch (_) {
      return const PhotoSaveResult.failed();
    }
  }

  /// Uploads the photo and writes its URL. Throws on failure, so a queued
  /// photo that is rejected keeps its reason. Also run by offline replay.
  Future<String> updatePhotoOnline({
    required Uint8List imageBytes,
    required String fileExtension,
  }) async {
    await AuthService.requireActiveMembership();
    final url = await uploadProfilePhoto(
      client: _client,
      userId: _userId,
      imageBytes: imageBytes,
      fileExtension: fileExtension,
      throwOnFailure: true,
    );
    if (url == null) throw Exception('Photo upload failed.');
    await _client
        .from('user_information')
        .update({'profile_photo_url': url})
        .eq('user_id', _userId);
    try {
      await _client.from('farmer_profile_activity').insert({
        'farmer_id': _userId,
        ...activityRowFields(
          const AdminLogMessage('activityProfilePhotoUpdated'),
        ),
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
    return url;
  }

  // ─── Log password change ────────────────────────────────────────────────
  // ChangePasswordDialog is shared across all three roles and doesn't know
  // about farmer_profile_activity — it exposes an optional onSuccess hook
  // instead (purely additive, existing Admin/Buyer call sites unaffected).
  // FarmerEditProfileScreen calls this method through that hook.
  Future<void> logPasswordChanged() async {
    try {
      await _client.from('farmer_profile_activity').insert({
        'farmer_id': _userId,
        ...activityRowFields(const AdminLogMessage('activityPasswordChanged')),
        'created_at': DateTime.now().toIso8601String(),
      });
    } catch (_) {}
  }
}
