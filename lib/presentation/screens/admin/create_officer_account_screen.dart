import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../core/utils/temp_password.dart';
import '../../../data/repositories/account_management_repository.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/auth_service.dart';
import '../../widgets/account_form_widgets.dart';
import '../../widgets/officer_approval_notice.dart';
import '../../widgets/person_name_fields.dart';
import '../../../data/services/staff_permission_service.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/staff_access_matrix.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/username_availability_field.dart';

/// Members → Add Officer Account (Manager, or an Officer who manages Members).
///
/// The creator enters the Officer's details directly. There is no registry
/// lookup: the full name is ordinary text, and the username must be unique
/// across all SAGANA accounts (checked live, enforced by the database). The
/// Officer ID (OFF-YYYY-NNN) is issued by the database when the account is
/// created. Every Officer can open every module; the Module Access section
/// sets which modules this Officer can also manage (the rest are View Only).
/// An Officer creator can only grant Manage on modules they manage themselves.
class CreateOfficerAccountScreen extends StatefulWidget {
  const CreateOfficerAccountScreen({super.key});

  @override
  State<CreateOfficerAccountScreen> createState() =>
      _CreateOfficerAccountScreenState();
}

class _CreateOfficerAccountScreenState
    extends State<CreateOfficerAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _surnameCtrl = TextEditingController();
  final _firstNameCtrl = TextEditingController();
  final _middleInitialCtrl = TextEditingController();
  String? _suffix; // Jr., Sr., II, III, IV or V; null = none
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  bool _isCheckingEmail = false;
  bool? _emailAvailable;
  bool _isCheckingPhone = false;
  bool? _phoneAvailable;
  final _repo = AccountManagementRepository();

  // Module Access: every module starts at Manage; the Manager lowers any module
  // to View Only when creating the Officer (or later, from Edit Access).
  final Map<StaffModule, StaffAccess> _access = {
    for (final m in StaffModule.values) m: StaffAccess.manage,
  };

  bool _isSaving = false;
  bool _isOnline = true;
  StreamSubscription<bool>? _connectivitySub;
  bool _obscurePassword = true;
  DateTime? _dateOfBirth;
  String? _gender;

  // Username availability, reported by UsernameAvailabilityField.
  UsernameStatus? _usernameStatus;
  bool _usernameChecking = false;

  Map<String, String> _genderOptions(AppLocalizations l10n) => {
    'male': l10n.registerGenderMale,
    'female': l10n.registerGenderFemale,
    'prefer_not_to_say': l10n.registerGenderPreferNotToSay,
  };

  // Temporary password — either auto-generated (AUTO button, from the secure
  // random source) or typed by the Manager, matching Create Farmer Account.
  void _generatePassword() {
    setState(() {
      _passwordCtrl.text = generateAccountPassword();
      _obscurePassword = false;
    });
  }

  @override
  void initState() {
    super.initState();
    AppTheme.applySystemOverlay(context);
    _isOnline = ConnectivityService.instance.isOnline;
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((v) {
          if (mounted) setState(() => _isOnline = v);
        });
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _surnameCtrl.dispose();
    _firstNameCtrl.dispose();
    _middleInitialCtrl.dispose();
    _emailDebounce?.cancel();
    _phoneDebounce?.cancel();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    // The username must be confirmed free. A check that could not run
    // (UsernameStatus.error) is not a verdict: the database decides.
    if (_usernameChecking || _usernameStatus == null) {
      _toast(l10n.registerCheckingUsername);
      return;
    }
    if (_usernameStatus == UsernameStatus.taken) {
      _toast(l10n.registerUsernameTaken);
      return;
    }
    // An Officer's new account goes to the Manager for approval first.
    if (!await confirmOfficerSubmission(context)) return;
    if (!mounted) return;
    setState(() => _isSaving = true);
    try {
      await _repo.createOfficerAccount(
        username: normalizeUsername(_usernameCtrl.text),
        password: _passwordCtrl.text,
        surname: _surnameCtrl.text,
        firstName: _firstNameCtrl.text,
        middleInitial: _middleInitialCtrl.text,
        suffix: _suffix,
        email: _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
        phoneNumber: _phoneCtrl.text.trim().isEmpty
            ? null
            : _phoneCtrl.text.trim(),
        access: _access,
        dateOfBirth: _dateOfBirth,
        gender: _gender,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accountCreatedMessage(l10n, l10n.createOfficerCreated),
            style: GoogleFonts.inter(fontSize: 13),
          ),
          backgroundColor: AppConstants.midGreen,
        ),
      );
      context.pop(true);
    } catch (e) {
      final message = e.toString().replaceFirst('Exception: ', '');
      if (!mounted) return;
      _toast(message);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.inter(fontSize: 13)),
        backgroundColor: AppConstants.charcoal,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sagana = context.saganaColors;
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,

      body: Column(
        children: [
          SubPageTopBar(
            title: l10n.createOfficerTitle,
            onBack: () => context.pop(),
          ),
          Expanded(
            child: SafeArea(
              child: Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    // ── Manager notice ──────────────────────────────────────
                    ManagerNoticeCard(
                      title: l10n.addMemberAdminNoticeTitle,
                      body: l10n.createOfficerNotice,
                    ),
                    const SizedBox(height: 20),

                    // ── Account Credentials ─────────────────────────────────
                    AccountFormSection(
                      icon: Icons.lock_person_rounded,
                      title: l10n.addMemberSectionCredentials,
                      cs: cs,
                      sagana: sagana,
                      children: [
                        AccountFieldLabel(
                          label: l10n.createOfficerUsernameLabel,
                          cs: cs,
                        ),
                        UsernameAvailabilityField(
                          controller: _usernameCtrl,
                          decorationBuilder: (suffix) => InputDecoration(
                            hintText: l10n.registerUsernameHint,
                            suffixIcon: suffix,
                          ),
                          onStatusChanged: (status, checking) {
                            if (!mounted) return;
                            setState(() {
                              _usernameStatus = status;
                              _usernameChecking = checking;
                            });
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 4, left: 4),
                          child: Text(
                            l10n.createOfficerUsernameHelp,
                            style: GoogleFonts.inter(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        AccountFieldLabel(
                          label: l10n.createOfficerPasswordLabel,
                          cs: cs,
                        ),
                        TemporaryPasswordField(
                          controller: _passwordCtrl,
                          obscure: _obscurePassword,
                          onToggleObscure: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                          onGenerate: _generatePassword,
                          requiredMessage: l10n.addMemberPasswordRequired,
                          tooShortMessage: l10n.passwordRequirements,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // ── Personal Information ────────────────────────────────
                    AccountFormSection(
                      icon: Icons.person_rounded,
                      title: l10n.addMemberSectionPersonal,
                      cs: cs,
                      sagana: sagana,
                      children: [
                        PersonNameFields(
                          style: PersonNameFieldsStyle.form,
                          surnameController: _surnameCtrl,
                          firstNameController: _firstNameCtrl,
                          middleInitialController: _middleInitialCtrl,
                          suffix: _suffix,
                          onSuffixChanged: (v) => setState(() => _suffix = v),
                        ),
                        const SizedBox(height: 14),
                        // Email above Phone (every account form).
                        AccountFieldLabel(
                          label: l10n.createOfficerEmailLabel,
                          cs: cs,
                        ),
                        TextFormField(
                          controller: _emailCtrl,
                          keyboardType: TextInputType.emailAddress,
                          autocorrect: false,
                          onChanged: (v) {
                            _emailDebounce?.cancel();
                            final t = v.trim();
                            if (t.isEmpty || !isValidEmailFormat(t)) {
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
                                  );
                                  if (!mounted ||
                                      _emailCtrl.text.trim() != t) {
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
                          decoration: InputDecoration(
                            hintText: AppLocalizations.of(
                              context,
                            ).mlkBuyerEmailHint,
                            errorText: _emailAvailable == false
                                ? l10n.registerEmailTaken
                                : null,
                            suffixIcon: _isCheckingEmail
                                ? Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: cs.primary,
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
                          ),
                          validator: (v) {
                            final t = v?.trim() ?? '';
                            if (t.isEmpty) return null;
                            if (!isValidEmailFormat(t)) {
                              return l10n.addMemberEmailInvalid;
                            }
                            if (_emailAvailable == false) {
                              return l10n.registerEmailTaken;
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 14),
                        AccountFieldLabel(
                          label: l10n.createOfficerPhoneLabel,
                          cs: cs,
                        ),
                        TextFormField(
                          controller: _phoneCtrl,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(11),
                          ],
                          onChanged: (v) {
                            _phoneDebounce?.cancel();
                            final t = v.trim();
                            if (t.length != 11 || !t.startsWith('09')) {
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
                                  );
                                  if (!mounted ||
                                      _phoneCtrl.text.trim() != t) {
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
                          decoration: InputDecoration(
                            hintText: '09XXXXXXXXX',
                            errorText: _phoneAvailable == false
                                ? l10n.registerPhoneTaken
                                : null,
                            suffixIcon: _isCheckingPhone
                                ? Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: cs.primary,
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
                          ),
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
                        const SizedBox(height: 14),
                        // Date of birth and gender are required, as on Create Farmer.
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AccountFieldLabel(
                                    label: '${l10n.addMemberDobLabel} *',
                                    cs: cs,
                                  ),
                                  AccountDateOfBirthField(
                                    value: _dateOfBirth,
                                    onChanged: (d) =>
                                        setState(() => _dateOfBirth = d),
                                    hint: l10n.addMemberSelectHint,
                                    requiredMessage: l10n.addMemberDobRequired,
                                    underAgeMessage:
                                        l10n.addMemberAgeRequirement,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AccountFieldLabel(
                                    label: '${l10n.addMemberGenderLabel} *',
                                    cs: cs,
                                  ),
                                  AccountGenderField(
                                    value: _gender,
                                    options: _genderOptions(l10n),
                                    onChanged: (v) =>
                                        setState(() => _gender = v),
                                    hint: l10n.addMemberSelectHint,
                                    requiredMessage:
                                        l10n.addMemberGenderRequired,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // ── Module Access ───────────────────────────────────────
                    AccountFormSection(
                      icon: Icons.admin_panel_settings_rounded,
                      title: l10n.staffAccessSectionTitle,
                      cs: cs,
                      sagana: sagana,
                      children: [
                        Text(
                          l10n.staffAccessSectionHint,
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            height: 1.4,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 12),
                        StaffAccessMatrix(
                          value: _access,
                          enabled: !_isSaving,
                          onChanged: (module, access) =>
                              setState(() => _access[module] = access),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: PrimaryButton(
            label: !_isOnline
                ? l10n.addMemberOffline
                : (_isSaving
                      ? l10n.createOfficerCreating
                      : l10n.createOfficerCreateButton),
            isLoading: _isSaving,
            onPressed: (!_isOnline || _isSaving) ? null : _submit,
            icon: Icons.person_add_alt_1_rounded,
          ),
        ),
      ),
    );
  }
}
