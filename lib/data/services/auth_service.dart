import '../../core/l10n/localized_labels.dart';
import 'dart:async' show unawaited;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../../core/constants/app_constants.dart';
import '../../core/utils/activity_throttle.dart';
import '../../core/utils/input_validation_utils.dart';
import '../../core/utils/person_name.dart';
import '../../routes/app_routes.dart';
import '../models/suspension_notice.dart';
import '../models/user_model.dart';
import 'account_status_watcher.dart';
import 'active_session_watcher.dart';
import 'app_settings_service.dart';
import 'device_name_service.dart';
import 'guest_mode_service.dart';
import 'hive_service.dart';
import 'market_types_service.dart';
import 'membership_document_service.dart';
import 'offline_actions.dart';
import 'push_notification_service.dart';
import 'staff_permission_service.dart';
import 'offline_preload.dart';
import 'sync_service.dart';
import 'feature_restriction_service.dart';
import 'connectivity_service.dart';

/// Thrown when a failed self-registration could not be rolled back. The
/// account may still exist, so the user is asked to contact the cooperative.
/// Carries no technical detail; the cause is logged where it happened.
class RegistrationNotCancelledException implements Exception {
  const RegistrationNotCancelledException();
}

/// Destination after signing out or opening the app while signed out:
/// skips Welcome when Remember Me is enabled so the user lands on Login.
String signedOutDestination() =>
    HiveService.getRememberMe() ? AppRoutes.login : AppRoutes.welcome;

class AuthService {
  AuthService._();

  static final SupabaseClient _client = Supabase.instance.client;

  // ── Session ──────────────────────────────────────────────────────────────────

  static bool get isLoggedIn => _client.auth.currentSession != null;
  static User? get currentUser => _client.auth.currentUser;
  static Session? get currentSession => _client.auth.currentSession;

  static Future<String?> getCurrentUserRole() async {
    final user = _client.auth.currentUser;
    if (user == null) return null;
    try {
      final response = await _client
          .from('user_roles')
          .select('role')
          .eq('user_id', user.id)
          .single();
      return response['role'] as String?;
    } catch (_) {
      return HiveService.getUserRole();
    }
  }

  // ── Activity ──────────────────────────────────────────────────────────────────
  // Records that this account is in use (user_information.last_active_at),
  // which is what the Manager's Active / Inactive status is derived from. Called
  // on sign-in, when the app starts with a saved session, and when it returns to
  // the foreground, so someone who stays signed in is not mistaken for idle.
  // Never blocks or fails anything; at most one request per
  // [ActivityThrottle.minGap] unless [force].
  static final ActivityThrottle _activity = ActivityThrottle();

  static void touchLastActive({bool force = false}) {
    if (!isLoggedIn || HiveService.isPasswordResetPending) return;
    final now = DateTime.now();
    if (!_activity.shouldStamp(now, force: force)) return;
    _activity.markStamped(now);
    unawaited(() async {
      try {
        await _client.rpc('touch_last_active');
      } catch (_) {
        // Offline or refused: try again at the next chance.
        _activity.markFailed();
      }
    }());
  }

  // ── Welcome Congratulations ───────────────────────────────────────────────────
  /// True exactly once for a newly onboarded Buyer, Officer or approved Farmer
  /// (see supabase_schema_welcome_congrats.sql). False for everyone else and on
  /// any error, so a failure never shows the dialog by mistake.
  static Future<bool> claimWelcomeCongratulations() async {
    try {
      final r = await _client.rpc('claim_welcome_congrats');
      return r == true;
    } catch (_) {
      return false;
    }
  }

  // ── Login ─────────────────────────────────────────────────────────────────────
  // Accepts a SAGANA username (Officer/Farmer/Buyer) or a VERIFIED email (any
  // role; the Manager has no username and always signs in with their email).
  // Usernames are stored with the @sagana.local suffix in Supabase Auth.

  static Future<UserModel> login({
    required String identifier, // email or username
    required String password,
  }) async {
    final email = await _resolveLoginEmail(identifier.trim());

    final response = await _client.auth.signInWithPassword(
      email: email,
      password: password,
    );

    if (response.user == null) {
      throw const AuthException('Login failed. Please check your credentials.');
    }

    final role = await getCurrentUserRole();
    if (role == null) {
      await _client.auth.signOut();
      throw const AuthException(
        'Account role not found. Contact SP3 Cooperative.',
      );
    }

    // Whether the address that just signed in is a username address or an email
    // is not decided here: the database only ever holds a verified email as a
    // sign-in address (script 21), so an unverified email never reaches this
    // point, and a username always does.
    final authEmail = response.user!.email ?? email;

    // Fetch membership status (farmers) and the forced-password-change
    // flag (all roles — an admin-issued temporary password can apply to
    // Farmer/Officer/Buyer/Admin alike, see AccountManagementRepository)
    // in one query.
    String memberStatus = 'active';
    bool mustChangePassword = false;
    bool pendingAcknowledgement = false;
    try {
      // suspension_reason wasn't previously selected here at all, so the
      // reason branch below always read null even though the column was
      // populated — the suspended-farmer message never actually showed
      // the admin's reason. Fixed alongside extending this guard to buyer.
      final statusRow = await _client
          .from('user_roles')
          .select(
            'status, must_change_password, pending_acknowledgement, suspension_reason, suspended_until',
          )
          .eq('user_id', response.user!.id)
          .single();

      memberStatus = statusRow['status'] as String? ?? 'active';
      if (role == 'farmer') {
        pendingAcknowledgement =
            statusRow['pending_acknowledgement'] as bool? ?? false;
      }

      // Blocked status — Suspended stops a FARMER's login with the recorded
      // reason (Issue 5 / Decision D17). Buyers cannot be suspended: they are
      // only Active or Inactive, and the database refuses a suspended Buyer.
      // Draft/Pending/Rejected are farmer-application-only statuses and still
      // log in (they land on the Pending Applicant screen). Inactive is
      // derived, never a stored value, and never blocks anyone.
      if (role == 'farmer' && memberStatus == 'suspended') {
        final reason = statusRow['suspension_reason'] as String?;
        final until = statusRow['suspended_until'] as String?;
        await _client.auth.signOut();
        // The login screen shows the red suspension notice from this.
        throw AccountSuspendedException(
          SuspensionNotice(
            reason: reason?.trim(),
            suspendedUntil: until == null
                ? null
                : DateTime.parse(until).toLocal(),
          ),
        );
      }
      mustChangePassword = statusRow['must_change_password'] as bool? ?? false;
    } catch (e) {
      // Re-throw a suspension (AccountSuspendedException); swallow only
      // genuine connectivity/shape failures (the original behaviour).
      if (e is AuthException || e is AccountSuspendedException) rethrow;
    }

    // Claim sole active device session and revoke older refresh tokens on any
    // previously signed-in device (all roles: admin, officer, farmer, buyer).
    try {
      final deviceName = await DeviceNameService.getDeviceName();
      await _client.rpc(
        'claim_active_session',
        params: {'p_device_name': deviceName},
      );
      await _client.auth.signOut(scope: SignOutScope.others);
    } catch (e) {
      debugPrint('claim_active_session / signOut(others) skipped: $e');
    }

    // Stamp last activity for the derived "Inactive" indicator (Decision
    // D8). Fire-and-forget — never let this block or fail a login.
    touchLastActive(force: true);

    // Officer capability is a fixed role (every Admin module except the
    // Members tab) — no per-account permission scope to fetch (Decision D12).

    final infoResponse = await _client
        .from('user_information')
        .select('full_name, phone_number, profile_photo_url, username')
        .eq('user_id', response.user!.id)
        .maybeSingle();

    final userModel = UserModel(
      id: response.user!.id,
      email: authEmail,
      role: role,
      status: memberStatus,
      fullName: infoResponse?['full_name'] as String?,
      phoneNumber: infoResponse?['phone_number'] as String?,
      profilePhotoUrl: infoResponse?['profile_photo_url'] as String?,
    );

    // Another account's saved identity and snapshots never carry over to this one.
    final previousUser = HiveService.getUserId();
    if (previousUser != null && previousUser != userModel.id) {
      StaffPermissions.instance.clear();
      FeatureRestrictionService.instance.clear();
      await HiveService.clearUserSession();
    }

    await HiveService.saveUserSession(
      userId: userModel.id,
      email: authEmail,
      role: userModel.role,
      fullName: userModel.fullName,
    );

    // Cache membership status for offline splash routing
    await HiveService.saveMemberStatus(memberStatus);
    await HiveService.savePendingAcknowledgement(pendingAcknowledgement);
    await HiveService.saveMustChangePassword(mustChangePassword);

    await AppSettingsService.instance.reloadForUser(userModel.id);

    // Market types and selling channels are database data; load them for this
    // user before the first screen needs a label.
    await MarketTypes.instance.refresh();
    MarketTypes.instance.start();

    // An Officer's View Only / Manage level per module, read before the first
    // screen draws its action buttons.
    await StaffPermissions.instance.refresh();
    StaffPermissions.instance.start();

    AccountStatusWatcher.instance.start();
    ActiveSessionWatcher.instance.start();

    // A real session replaces any guest exploration. Done last, so the guest
    // screens are only rebuilt once the signed-in account is fully set up (and
    // a failed or suspended login leaves the visitor exploring as before).
    GuestModeService.instance.exit();

    unawaited(SyncService.syncPending());
    // Saved data was cleared at the last logout: save this user's pages again
    // so they are there when the connection is not.
    unawaited(OfflinePreload.run());
    return userModel;
  }

  // ── Self-Registration (Farmers + Buyers) ─────────────────────────────────────
  // Creates the sign-in identity, then hands everything else to the database:
  // register_account() decides the role/status, validates every field, writes
  // the profile rows and the fixed Farmer address, and issues the member
  // identifier in one transaction. Registration does not look the person up in
  // any registry; the full name is ordinary text and need not be unique.
  //
  // A new Farmer lands in 'pending' (it appears in Manager > Members at once);
  // a Buyer is 'active' and never enters the Members approval workflow.

  static Future<UserModel> register({
    required String username,
    required String password,
    required String surname,
    required String firstName,
    String? middleInitial, // optional; one letter
    String? suffix, // optional; Jr., Sr., II, III, IV or V
    required String role, // 'farmer' | 'buyer'
    String? phoneNumber, // optional; Philippine mobile
    String? contactEmail, // optional; stored as a contact address, not verified
    DateTime? dateOfBirth, // farmers — 18+ enforced here and by the database
    String? gender, // male | female | prefer_not_to_say
    // Farmers only: 5-step application fields.
    String? farmName,
    String? street,
    String? building,
    String? houseNo,
    double? landAreaHectares,
    int? yearsFarming,
    String? farmOwnershipType,
    List<String> primaryCrops = const [],
    MembershipDocumentPick? residencyDoc,
    MembershipDocumentPick? farmingDoc,
    MembershipDocumentPick? validIdDoc,
    bool bylawsAgreed = false,
    bool orientationAgreed = false,
  }) async {
    final cleanSurname = PersonName.clean(surname);
    final cleanFirstName = PersonName.clean(firstName);
    final cleanInitial = PersonName.cleanInitial(middleInitial);
    final cleanSuffix = PersonName.cleanSuffix(suffix);
    final normalizedUsername = normalizeUsername(username);
    final trimmedContactEmail = contactEmail?.trim();
    final trimmedPhone = phoneNumber?.trim();

    // Checked before any sign-in identity exists, so a mistyped name never
    // creates (and then has to roll back) an account.
    final l = currentL10n();
    if (PersonName.checkPart(cleanSurname, required: true) != null) {
      throw AuthException(l.authErrSurname);
    }
    if (PersonName.checkPart(cleanFirstName, required: true) != null) {
      throw AuthException(l.authErrFirstName);
    }
    if (!PersonName.isValidInitial(middleInitial)) {
      throw AuthException(l.authErrMiddleInitial);
    }
    if ((suffix ?? '').trim().isNotEmpty && cleanSuffix == null) {
      throw AuthException(l.authErrSuffix);
    }
    final fullName = PersonName.compose(
      firstName: cleanFirstName,
      middleInitial: cleanInitial,
      surname: cleanSurname,
      suffix: cleanSuffix,
    );
    if (!isValidUsernameFormat(normalizedUsername)) {
      throw AuthException(l.authErrUsernameFormat);
    }

    // 18+ membership rule (farmers only — not Buyers).
    if (role == AppConstants.roleFarmer && dateOfBirth != null) {
      final now = DateTime.now();
      final eighteenthBirthday = DateTime(
        dateOfBirth.year + 18,
        dateOfBirth.month,
        dateOfBirth.day,
      );
      if (eighteenthBirthday.isAfter(now)) {
        throw AuthException(l.dlAuthAge18);
      }
    }

    String? normalizedPhone;
    if (trimmedPhone != null && trimmedPhone.isNotEmpty) {
      normalizedPhone = normalizePhilippineMobile(trimmedPhone);
      if (normalizedPhone == null) {
        throw AuthException(l.registerInvalidPhone);
      }
    }
    if (trimmedContactEmail != null && trimmedContactEmail.isNotEmpty) {
      if (!isValidEmailFormat(trimmedContactEmail)) {
        throw AuthException(l.registerInvalidEmail);
      }
    }

    // Pre-checks, so an unavailable username or email is reported before any
    // sign-in identity exists. They are a convenience only: the database
    // re-checks username, email and phone and is the final authority, so a
    // check that cannot run never blocks registration.
    final usernameStatus = await checkUsernameAvailability(normalizedUsername);
    if (usernameStatus == UsernameStatus.taken) {
      throw const AuthException('This username is already taken.');
    }
    if (trimmedContactEmail != null && trimmedContactEmail.isNotEmpty) {
      final emailFree = await isEmailAvailable(trimmedContactEmail);
      if (!emailFree) {
        throw const AuthException(
          'This email address is already used by another account.',
        );
      }
      // The domain after the @ must be able to receive mail. This catches a
      // mistyped or made-up domain; it does not prove the mailbox exists or
      // is the person's (see supabase/functions/validate-contact). A lookup
      // that cannot run is not a "no".
      if (await checkEmailDomain(trimmedContactEmail) ==
          EmailDomainStatus.noMailServer) {
        throw const AuthException(
          'This email address cannot receive mail. Please check it for '
          'typing mistakes.',
        );
      }
    }

    final authEmail = toAuthEmail(normalizedUsername);

    final response = await _client.auth.signUp(
      email: authEmail,
      password: password,
    );

    if (response.user == null) {
      throw const AuthException('Registration failed. Please try again.');
    }

    final userId = response.user!.id;

    try {
      String? residencyUrl = residencyDoc?.uploadedUrl;
      String? farmingUrl = farmingDoc?.uploadedUrl;
      String? validIdUrl = validIdDoc?.uploadedUrl;

      if (role == AppConstants.roleFarmer) {
        if (residencyDoc != null && residencyDoc.bytes != null) {
          residencyUrl = await MembershipDocumentService.uploadDocument(
            client: _client,
            folder: userId,
            docKey: 'residency',
            doc: residencyDoc,
          );
        }
        if (farmingDoc != null && farmingDoc.bytes != null) {
          farmingUrl = await MembershipDocumentService.uploadDocument(
            client: _client,
            folder: userId,
            docKey: 'farming',
            doc: farmingDoc,
          );
        }
        if (validIdDoc != null && validIdDoc.bytes != null) {
          validIdUrl = await MembershipDocumentService.uploadDocument(
            client: _client,
            folder: userId,
            docKey: 'valid_id',
            doc: validIdDoc,
          );
        }
      }

      final result = await _client.rpc(
        'register_account',
        params: {
          'p_role': role,
          'p_surname': cleanSurname,
          'p_first_name': cleanFirstName,
          'p_middle_initial': cleanInitial,
          'p_suffix': cleanSuffix,
          'p_username': normalizedUsername,
          'p_phone_number': normalizedPhone,
          'p_contact_email':
              (trimmedContactEmail != null && trimmedContactEmail.isNotEmpty)
              ? trimmedContactEmail
              : null,
          'p_date_of_birth': role == AppConstants.roleFarmer
              ? dateOfBirth?.toIso8601String().split('T').first
              : null,
          'p_gender': role == AppConstants.roleFarmer ? gender : null,
          'p_farm_name':
              role == AppConstants.roleFarmer ? farmName?.trim() : null,
          'p_farm_street':
              role == AppConstants.roleFarmer ? street?.trim() : null,
          'p_farm_building':
              role == AppConstants.roleFarmer ? building?.trim() : null,
          'p_farm_house_no':
              role == AppConstants.roleFarmer ? houseNo?.trim() : null,
          'p_land_area_hectares':
              role == AppConstants.roleFarmer ? landAreaHectares : null,
          'p_years_farming':
              role == AppConstants.roleFarmer ? yearsFarming : null,
          'p_farm_ownership_type':
              role == AppConstants.roleFarmer ? farmOwnershipType?.trim() : null,
          'p_primary_crops':
              role == AppConstants.roleFarmer ? primaryCrops : const <String>[],
          'p_proof_of_residency_url':
              role == AppConstants.roleFarmer ? residencyUrl : null,
          'p_proof_of_residency_name':
              role == AppConstants.roleFarmer ? residencyDoc?.fileName : null,
          'p_proof_of_farming_url':
              role == AppConstants.roleFarmer ? farmingUrl : null,
          'p_proof_of_farming_name':
              role == AppConstants.roleFarmer ? farmingDoc?.fileName : null,
          'p_valid_id_url': role == AppConstants.roleFarmer ? validIdUrl : null,
          'p_valid_id_name':
              role == AppConstants.roleFarmer ? validIdDoc?.fileName : null,
          'p_bylaws_agreed':
              role == AppConstants.roleFarmer ? bylawsAgreed : false,
          'p_orientation_agreed':
              role == AppConstants.roleFarmer ? orientationAgreed : false,
        },
      );

      final data = result is Map ? result : const <String, dynamic>{};
      // End the temporary sign-up session so the applicant signs in cleanly
      // via the Login screen (which routes Pending Applicants to Pending Home).
      try {
        await _client.auth.signOut();
      } catch (_) {}
      return UserModel(
        id: userId,
        email: authEmail,
        role: role,
        status: data['status'] as String? ?? 'pending',
        fullName: fullName,
        phoneNumber: normalizedPhone,
      );
    } catch (e) {
      // Technical detail stays in the log only.
      debugPrint('AuthService.register failed after signup: $e');
      // Roll back the account created above, so its username and email are
      // freed and no unusable account is left behind.
      final rolledBack = await _cancelFailedRegistration();
      try {
        await _client.auth.signOut();
      } catch (_) {}
      if (!rolledBack) throw const RegistrationNotCancelledException();
      // The database's own validation messages (raised with RAISE EXCEPTION,
      // SQLSTATE P0001) are written for people; anything else is not.
      if (e is PostgrestException &&
          e.code == 'P0001' &&
          e.message.isNotEmpty) {
        throw AuthException(e.message);
      }
      rethrow;
    }
  }

  // ── Logout ────────────────────────────────────────────────────────────────────

  /// True while this class is ending a session itself, so the sign-out listener in
  /// main.dart does not treat it as the session being lost.
  static bool endingSession = false;

  static Future<void> logout({bool skipReleaseSession = false}) async {
    endingSession = true;
    try {
      await _logout(skipReleaseSession: skipReleaseSession);
    } finally {
      endingSession = false;
    }
  }

  static Future<void> _logout({bool skipReleaseSession = false}) async {
    AccountStatusWatcher.instance.stop();
    ActiveSessionWatcher.instance.stop();
    MarketTypes.instance.stop();
    StaffPermissions.instance.clear();
    FeatureRestrictionService.instance.clear();
    GuestModeService.instance.exit();
    // Stop pushing this user's notifications to this phone while the session
    // can still authorise it.
    await PushNotificationService.instance.unregister();
    if (!skipReleaseSession && _client.auth.currentSession != null) {
      try {
        await _client.rpc('release_active_session');
      } catch (_) {}
    }
    await _client.auth.signOut(scope: SignOutScope.local);
    await HiveService.clearUserSession();
  }

  // ── One account, one identity ────────────────────────────────────────────────
  //
  // The role, name and Officer levels saved on the device are written at sign-in for
  // one account, while the session itself belongs to Supabase. They can come apart (a
  // password-reset session, a session that was ended or restored by the SDK, local
  // data left by someone who used the device before). The saved identity must never
  // decide what the signed-in account may see or do, so it is checked against the
  // session at start-up and the mismatch is ended, not repaired by guessing.

  /// Ends the session and every trace of its identity on this device, without
  /// touching other devices (local scope).
  static Future<void> _discardLocalSession() async {
    endingSession = true;
    try {
      AccountStatusWatcher.instance.stop();
      ActiveSessionWatcher.instance.stop();
      StaffPermissions.instance.clear();
      FeatureRestrictionService.instance.clear();
      if (_client.auth.currentSession != null) {
        try {
          await PushNotificationService.instance.unregister();
        } catch (_) {}
        try {
          await _client.auth.signOut(scope: SignOutScope.local);
        } catch (_) {}
      }
      await HiveService.clearUserSession();
    } finally {
      endingSession = false;
    }
  }

  /// Run once at start-up, before any screen reads the saved identity.
  ///  * A password-reset session found still open is ended: it was never a sign-in.
  ///  * A session whose account is not the one saved on the device (or that has no saved
  ///    identity at all) is ended, so it cannot inherit another account's role.
  ///  * A saved sign-in with no session left, while online, is cleared: the account was
  ///    signed out by the server, and requests would otherwise go out unauthenticated.
  static Future<void> reconcileLocalSession() async {
    try {
      final user = _client.auth.currentUser;
      if (user == null) {
        if (HiveService.isLoggedIn() &&
            await ConnectivityService.instance.checkConnectivity()) {
          await _discardLocalSession();
        }
        return;
      }
      final saved = HiveService.getUserId();
      if (HiveService.isPasswordResetPending ||
          !HiveService.isLoggedIn() ||
          saved == null ||
          saved != user.id) {
        await _discardLocalSession();
      }
    } catch (e) {
      debugPrint('reconcileLocalSession failed: $e');
    }
  }

  // ── Password Change ───────────────────────────────────────────────────────────

  // Used by the forced-password-change flow only (an admin-issued
  // temporary password the user doesn't know a "current" value for).
  // For the user-initiated Settings > change-password flow, see
  // SettingsRepository.changePassword(), which re-authenticates with the
  // current password first — a deliberately different method in a
  // different class for a deliberately different flow, not a duplicate.
  static Future<void> changePassword(String newPassword) async {
    await _client.auth.updateUser(UserAttributes(password: newPassword));
  }

  /// True when [password] is the one the Manager's reset replaced (kept by the database
  /// until the new password is set). Fails safe: if the check cannot run, the server
  /// still refuses the temporary password itself.
  static Future<bool> newPasswordMatchesPrevious(String password) async {
    try {
      final result = await _client.rpc(
        'new_password_matches_previous',
        params: {'p_password': password},
      );
      return result as bool? ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Clears the forced-password-change flag after a successful update via
  /// ForcePasswordChangeScreen.
  static Future<void> clearMustChangePassword() async {
    await _client.rpc('clear_must_change_password');
    await HiveService.saveMustChangePassword(false);
  }

  // ── Password Reset ───────────────────────────────────────────────────────────
  //
  // Admin-only in practice (see LoginScreen — farmers/officers/buyers are routed
  // to a "contact SP3" message instead of this, since they authenticate with
  // usernames, not real inboxes).
  //
  // Uses an OTP code, not a clickable link. A clickable magic link requires
  // the PKCE code_verifier to still be present in the local storage of
  // whichever browser/device completes the exchange — which fails whenever
  // the request and the click happen on different devices or browsers
  // (e.g. requesting on a phone, opening the email on a desktop). That's
  // normal behavior for email, not an edge case, so a link-based flow was
  // never going to be reliable here. A manually-entered code has no such
  // requirement — see ResetPasswordScreen for the verification step.

  static Future<void> sendPasswordReset(String email) async {
    await _client.auth.resetPasswordForEmail(email.trim());
  }

  /// Fails safe toward FALSE — if this check itself fails, we route to
  /// the Admin-assisted fallback rather than risk sending someone into
  /// an OTP flow we couldn't actually confirm they're eligible for.
  static Future<bool> canUseOtpReset(String identifier) async {
    try {
      final result = await _client.rpc(
        'can_use_otp_reset',
        params: {'p_identifier': identifier.trim()},
      );
      return result as bool? ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Checks the emailed code. The account being recovered is signed in by Supabase
  /// only so that the new password can be set, so first of all whatever was signed in
  /// on this device (and its saved role and permissions) is ended: two accounts never
  /// share the device's saved identity. Afterwards the session is marked as a
  /// password reset, not a sign-in, until [finishPasswordReset] or [abandonPasswordReset].
  static Future<void> verifyPasswordResetOtp({
    required String email,
    required String token,
  }) async {
    await _discardLocalSession();
    // Mark the reset BEFORE the recovery session exists: verifyOTP fires the
    // signed-in auth event immediately, and every listener that reacts to it
    // (activity stamp, single-device watcher) must already know this is a reset.
    await HiveService.setPasswordResetPending(true);
    try {
      await _client.auth.verifyOTP(
        email: email.trim(),
        token: token.trim(),
        type: OtpType.recovery,
      );
    } catch (_) {
      await HiveService.setPasswordResetPending(false);
      rethrow;
    }
  }

  /// Sets the new password for the account that passed the code check, then ends that
  /// session so the person signs in normally with the new password. Throws the
  /// server's own error (same password, weak password, expired session) so the screen
  /// can say exactly what to fix; the session stays open so they can try again.
  static Future<void> finishPasswordReset(String newPassword) async {
    await _client.auth.updateUser(UserAttributes(password: newPassword));
    // Clear any admin-issued temp-password flag so OTP recovery doesn't loop
    // back into ForcePasswordChangeScreen on the next login.
    try {
      await _client.rpc('clear_must_change_password');
    } catch (_) {}
    await _discardLocalSession();
  }

  /// The reset was left unfinished (back, close, new code): end its session.
  static Future<void> abandonPasswordReset() async {
    if (HiveService.isPasswordResetPending) {
      await _discardLocalSession();
    }
  }

  // ── Request Password Assistance (Farmer/Officer/Buyer, pre-authentication) ─────
  // Called from the Login screen's Contact Admin sheet — no logged-in user
  // exists at this point, unlike every other method in this section. See
  // request_password_assistance() in
  // supabase_schema_password_assistance_requests.sql for the enumeration-
  // safety reasoning behind why this returns void with no success/failure
  // signal either way.

  static Future<void> requestPasswordAssistance(String username) async {
    await _client.rpc(
      'request_password_assistance',
      params: {'p_username': username.trim()},
    );
  }

  // ── Check username availability ───────────────────────────────────────────────

  /// Asks the database whether [username] can be used. The database is the one
  /// place that can answer: it sees every account (a signed-out caller cannot
  /// read account rows) and applies the same case-insensitive rule the unique
  /// index enforces. [UsernameStatus.error] means the check could not run.
  static Future<UsernameStatus> checkUsernameAvailability(
    String username,
  ) async {
    try {
      final result = await _client.rpc(
        'check_username_available',
        params: {'p_username': username.trim()},
      );
      switch (result) {
        case 'available':
          return UsernameStatus.available;
        case 'taken':
          return UsernameStatus.taken;
        case 'invalid':
          return UsernameStatus.invalid;
      }
      return UsernameStatus.error;
    } catch (_) {
      return UsernameStatus.error;
    }
  }

  // ── Duplicate-contact guards ──────────────────────────────────────────────────
  // Full names are ordinary text and are NOT checked for duplicates: two
  // people may share a name. Only the username, email and phone number are
  // unique.

  /// Asks the validate-contact Edge Function whether the domain of [email]
  /// can receive mail at all (it publishes a mail server). This is a check of
  /// the DOMAIN only: it cannot tell whether the mailbox exists or whether the
  /// person owns it. [EmailDomainStatus.unknown] means the check could not run
  /// (offline, function not deployed, DNS trouble) and must not block anyone.
  static Future<EmailDomainStatus> checkEmailDomain(String email) async {
    try {
      final response = await _client.functions
          .invoke('validate-contact', body: {'email': email.trim()})
          .timeout(const Duration(seconds: 6));
      final data = response.data;
      final status = data is Map ? data['status'] : null;
      if (status == 'ok') return EmailDomainStatus.ok;
      if (status == 'no_mail_server') return EmailDomainStatus.noMailServer;
      return EmailDomainStatus.unknown;
    } catch (_) {
      return EmailDomainStatus.unknown;
    }
  }

  /// TRUE when [email] is not already used by another account's
  /// `contact_email`. An empty string is treated as available (email is
  /// optional). Fails safe toward TRUE on error — the server-side insert
  /// still enforces uniqueness.
  static Future<bool> isEmailAvailable(String email) async {
    final trimmed = email.trim();
    if (trimmed.isEmpty) return true;
    try {
      final result = await _client.rpc(
        'check_email_available',
        params: {'p_email': trimmed},
      );
      return result as bool? ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Phone counterpart of [isEmailAvailable]: false when another account
  /// already has this phone number. Fails open, like the email check.
  static Future<bool> isPhoneAvailable(String phone) async {
    final trimmed = phone.trim();
    if (trimmed.isEmpty) return true;
    try {
      final result = await _client.rpc(
        'check_phone_available',
        params: {'p_phone': trimmed},
      );
      return result as bool? ?? false;
    } catch (_) {
      // Fail closed: if the check cannot run, the number is treated as taken
      // and registration asks for admin help, rather than skipping the check.
      return false;
    }
  }

  /// Deletes the account created by the registration attempt that just
  /// failed. Runs server-side (cancel_failed_registration) and only for the
  /// signed-in user. Best-effort: a failure is logged, not thrown, so the
  /// original error still reaches the user.
  static Future<bool> _cancelFailedRegistration() async {
    try {
      await _client.rpc('cancel_failed_registration');
      return true;
    } catch (e) {
      debugPrint('AuthService: could not roll back failed registration: $e');
      return false;
    }
  }

  // ── Error Parser ──────────────────────────────────────────────────────────────

  /// Supabase Auth refused the email/username + password pair. (Also what an
  /// unverified email gets: it is simply not a sign-in address.)
  static bool isInvalidCredentials(Object error) {
    if (error is! AuthException) return false;
    final msg = error.message.toLowerCase();
    return msg.contains('invalid login credentials') ||
        msg.contains('invalid credentials');
  }

  static String parseAuthError(Object error) {
    final l = currentL10n();
    if (error is AuthException) {
      final msg = error.message.toLowerCase();
      if (msg.contains('invalid login credentials') ||
          msg.contains('invalid credentials')) {
        return l.dlAuthIncorrect;
      }
      if (msg.contains('already registered') ||
          msg.contains('already been registered')) {
        return l.registerUsernameTaken;
      }
      if (msg.contains('password should be at least')) {
        return l.passwordMinLength;
      }
      if (msg.contains('rate limit') || msg.contains('too many failed sign-in')) {
        // The second wording is the sign-in lockout (supabase_schema_security_03_signin_lockout.sql).
        return l.dlAuthTooMany;
      }
      // Refusals this app raises itself, shown in the chosen language.
      if (msg.contains('login failed')) return l.dlAuthLoginFailed;
      if (msg.contains('account role not found')) return l.dlAuthRoleMissing;
      if (msg.contains('at least 18 years old')) return l.dlAuthAge18;
      if (msg.contains('valid philippine mobile')) {
        return l.registerInvalidPhone;
      }
      if (msg.contains('valid email address')) return l.registerInvalidEmail;
      if (msg.contains('username is already taken')) {
        return l.registerUsernameTaken;
      }
      if (msg.contains('email address is already used')) {
        return l.registerEmailTaken;
      }
      return error.message;
    }
    return l.dlAuthUnexpected;
  }

  // ── Membership Guard ─────────────────────────────────────────────────────
  // Server-side second layer of defense against pending farmers writing
  // cooperative data — the router redirect handles normal navigation, but a
  // deep link or stale UI state could still reach a write method directly.

  /// Throws if the current user's membership/account status is not active.
  /// Call at the top of any repository method that writes cooperative data.
  /// Message is status-aware: 'pending' (farmers awaiting admin approval)
  /// and 'suspended' (any role an admin has suspended) get distinct,
  /// accurate copy rather than one generic message.
  static Future<void> requireActiveMembership() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception(currentL10n().authErrNotAuthenticated);
    }

    // Previously, the status-fetch and the active/inactive enforcement were
    // both inside one try block, and the catch distinguished "real" status
    // exceptions from genuine connectivity failures by string-matching the
    // exception's toString() for 'pending approval'/'suspended'. Any other
    // unexpected failure here — including a missing user_roles row, which
    // would never match either substring — fell through to the same
    // cache-fallback path as an offline device, silently. Splitting the
    // fetch from the enforcement removes the need for that string-matching
    // entirely: enforcement now always runs on a successfully-fetched
    // status, so it can never be accidentally short-circuited by the catch
    // meant for connectivity. This is a fallback only — place_order()'s own
    // server-side status check (supabase_schema_place_order_admin_notify.sql)
    // is the actual authority regardless of what happens here.
    String status;
    bool pendingAck = false;
    String? reason;
    try {
      final row = await _client
          .from('user_roles')
          .select(
            'status, pending_acknowledgement, rejection_reason, '
            'suspension_reason',
          )
          .eq('user_id', userId)
          .single();
      status = row['status'] as String? ?? 'pending';
      pendingAck = row['pending_acknowledgement'] as bool? ?? false;
      reason =
          (row['suspension_reason'] as String?) ??
          (row['rejection_reason'] as String?);
    } catch (e) {
      debugPrint(
        'AuthService.requireActiveMembership: could not reach '
        'user_roles ($e) — falling back to cached status',
      );
      final cached = HiveService.getMemberStatus();
      if (cached != null && cached != 'active') {
        throw Exception(_statusMessage(cached, null));
      }
      if (HiveService.getPendingAcknowledgement()) {
        throw Exception(_statusMessage('active', null));
      }
      return;
    }

    if (status != 'active') {
      throw Exception(_statusMessage(status, reason));
    }
    // An approved member who has not yet tapped "Continue" (Decision D7)
    // does not have farmer write access yet.
    if (pendingAck) {
      throw Exception(_statusMessage('active', null));
    }
  }

  static String _statusMessage(String status, String? reason) {
    final l = currentL10n();
    final r = (reason != null && reason.trim().isNotEmpty)
        ? l.authReasonPrefix(reason.trim())
        : '';
    switch (status) {
      case 'suspended':
        return l.authErrSuspended(r);
      case 'rejected':
        return l.authErrRejected(r);
      case 'draft':
        return l.authErrDraft;
      case 'active':
        // Only reached when pending_acknowledgement is still true.
        return l.authErrPendingAck;
      default: // 'pending'
        return l.authErrPending;
    }
  }

  // ── Application lifecycle wrappers (Issue 5) ─────────────────────────────────

  /// Applicant submits (or resubmits) their membership application:
  /// draft|rejected -> pending. Returns the attempt number just used
  /// (no limit on resubmissions). Throws with a human message if the
  /// status does not allow submitting.
  static Future<int> submitApplication() async {
    final result = await _client.rpc('submit_application');
    final used = (result as num?)?.toInt() ?? 1;
    await HiveService.saveMemberStatus('pending');
    return used;
  }

  /// Updates a pending/disapproved applicant's 5-step application fields
  /// (queues offline via [OfflineActions] when there is no connection).
  static Future<SaveOutcome> updatePendingFarmerApplication({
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
    required bool bylawsAgreed,
    required bool orientationAgreed,
  }) {
    return OfflineActions.run(
      kind: 'farmer_resubmit_application',
      queueWhenOffline: false,
      payload: {
        'farmName': farmName.trim(),
        'street': street.trim(),
        'building': building?.trim(),
        'houseNo': houseNo.trim(),
        'landAreaHectares': landAreaHectares,
        'yearsFarming': yearsFarming,
        'farmOwnershipType': farmOwnershipType.trim(),
        'primaryCrops': primaryCrops,
        if (residencyDoc != null) 'residencyDoc': residencyDoc.toMap(),
        if (farmingDoc != null) 'farmingDoc': farmingDoc.toMap(),
        if (validIdDoc != null) 'validIdDoc': validIdDoc.toMap(),
        'bylawsAgreed': bylawsAgreed,
        'orientationAgreed': orientationAgreed,
      },
      online: () => updatePendingFarmerApplicationOnline(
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
      ),
    );
  }

  static Future<void> updatePendingFarmerApplicationOnline({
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
    required bool bylawsAgreed,
    required bool orientationAgreed,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception(currentL10n().authErrNotAuthenticated);
    }
    String? residencyUrl = residencyDoc?.uploadedUrl;
    if (residencyDoc != null && residencyDoc.bytes != null) {
      residencyUrl = await MembershipDocumentService.uploadDocument(
        client: _client,
        folder: userId,
        docKey: 'residency',
        doc: residencyDoc,
      );
    }
    String? farmingUrl = farmingDoc?.uploadedUrl;
    if (farmingDoc != null && farmingDoc.bytes != null) {
      farmingUrl = await MembershipDocumentService.uploadDocument(
        client: _client,
        folder: userId,
        docKey: 'farming',
        doc: farmingDoc,
      );
    }
    String? validIdUrl = validIdDoc?.uploadedUrl;
    if (validIdDoc != null && validIdDoc.bytes != null) {
      validIdUrl = await MembershipDocumentService.uploadDocument(
        client: _client,
        folder: userId,
        docKey: 'valid_id',
        doc: validIdDoc,
      );
    }
    await _client.rpc(
      'update_pending_farmer_application',
      params: {
        'p_farm_name': farmName.trim(),
        'p_farm_street': street.trim(),
        'p_farm_building':
            (building != null && building.trim().isNotEmpty)
                ? building.trim()
                : null,
        'p_farm_house_no': houseNo.trim(),
        'p_land_area_hectares': landAreaHectares,
        'p_years_farming': yearsFarming,
        'p_farm_ownership_type': farmOwnershipType.trim(),
        'p_primary_crops': primaryCrops,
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
  }

  /// Approved member taps "Continue" — clears the acknowledgement gate so
  /// farmer features unlock (Decision D7).
  static Future<void> acknowledgeMembership() async {
    await _client.rpc('acknowledge_membership');
    await HiveService.savePendingAcknowledgement(false);
    await HiveService.saveMemberStatus('active');
  }

  // ── Internal helpers ──────────────────────────────────────────────────────────

  /// Converts a username or email to the Supabase auth email format.
  /// Real emails (containing @) are passed through unchanged.
  /// Usernames are suffixed with @sagana.local.
  static String toAuthEmail(String identifier) {
    if (identifier.contains('@')) return identifier.toLowerCase();
    return '${identifier.toLowerCase()}@sagana.local';
  }

  /// Resolves whatever was typed (username or email) to the account's
  /// actual current Supabase Auth email — needed because a promoted
  /// contact email breaks the pure username@sagana.local formula for
  /// that one account. Falls back to the algorithmic toAuthEmail() if
  /// the RPC fails for any reason: a transient failure here must
  /// degrade to "promoted-email users temporarily can't log in by
  /// email" rather than blocking login for everyone.
  /// Returns true if [email] is already used by another account.
  static Future<bool> isEmailTaken(
    String email, {
    String? excludeUserId,
  }) async {
    final trimmed = email.trim().toLowerCase();
    if (trimmed.isEmpty) return false;
    try {
      final res = await _client.rpc(
        'check_email_availability',
        params: {
          'p_email': trimmed,
          if (excludeUserId != null) 'p_exclude_user_id': excludeUserId,
        },
      );
      if (res == false) return true;
      if (res == true) return false;
    } catch (_) {}
    try {
      var query = _client
          .from('user_information')
          .select('user_id')
          .ilike('contact_email', trimmed);
      if (excludeUserId != null) {
        query = query.neq('user_id', excludeUserId);
      }
      final rows = await query.limit(1);
      if ((rows as List).isNotEmpty) return true;
    } catch (_) {}
    return false;
  }

  /// Returns true if [phone] is already used by another account.
  static Future<bool> isPhoneTaken(
    String phone, {
    String? excludeUserId,
  }) async {
    final trimmed = phone.trim();
    if (trimmed.isEmpty) return false;
    try {
      final res = await _client.rpc(
        'check_phone_availability',
        params: {
          'p_phone': trimmed,
          if (excludeUserId != null) 'p_exclude_user_id': excludeUserId,
        },
      );
      if (res == false) return true;
      if (res == true) return false;
    } catch (_) {}
    try {
      var query = _client
          .from('user_information')
          .select('user_id')
          .eq('phone_number', trimmed);
      if (excludeUserId != null) {
        query = query.neq('user_id', excludeUserId);
      }
      final rows = await query.limit(1);
      return (rows as List).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static Future<String> _resolveLoginEmail(String identifier) async {
    try {
      final result = await _client.rpc(
        'resolve_login_email',
        params: {'p_identifier': identifier},
      );
      if (result is String && result.isNotEmpty) return result;
    } on PostgrestException catch (e) {
      // Do not fall back to lowercased toAuthEmail() when a username does not
      // match case-sensitively in resolve_login_email.
      if (!identifier.contains('@') &&
          e.message.toLowerCase().contains('account not found')) {
        throw const AuthException('Invalid login credentials');
      }
    } catch (_) {}
    return toAuthEmail(identifier);
  }
}

// ─── Username availability ────────────────────────────────────────────────────

/// Result of [AuthService.checkUsernameAvailability].
/// [invalid] = not 3-30 characters of letters, numbers, dots, underscores or
/// hyphens. [error] = the check could not run (offline, server error); it is
/// not a verdict, and the database still decides at registration.
enum UsernameStatus { available, taken, invalid, error }

/// Result of [AuthService.checkEmailDomain]. [ok] = the domain can receive
/// mail (not proof the mailbox exists or is the person's). [noMailServer] = it
/// cannot. [unknown] = the check could not run.
enum EmailDomainStatus { ok, noMailServer, unknown }
