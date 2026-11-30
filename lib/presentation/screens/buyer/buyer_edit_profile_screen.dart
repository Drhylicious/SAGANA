import 'dart:async';

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/utils/db_error_utils.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../data/models/buyer_profile_model.dart';
import '../../../data/repositories/buyer_profile_repository.dart';
import '../../../data/services/profile_photo_service.dart';
import '../../widgets/app_dialog.dart';
import '../../widgets/app_dropdown_field.dart';
import '../../widgets/change_password_dialog.dart';
import '../../widgets/contact_email_verification.dart';
import '../../../core/utils/contact_email.dart';
import '../../widgets/person_name_fields.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/shared_widgets.dart';
import '../../../data/services/app_event_service.dart';
import '../../../data/services/auth_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

class BuyerEditProfileScreen extends StatefulWidget {
  const BuyerEditProfileScreen({super.key, this.initialProfile});

  /// Tests: shown instead of loading the profile from the server.
  @visibleForTesting
  final BuyerProfileModel? initialProfile;

  @override
  State<BuyerEditProfileScreen> createState() => _BuyerEditProfileScreenState();
}

class _BuyerEditProfileScreenState extends State<BuyerEditProfileScreen> {
  final _repository = BuyerProfileRepository();
  final _name = PersonNameInput();
  final _nameFormKey = GlobalKey<FormState>();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  bool _isCheckingEmail = false;
  bool? _emailAvailable;
  bool _isCheckingPhone = false;
  bool? _phoneAvailable;
  String _originalPhone = '';

  // What the account has on record for the email, so the Verified / Unverified
  // line shows the saved state (a typed-but-unsaved address is always Unverified).
  String? _savedEmail;
  String? _verifiedEmail;
  bool get _emailVerified => ContactEmail.isVerified(
    contactEmail: _savedEmail,
    verifiedEmail: _verifiedEmail,
  );

  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  bool _isSaving = false;
  bool _isUploadingPhoto = false;
  String? _photoUrl;
  DateTime? _dateOfBirth;
  String? _gender; // male | female | prefer_not_to_say
  StreamSubscription<bool>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged.listen((v) {
      if (mounted) setState(() => _isOnline = v);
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
    final profile = widget.initialProfile ?? await _repository.fetchProfile();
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
      _photoUrl = profile?.profilePhotoUrl;
      _emailController.text = profile?.contactEmail ?? '';
      _originalEmail = profile?.contactEmail?.trim() ?? '';
      _savedEmail = ContactEmail.effective(
        contactEmail: profile?.contactEmail,
        signInEmail: profile?.email,
      );
      _verifiedEmail = profile?.verifiedContactEmail;
      _dateOfBirth = profile?.dateOfBirth;
      _gender = profile?.gender;
      _isLoading = false;
    });
  }

  Future<void> _pickPhoto() async {
    final l10n = AppLocalizations.of(context);
    if (!_isOnline) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.offlineBuyerBody),
          backgroundColor: AppConstants.errorRed,
        ),
      );
      return;
    }
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 800,
      imageQuality: 85,
    );
    if (picked == null) return;

    setState(() => _isUploadingPhoto = true);
    final bytes = await picked.readAsBytes();
    final extension = picked.name.split('.').last;
    final url = await uploadProfilePhoto(
      client: Supabase.instance.client,
      userId: Supabase.instance.client.auth.currentUser!.id,
      imageBytes: bytes,
      fileExtension: extension,
    );
    if (!mounted) return;
    setState(() {
      _isUploadingPhoto = false;
      if (url != null) _photoUrl = url;
    });
    if (url == null && mounted) {
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.photoUploadFailed),
          backgroundColor: AppConstants.errorRed,
        ),
      );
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
      // Only the email: no other field is touched.
      await _repository.updateProfile(contactEmail: email);
      if (!mounted) return false;
      AppEventService.instance.notify();
      setState(() {
        _originalEmail = email;
        _savedEmail = email.toLowerCase();
      });
      return true;
    } catch (e) {
      if (!mounted) return false;
      fail(friendlyErrorMessage(e));
      return false;
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    if (!_isOnline) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.offlineBuyerBody),
          backgroundColor: AppConstants.errorRed,
        ),
      );
      return;
    }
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
        setState(() => _emailAvailable = false);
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.registerEmailDomainInvalid),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
    }
    final phoneText = _phoneController.text.trim();
    if (phoneText.isNotEmpty && normalizePhilippineMobile(phoneText) == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.registerInvalidPhone),
          backgroundColor: AppConstants.errorRed,
        ),
      );
      return;
    }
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
        setState(() => _phoneAvailable = false);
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.pendingAgeError),
            backgroundColor: AppConstants.errorRed,
          ),
        );
        return;
      }
    }

    setState(() => _isSaving = true);
    try {
      await _repository.updateProfile(
        name: _name.parts,
        phoneNumber: _phoneController.text,
        photoUrl: _photoUrl,
        contactEmail: _emailController.text.trim(),
        dateOfBirth: _dateOfBirth,
        gender: _gender,
      );
      if (!mounted) return;
      AppEventService.instance.notify();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.profileUpdated),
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
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;

    return Scaffold(
      backgroundColor: sagana.scaffoldBackground,

      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.editProfile,
            onBack: () => Navigator.of(context).pop(),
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
          CachedDataNotice(
            screen: 'buyer_profile_info',
            otherScreens: const ['buyer_profile_row'],
            isOnline: _isOnline,
            offlineMessage: l10n.offlineBuyerBody,
          ),
          Expanded(
            child: _isLoading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SkeletonList(),
                  )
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
                                l10n.buyerDefaultName,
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
                      SectionLabel(label: l10n.personalInformation),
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
                        },
                      ),
                      const SizedBox(height: 16),
                      AppTextField(
                        controller: _phoneController,
                        label: l10n.phoneNumber,
                        hint: '09XXXXXXXXX',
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
                      const SizedBox(height: 16),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _BuyerLabeledDateField(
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
                              items: const [
                                'male',
                                'female',
                                'prefer_not_to_say',
                              ],
                              itemLabel: (key) => buyerGenderLabel(l10n, key)!,
                              onChanged: (v) => setState(() => _gender = v),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      SectionLabel(label: l10n.sectionSecurity),
                      const SizedBox(height: 8),
                      Material(
                        color: context.saganaColors.cardBackground,
                        borderRadius: BorderRadius.circular(
                          AppConstants.radiusLg,
                        ),
                        elevation: 0,
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusLg,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.04),
                                blurRadius: 10,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              AppConstants.radiusLg,
                            ),
                            onTap: () => AppDialog.show<void>(
                              context: context,
                              child: ChangePasswordDialog(
                                onSuccess: _repository.logPasswordChanged,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: AppConstants.primaryGreen
                                          .withValues(alpha: 0.1),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.lock_reset_rounded,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          l10n.changePassword,
                                          style: GoogleFonts.poppins(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          l10n.updatePasswordSubtitle,
                                          style: GoogleFonts.inter(
                                            fontSize: 11,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    color: Theme.of(context).colorScheme.outline
                                        .withValues(alpha: 0.5),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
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
// Labeled date field — mirrors AdminEditProfileScreen's private
// _LabeledDateField (Dart privates aren't shared across files) so DOB/Gender
// align identically across roles: a one-line label capped with maxLines/
// ellipsis so a longer translated label never wraps and misaligns this
// field's height against its sibling Gender dropdown.
// ─────────────────────────────────────────────────────────────────────────────

class _BuyerLabeledDateField extends StatelessWidget {
  final String label;
  final String hintText;
  final String valueText;
  final VoidCallback onTap;

  const _BuyerLabeledDateField({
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
