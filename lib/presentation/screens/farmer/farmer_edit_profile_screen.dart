import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/utils/db_error_utils.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../data/models/farmer_profile_model.dart';
import '../../../data/repositories/farmer_profile_repository.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/auth_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/offline_actions.dart';
import '../../../data/services/profile_state_service.dart';
import '../../widgets/app_dropdown_field.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/change_password_dialog.dart';
import '../../widgets/contact_email_verification.dart';
import '../../../core/utils/contact_email.dart';
import '../../widgets/person_name_fields.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

/// Farmer Edit Profile — name, phone, photo, Change Password.
/// Route: /farmer/profile/edit. Mirrors AdminEditProfileScreen exactly;
/// replaces the bottom-sheet edit form and photo picker that previously
/// lived inline in FarmerProfileScreen/FarmerSettingsScreen.
class FarmerEditProfileScreen extends StatefulWidget {
  const FarmerEditProfileScreen({super.key, this.initialProfile});

  /// Tests: shown instead of loading the profile from the server.
  @visibleForTesting
  final FarmerProfileModel? initialProfile;

  @override
  State<FarmerEditProfileScreen> createState() =>
      _FarmerEditProfileScreenState();
}

class _FarmerEditProfileScreenState extends State<FarmerEditProfileScreen> {
  final _repo = FarmerProfileRepository();
  final _name = PersonNameInput();
  final _nameFormKey = GlobalKey<FormState>();
  final _phoneFormKey = GlobalKey<FormState>();
  final _phoneController = TextEditingController();
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  bool _isCheckingEmail = false;
  bool? _emailAvailable;
  bool _isCheckingPhone = false;
  bool? _phoneAvailable;
  String _originalPhone = '';
  final _emailController = TextEditingController();

  // What the account has on record for the email, so the Verified / Unverified
  // line shows the saved state (a typed-but-unsaved address is always Unverified).
  String? _savedEmail;
  String? _verifiedEmail;
  bool get _emailVerified => ContactEmail.isVerified(
    contactEmail: _savedEmail,
    verifiedEmail: _verifiedEmail,
  );

  bool _isLoading = true;
  bool _isSaving = false;
  bool _isUploadingPhoto = false;
  bool _isOnline = true;
  bool _loadFailed = false;
  String? _photoUrl;
  DateTime? _dateOfBirth;
  String? _gender; // male | female | prefer_not_to_say
  StreamSubscription<bool>? _connectivitySub;

  Map<String, String> _genderOptions(AppLocalizations l10n) => {
    'male': l10n.registerGenderMale,
    'female': l10n.registerGenderFemale,
    'prefer_not_to_say': l10n.registerGenderPreferNotToSay,
  };

  @override
  void initState() {
    super.initState();
    _isOnline = ConnectivityService.instance.isOnline;
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((online) {
          if (mounted) setState(() => _isOnline = online);
        });
    _load();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _name.dispose();
    _emailDebounce?.cancel();
    _phoneDebounce?.cancel();
    _phoneController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _loadFailed = false;
    });
    try {
      final profile =
          widget.initialProfile ??
          await _repo.fetchProfile().timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _name.load(
          fullName: profile?.fullName,
          surnameValue: profile?.surname,
          firstNameValue: profile?.firstName,
          middleInitialValue: profile?.middleInitial,
          suffixValue: profile?.suffix,
        );
        _phoneController.text = profile?.phoneNumber ?? '';
        _originalPhone = profile?.phoneNumber?.trim() ?? '';
        _emailController.text = profile?.contactEmail ?? '';
        _originalEmail = profile?.contactEmail?.trim() ?? '';
        _savedEmail = ContactEmail.effective(
          contactEmail: profile?.contactEmail,
          signInEmail: profile?.email,
        );
        _verifiedEmail = profile?.verifiedContactEmail;
        _photoUrl = profile?.profilePhotoUrl;
        _dateOfBirth = profile?.dateOfBirth;
        _gender = profile?.gender;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _pickPhoto() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 800,
      imageQuality: 80,
    );
    if (picked == null) return;

    setState(() => _isUploadingPhoto = true);
    try {
      final Uint8List bytes = await picked.readAsBytes();
      final ext = picked.name.split('.').last;
      final result = await _repo.updatePhoto(
        imageBytes: bytes,
        fileExtension: ext,
      );
      if (!mounted) return;
      setState(() {
        if (result.url != null) _photoUrl = result.url;
      });
      final l10n = AppLocalizations.of(context);
      if (result.url != null) {
        FarmerProfileStateService.instance.refresh();
        AppEventService.instance.notify();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.profileUpdated)));
      } else if (result.queued) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.savedOnDeviceSyncLater)));
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.photoUploadFailed)));
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).photoUploadFailed)),
      );
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  // A valid email address format (the same rule the database enforces).
  // The email as it was when the screen opened, so the domain check runs only
  // when the person actually changes it.
  String _originalEmail = '';

  // Verify Email saves the address first (same checks as Save), then sends the
  // code. Returns true once the address is stored on the server.
  Future<bool> _saveEmailForVerification() async {
    final l10n = AppLocalizations.of(context);
    void fail(String message) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: AppConstants.errorRed,
        ),
      );
    }

    final email = _emailController.text.trim();
    if (!isValidEmailFormat(email)) {
      fail(l10n.registerInvalidEmail);
      return false;
    }
    if (email.toLowerCase() != _originalEmail.toLowerCase()) {
      final domain = await AuthService.checkEmailDomain(email);
      if (!mounted) return false;
      if (domain == EmailDomainStatus.noMailServer) {
        fail(l10n.registerEmailDomainInvalid);
        return false;
      }
    }
    try {
      final outcome = await _repo.updateBasicInfo(contactEmail: email);
      if (!mounted) return false;
      if (outcome == SaveOutcome.queued) {
        fail(l10n.emailVerifyOffline);
        return false;
      }
      setState(() {
        _originalEmail = email;
        _savedEmail = email.toLowerCase();
      });
      FarmerProfileStateService.instance.refresh();
      return true;
    } catch (e) {
      if (!mounted) return false;
      fail(friendlyErrorMessage(e));
      return false;
    }
  }

  Future<void> _save() async {
    if (_isSaving) return;
    final l10n = AppLocalizations.of(context);
    // Surname and first name are checked on the fields themselves.
    if (!(_nameFormKey.currentState?.validate() ?? false)) return;
    final email = _emailController.text.trim();
    if (email.isNotEmpty && !isValidEmailFormat(email)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.registerInvalidEmail),
          backgroundColor: AppConstants.errorRed,
        ),
      );
      return;
    }
    setState(() => _isSaving = true);
    // Same email check as registration: when the address was changed, its domain
    // must be able to receive mail. The database enforces format and uniqueness.
    if (email.isNotEmpty &&
        email.toLowerCase() != _originalEmail.toLowerCase()) {
      final emailTaken = _emailAvailable == false
          ? true
          : _emailAvailable == true
          ? false
          : await AuthService.isEmailTaken(
              email,
              excludeUserId: AuthService.currentUser?.id,
            );
      if (!mounted) return;
      if (emailTaken) {
        setState(() {
          _emailAvailable = false;
          _isSaving = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.registerEmailTaken),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
      final domain = await AuthService.checkEmailDomain(email);
      if (!mounted) return;
      if (domain == EmailDomainStatus.noMailServer) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.registerEmailDomainInvalid),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
    }
    // The phone box shows its own inline error (registerInvalidPhone).
    if (!(_phoneFormKey.currentState?.validate() ?? true)) {
      setState(() => _isSaving = false);
      return;
    }
    final phoneText = _phoneController.text.trim();
    if (phoneText.isNotEmpty && phoneText != _originalPhone) {
      final phoneTaken = _phoneAvailable == false
          ? true
          : _phoneAvailable == true
          ? false
          : await AuthService.isPhoneTaken(
              phoneText,
              excludeUserId: AuthService.currentUser?.id,
            );
      if (!mounted) return;
      if (phoneTaken) {
        setState(() {
          _phoneAvailable = false;
          _isSaving = false;
        });
        _phoneFormKey.currentState?.validate();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.registerPhoneTaken),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
    }
    if (_dateOfBirth != null) {
      final now = DateTime.now();
      final eighteenth = DateTime(
        _dateOfBirth!.year + 18,
        _dateOfBirth!.month,
        _dateOfBirth!.day,
      );
      if (eighteenth.isAfter(now)) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.pendingAgeError),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
    }
    try {
      final trimmedEmail = _emailController.text.trim();
      final emailChanged =
          trimmedEmail.isNotEmpty &&
          trimmedEmail.toLowerCase() != _originalEmail.toLowerCase();
      final outcome = await _repo.updateBasicInfo(
        name: _name.parts,
        phoneNumber: _phoneController.text.trim(),
        contactEmail: emailChanged ? trimmedEmail : null,
        dateOfBirth: _dateOfBirth,
        gender: _gender,
      );
      FarmerProfileStateService.instance.refresh();
      AppEventService.instance.notify();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            outcome == SaveOutcome.queued
                ? l10n.savedOnDeviceSyncLater
                : l10n.profileUpdated,
          ),
          backgroundColor: AppConstants.midGreen,
        ),
      );
      context.pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyErrorMessage(e)),
          backgroundColor: AppConstants.errorRed,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final sagana = context.saganaColors;
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,
      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.editProfile,
            onBack: () => context.pop(),
            trailing: TextButton(
              onPressed: _isSaving ? null : _save,
              child: Text(
                l10n.save,
                style: GoogleFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ),
          if (!_isOnline) OfflineStatusCard(message: l10n.offlineSaveNotice),
          Expanded(
            child: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SkeletonList(),
                  )
                : _loadFailed
                ? _EditProfileLoadError(onRetry: _load, isOnline: _isOnline)
                : ListView(
                    padding: const EdgeInsets.fromLTRB(
                      AppConstants.spacingSafeH,
                      16,
                      AppConstants.spacingSafeH,
                      40,
                    ),
                    children: [
                      Center(
                        child: Stack(
                          children: [
                            ProfileAvatar(
                              photoUrl: _photoUrl,
                              displayName: _name.displayName(
                                l10n.defaultFarmerName,
                              ),
                              radius: 56,
                            ),
                            if (_isUploadingPhoto)
                              Positioned.fill(
                                child: Container(
                                  decoration: const BoxDecoration(
                                    color: Colors.black38,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Center(
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                      strokeWidth: 2,
                                    ),
                                  ),
                                ),
                              )
                            else
                              Positioned(
                                bottom: 0,
                                right: 0,
                                child: GestureDetector(
                                  onTap: _pickPhoto,
                                  child: Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: const BoxDecoration(
                                      color: AppConstants.primaryGreen,
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.edit_rounded,
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Center(
                        child: TextButton(
                          onPressed: _isUploadingPhoto ? null : _pickPhoto,
                          child: Text(
                            l10n.changePhoto,
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      SectionLabel(label: l10n.sectionPersonalInformation),
                      const SizedBox(height: 8),
                      Form(
                        key: _nameFormKey,
                        child: PersonNameFields(
                          style: PersonNameFieldsStyle.profile,
                          surnameController: _name.surname,
                          firstNameController: _name.firstName,
                          middleInitialController: _name.middleInitial,
                          suffix: _name.suffix,
                          onSuffixChanged: (v) =>
                              setState(() => _name.suffix = v),
                          allowAllBlank: _name.legacyFullName != null,
                          legacyFullName: _name.legacyFullName,
                        ),
                      ),
                      const SizedBox(height: 16),
                      AppTextField(
                        controller: _emailController,
                        label: l10n.emailAddress,
                        prefixIcon: Icons.email_outlined,
                        keyboardType: TextInputType.emailAddress,
                        errorText: _emailAvailable == false ? l10n.registerEmailTaken : null,
                        suffixIcon: _isCheckingEmail
                            ? Padding(
                                padding: const EdgeInsets.all(14),
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                              )
                            : _emailAvailable == null
                            ? null
                            : Icon(
                                _emailAvailable!
                                    ? Icons.check_circle_rounded
                                    : Icons.cancel_rounded,
                                color: _emailAvailable!
                                    ? AppConstants.successGreen
                                    : AppConstants.errorRed,
                              ),
                        validator: (_) => _emailAvailable == false
                            ? l10n.registerEmailTaken
                            : null,
                        onChanged: (v) {
                          _emailDebounce?.cancel();
                          final t = v.trim();
                          if (t.isEmpty ||
                              !isValidEmailFormat(t) ||
                              t.toLowerCase() == _originalEmail.toLowerCase()) {
                            setState(() {
                              _isCheckingEmail = false;
                              _emailAvailable = null;
                            });
                            return;
                          }
                          setState(() {
                            _isCheckingEmail = true;
                            _emailAvailable = null;
                          });
                          _emailDebounce = Timer(
                            const Duration(milliseconds: 700),
                            () async {
                              try {
                                final taken = await AuthService.isEmailTaken(
                                  t,
                                  excludeUserId: AuthService.currentUser?.id,
                                );
                                if (!mounted ||
                                    _emailController.text.trim() != t) {
                                  return;
                                }
                                setState(() {
                                  _isCheckingEmail = false;
                                  _emailAvailable = !taken;
                                });
                              } catch (_) {
                                if (!mounted) return;
                                setState(() {
                                  _isCheckingEmail = false;
                                  _emailAvailable = null;
                                });
                              }
                            },
                          );
                        },
                      ),
                      ContactEmailVerification(
                        emailController: _emailController,
                        savedEmail: _savedEmail,
                        verified: _emailVerified,
                        isOnline: _isOnline,
                        saveEmail: _saveEmailForVerification,
                        onSignInEmailChanged: () =>
                            announceEmailSignInEnabled(context, _savedEmail),
                        onVerified: () {
                          setState(() => _verifiedEmail = _savedEmail);
                          FarmerProfileStateService.instance.refresh();
                        },
                      ),
                      const SizedBox(height: 16),
                      Form(
                        key: _phoneFormKey,
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        child: AppTextField(
                          controller: _phoneController,
                          label: l10n.phoneNumber,
                          prefixIcon: Icons.phone_outlined,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(11),
                          ],
                          errorText: _phoneAvailable == false ? l10n.registerPhoneTaken : null,
                          suffixIcon: _isCheckingPhone
                              ? Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                )
                              : _phoneAvailable == null
                              ? null
                              : Icon(
                                  _phoneAvailable!
                                      ? Icons.check_circle_rounded
                                      : Icons.cancel_rounded,
                                  color: _phoneAvailable!
                                      ? AppConstants.successGreen
                                      : AppConstants.errorRed,
                                ),
                          onChanged: (v) {
                            _phoneDebounce?.cancel();
                            final t = v.trim();
                            if (t.length != 11 ||
                                !t.startsWith('09') ||
                                t == _originalPhone) {
                              setState(() {
                                _isCheckingPhone = false;
                                _phoneAvailable = null;
                              });
                              return;
                            }
                            setState(() {
                              _isCheckingPhone = true;
                              _phoneAvailable = null;
                            });
                            _phoneDebounce = Timer(
                              const Duration(milliseconds: 700),
                              () async {
                                try {
                                  final taken = await AuthService.isPhoneTaken(
                                    t,
                                    excludeUserId: AuthService.currentUser?.id,
                                  );
                                  if (!mounted ||
                                      _phoneController.text.trim() != t) {
                                    return;
                                  }
                                  setState(() {
                                    _isCheckingPhone = false;
                                    _phoneAvailable = !taken;
                                  });
                                  _phoneFormKey.currentState?.validate();
                                } catch (_) {
                                  if (!mounted) return;
                                  setState(() {
                                    _isCheckingPhone = false;
                                    _phoneAvailable = null;
                                  });
                                }
                              },
                            );
                          },
                          validator: (v) {
                            final t = v?.trim() ?? '';
                            if (t.isEmpty) return null;
                            if (t.length != 11 || !t.startsWith('09')) {
                              return l10n.registerInvalidPhone;
                            }
                            if (_phoneAvailable == false) {
                              return l10n.registerPhoneTaken;
                            }
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _FarmerLabeledDateField(
                              label: l10n.addMemberDobLabel,
                              hintText: l10n.addMemberSelectHint,
                              valueText: _dateOfBirth == null
                                  ? ''
                                  : '${_dateOfBirth!.year}-${_dateOfBirth!.month.toString().padLeft(2, '0')}-${_dateOfBirth!.day.toString().padLeft(2, '0')}',
                              onTap: () async {
                                final picked = await AppUtils.pickDateOfBirth(
                                  context,
                                  initialDate: _dateOfBirth,
                                );
                                if (picked == null) return;
                                if (!AppUtils.isAtLeast18(picked)) {
                                  if (!context.mounted) return;
                                  await AppUtils.showUnder18Dialog(context);
                                  return;
                                }
                                setState(() => _dateOfBirth = picked);
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: AppDropdownField<String>(
                              value: _gender,
                              hintText: l10n.addMemberSelectHint,
                              labelText: l10n.addMemberGenderLabel,
                              items: _genderOptions(l10n).keys.toList(),
                              itemLabel: (key) => _genderOptions(l10n)[key]!,
                              onChanged: (v) => setState(() => _gender = v),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      SectionLabel(label: l10n.sectionSecurity),
                      const SizedBox(height: 8),
                      SettingsCard(
                        children: [
                          SettingsRow(
                            icon: Icons.lock_reset_rounded,
                            iconColor: Theme.of(context).colorScheme.primary,
                            title: l10n.changePassword,
                            subtitle: l10n.updatePasswordSubtitle,
                            onTap: () {
                              if (!_isOnline) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      l10n.offlinePasswordNeedsInternet,
                                    ),
                                  ),
                                );
                                return;
                              }
                              AppDialog.show<void>(
                                context: context,
                                child: ChangePasswordDialog(
                                  onSuccess: _repo.logPasswordChanged,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Edit Profile Load Error — shown when fetchProfile() fails or times out.
// Message/icon distinguish "you're offline" from a genuine load failure,
// matching FarmerProfileScreen's _ProfileLoadError pattern.
// ─────────────────────────────────────────────────────────────────────────────

class _EditProfileLoadError extends StatelessWidget {
  final VoidCallback onRetry;
  final bool isOnline;
  const _EditProfileLoadError({required this.onRetry, required this.isOnline});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isOnline ? Icons.error_outline_rounded : Icons.wifi_off_rounded,
              size: 40,
              color: Theme.of(
                context,
              ).colorScheme.outline.withValues(alpha: 0.60),
            ),
            const SizedBox(height: 12),
            Text(
              isOnline ? l10n.couldNotLoadProfile : l10n.youAreOffline,
              style: GoogleFonts.poppins(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            if (!isOnline) ...[
              const SizedBox(height: 4),
              Text(
                l10n.profileWillLoadWhenOnline,
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextButton(
              onPressed: onRetry,
              child: Text(
                l10n.retry,
                style: GoogleFonts.poppins(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Labeled date field — mirrors AdminEditProfileScreen's private
// _LabeledDateField (Dart privates aren't shared across files) so DOB/Gender
// align identically across roles: a one-line label capped with maxLines/
// ellipsis so a longer translated label never wraps and misaligns this
// field's height against its sibling Gender dropdown.
// ─────────────────────────────────────────────────────────────────────────────

class _FarmerLabeledDateField extends StatelessWidget {
  final String label;
  final String hintText;
  final String valueText;
  final VoidCallback onTap;

  const _FarmerLabeledDateField({
    required this.label,
    required this.hintText,
    required this.valueText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasValue = valueText.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.inter(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        GestureDetector(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: cs.outline.withValues(alpha: 0.4)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(Icons.cake_outlined, size: 18, color: cs.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasValue ? valueText : hintText,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: GoogleFonts.inter(
                      fontSize: 14,
                      color: hasValue
                          ? cs.onSurface
                          : cs.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
