import '../../core/l10n/localized_labels.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/utils/person_name.dart';
import '../services/membership_document_service.dart';
import '../services/offline_actions.dart';
import 'admin_activity_repository.dart';
import '../models/admin_log_message.dart';

/// Admin "Add New Member" repository.
///
/// Design note on authentication:
/// The Supabase JS/Dart client's auth.signUp() method signs in AS the new user,
/// which would terminate the admin's current session. To avoid this, this
/// repository uses a direct database insert approach:
///
///   1. Call Supabase's admin auth endpoint via HTTP with the service role key
///      (ideal), OR
///   2. Insert the profile records directly and rely on an invitation/reset
///      email flow to set the password (what we do here — safe for small coops
///      where the admin hands the phone to the farmer in person or sends an SMS).
///
/// The admin-level auth user creation is handled via a Supabase
/// PostgreSQL function `create_farmer_account` that runs with SECURITY DEFINER
/// (bypasses RLS) and is called via rpc(). The SQL for this function is included
/// in supabase_schema_admin_create_member.sql.
///
/// If the RPC function is not yet deployed, the fallback mode creates only the
/// profile records (user_information, farmer_profiles, farmer_crops,
/// member_capital_shares) and returns a result asking admin to complete auth
/// via the Supabase dashboard or email invite.

class AddMemberRepository {
  final SupabaseClient _client = Supabase.instance.client;

  Future<SaveOutcome> createMemberQueued({
    required String username,
    required String password,
    required String surname,
    required String firstName,
    String? middleInitial,
    String? suffix,
    String? phoneNumber,
    String? contactEmail,
    DateTime? dateOfBirth,
    String? gender,
    required String farmName,
    required String street,
    String? building,
    required String houseNo,
    required double landAreaHectares,
    required int yearsFarming,
    required String farmOwnershipType,
    List<String> primaryCrops = const [],
    required MembershipDocumentPick residencyDoc,
    required MembershipDocumentPick farmingDoc,
    required MembershipDocumentPick validIdDoc,
    required bool bylawsAgreed,
    required bool orientationAgreed,
  }) {
    return OfflineActions.run(
      kind: 'admin_create_farmer',
      payload: {
        'username': username.trim(),
        'password': password,
        'surname': surname,
        'firstName': firstName,
        'middleInitial': middleInitial,
        'suffix': suffix,
        'phoneNumber': phoneNumber,
        'contactEmail': contactEmail,
        'dateOfBirth': encodeDate(dateOfBirth),
        'gender': gender,
        'farmName': farmName.trim(),
        'street': street.trim(),
        'building': building?.trim(),
        'houseNo': houseNo.trim(),
        'landAreaHectares': landAreaHectares,
        'yearsFarming': yearsFarming,
        'farmOwnershipType': farmOwnershipType.trim(),
        'primaryCrops': primaryCrops,
        'residencyDoc': residencyDoc.toMap(),
        'farmingDoc': farmingDoc.toMap(),
        'validIdDoc': validIdDoc.toMap(),
        'bylawsAgreed': bylawsAgreed,
        'orientationAgreed': orientationAgreed,
      },
      queueWhenOffline: true,
      online: () async {
        final res = await createMember(
          username: username,
          password: password,
          surname: surname,
          firstName: firstName,
          middleInitial: middleInitial,
          suffix: suffix,
          phoneNumber: phoneNumber,
          contactEmail: contactEmail,
          dateOfBirth: dateOfBirth,
          gender: gender,
          farmName: farmName,
          street: street,
          building: building,
          houseNo: houseNo,
          landAreaHectares: landAreaHectares,
          yearsFarming: yearsFarming,
          farmOwnershipType: farmOwnershipType,
          primaryCrops: primaryCrops,
          residencyDoc: residencyDoc,
          farmingDoc: farmingDoc,
          validIdDoc: validIdDoc,
          bylawsAgreed: bylawsAgreed,
          orientationAgreed: orientationAgreed,
        );
        if (!res.isSuccess) {
          throw Exception(res.message ?? currentL10n().dlServerUnexpected);
        }
      },
    );
  }

  Future<AddMemberResult> createMember({
    required String username,
    required String password,
    required String surname,
    required String firstName,
    String? middleInitial,
    String? suffix,
    String? phoneNumber,
    String? contactEmail,
    DateTime? dateOfBirth,
    String? gender, // male | female | prefer_not_to_say
    required String farmName,
    required String street,
    String? building,
    required String houseNo,
    required double landAreaHectares,
    required int yearsFarming,
    required String farmOwnershipType,
    List<String> primaryCrops = const [],
    MembershipDocumentPick? residencyDoc,
    MembershipDocumentPick? farmingDoc,
    MembershipDocumentPick? validIdDoc,
    bool bylawsAgreed = true,
    bool orientationAgreed = true,
  }) async {
    final fullName = PersonName.compose(
      firstName: firstName,
      middleInitial: middleInitial,
      surname: surname,
      suffix: suffix,
    );
    try {
      final uploadFolder =
          'staff_uploads/${DateTime.now().millisecondsSinceEpoch}_${username.trim().toLowerCase()}';
      String? residencyUrl = residencyDoc?.uploadedUrl;
      if (residencyDoc != null && residencyDoc.bytes != null) {
        residencyUrl = await MembershipDocumentService.uploadDocument(
          client: _client,
          folder: uploadFolder,
          docKey: 'residency',
          doc: residencyDoc,
        );
      }
      String? farmingUrl = farmingDoc?.uploadedUrl;
      if (farmingDoc != null && farmingDoc.bytes != null) {
        farmingUrl = await MembershipDocumentService.uploadDocument(
          client: _client,
          folder: uploadFolder,
          docKey: 'farming',
          doc: farmingDoc,
        );
      }
      String? validIdUrl = validIdDoc?.uploadedUrl;
      if (validIdDoc != null && validIdDoc.bytes != null) {
        validIdUrl = await MembershipDocumentService.uploadDocument(
          client: _client,
          folder: uploadFolder,
          docKey: 'valid_id',
          doc: validIdDoc,
        );
      }

      final response = await _client.rpc(
        'create_farmer_account',
        params: {
          'p_username': username.trim(),
          'p_password': password,
          'p_surname': PersonName.clean(surname),
          'p_first_name': PersonName.clean(firstName),
          'p_middle_initial': PersonName.cleanInitial(middleInitial),
          'p_suffix': PersonName.cleanSuffix(suffix),
          'p_phone_number':
              (phoneNumber != null && phoneNumber.trim().isNotEmpty)
                  ? phoneNumber.trim()
                  : null,
          'p_date_of_birth': dateOfBirth?.toIso8601String().split('T').first,
          'p_gender': gender,
          'p_initial_crops': primaryCrops,
          'p_contact_email':
              (contactEmail != null && contactEmail.trim().isNotEmpty)
                  ? contactEmail.trim()
                  : null,
          'p_farm_name': farmName.trim(),
          'p_farm_street': street.trim(),
          'p_farm_building': (building != null && building.trim().isNotEmpty)
              ? building.trim()
              : null,
          'p_farm_house_no': houseNo.trim(),
          'p_land_area_hectares': landAreaHectares,
          'p_years_farming': yearsFarming,
          'p_farm_ownership_type': farmOwnershipType.trim(),
          'p_proof_of_residency_url': residencyUrl,
          'p_proof_of_residency_name': residencyDoc?.fileName,
          'p_proof_of_farming_url': farmingUrl,
          'p_proof_of_farming_name': farmingDoc?.fileName,
          'p_valid_id_url': validIdUrl,
          'p_valid_id_name': validIdDoc?.fileName,
          'p_bylaws_agreed': bylawsAgreed,
          'p_orientation_agreed': orientationAgreed,
        },
      );

      // RPC returns the new user_id on success
      final newUserId = response as String?;
      if (newUserId != null && newUserId.isNotEmpty) {
        AdminActivityRepository().log(
          module: 'members',
          actionType: 'added',
          message: AdminLogMessage('adminLogMemberAdded', {'fullName': fullName}),
          referenceId: newUserId,
        );
        return AddMemberResult.success(userId: newUserId);
      }
      return AddMemberResult.failure(
        step: 'Account Creation',
        message: currentL10n().dlServerUnexpected,
      );
    } catch (rpcError) {
      // RPC not deployed yet — fall through to manual field validation check
      // and return a clear error so the admin knows what happened.
      return AddMemberResult.failure(
        step:    'Account Creation',
        message: _parseError(rpcError),
      );
    }
  }

  String _parseError(Object e) {
    final l = currentL10n();
    final msg = e.toString().toLowerCase();
    if (msg.contains('already used by another account')) {
      return msg.contains('phone') ? l.errPhoneUsed : l.registerEmailTaken;
    }
    if (msg.contains('valid philippine mobile')) {
      return l.addMemberPhoneInvalid;
    }
    if (msg.contains('valid email')) {
      return l.addMemberEmailInvalid;
    }
    if (msg.contains('at least 18 years')) {
      return l.addMemberAgeRequirement;
    }
    if (msg.contains('already registered') ||
        msg.contains('already taken') ||
        msg.contains('already exists')) {
      return l.registerUsernameTaken;
    }
    if (msg.contains('username must be')) {
      return l.dlUsernameRule;
    }
    if ((msg.contains('function') && msg.contains('does not exist')) ||
        msg.contains('pgrst202') ||
        msg.contains('schema cache')) {
      final detail = e is PostgrestException
          ? ' (${e.code ?? '404'}: ${e.message}${e.hint != null ? ' — ${e.hint}' : ''})'
          : '';
      return 'The account creation function is not yet deployed. '
          'Please run supabase_schema_create_farmer_account_5step_fix.sql '
          'first.$detail';
    }
    if (msg.contains('password')) {
      return l.passwordMinLength;
    }
    if (e is StorageException) {
      return 'Document upload failed (${e.statusCode ?? '400'}): ${e.message}';
    }
    if (msg.contains('network') || msg.contains('connection')) {
      return l.errNetwork;
    }
    return l.dlCreateAccountFailed;
  }
}

// ─── Result wrapper ────────────────────────────────────────────────────────────

class AddMemberResult {
  final bool isSuccess;
  final bool isPartial;
  final String? userId;
  final String? failedStep;
  final String? message;

  const AddMemberResult._({
    required this.isSuccess,
    required this.isPartial,
    this.userId,
    this.failedStep,
    this.message,
  });

  factory AddMemberResult.success({required String userId}) =>
      AddMemberResult._(isSuccess: true, isPartial: false, userId: userId);

  factory AddMemberResult.failure({
    required String step,
    required String message,
  }) => AddMemberResult._(
        isSuccess: false,
        isPartial: false,
        failedStep: step,
        message: message,
      );

  factory AddMemberResult.partialFailure({
    required String userId,
    required String step,
    required String message,
  }) => AddMemberResult._(
        isSuccess: false,
        isPartial: true,
        userId: userId,
        failedStep: step,
        message: message,
      );
}
