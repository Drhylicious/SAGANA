import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../data/services/auth_service.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/constants/farmer_registration_address.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../core/utils/person_name.dart';
import '../../../core/utils/temp_password.dart';
import '../../../data/repositories/add_member_repository.dart';
import '../../../data/services/auth_service.dart' show UsernameStatus;
import '../../../data/services/hive_service.dart';
import '../../../data/services/membership_document_service.dart';
import '../../../data/services/offline_actions.dart';
import '../../widgets/account_created_dialog.dart';
import '../../widgets/account_form_widgets.dart';
import '../../widgets/farmer_application_steps.dart';
import '../../widgets/officer_approval_notice.dart';
import '../../widgets/person_name_fields.dart';
import '../../widgets/shared_widgets.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/username_availability_field.dart';

// Gender labels are shared with the Register screen's translations
// (registerGenderMale/Female/PreferNotToSay) rather than duplicated here.
Map<String, String> _kGenderOptions(AppLocalizations l10n) => {
  'male': l10n.registerGenderMale,
  'female': l10n.registerGenderFemale,
  'prefer_not_to_say': l10n.registerGenderPreferNotToSay,
};

/// Create Farmer Account (Manager and Officer). The same three steps as the
/// Register screen: Personal Information, Address Information, Summary. The
/// cooperative membership and initial crops are not asked here: every account
/// gets the database defaults, and contributions are added later from Farmer
/// Details.
class AddNewMemberScreen extends StatefulWidget {
  const AddNewMemberScreen({super.key});

  @override
  State<AddNewMemberScreen> createState() => _AddNewMemberScreenState();
}

class _AddNewMemberScreenState extends State<AddNewMemberScreen> {
  static const _stepCount = 5;

  final _repo = AddMemberRepository();
  final _formKey = GlobalKey<FormState>();

  // ── Controllers ────────────────────────────────────────────────────────────
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _surnameCtrl = TextEditingController();
  final _firstNameCtrl = TextEditingController();
  final _middleInitialCtrl = TextEditingController();
  String? _suffix; // Jr., Sr., II, III, IV or V; null = none
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  bool _isCheckingEmail = false;
  bool? _emailAvailable;
  bool _isCheckingPhone = false;
  bool? _phoneAvailable;
  final _farmNameCtrl = TextEditingController();
  final _streetCtrl = TextEditingController();
  final _buildingCtrl = TextEditingController();
  final _houseNoCtrl = TextEditingController();
  final _landAreaCtrl = TextEditingController();
  final _yearsFarmingCtrl = TextEditingController();

  // ── Form state ─────────────────────────────────────────────────────────────
  int _step = 0; // 0 Personal, 1 Farm, 2 Documents, 3 Agreement, 4 Summary
  DateTime? _dateOfBirth;
  String? _gender; // key of _kGenderOptions
  String? _ownershipType;
  List<String> _ownershipOptions = const ['Owned', 'Leased', 'Communal'];
  List<String> _availableCrops = const [];
  final List<String> _selectedCrops = [];
  MembershipDocumentPick? _residencyDoc;
  MembershipDocumentPick? _farmingDoc;
  MembershipDocumentPick? _validIdDoc;
  bool _agreedBylaws = false;
  bool _agreedOrientation = false;
  bool _agreedCapitalFee = false;
  double _monthlyContributionAmount = 100.0;
  bool _obscurePassword = true;
  String? _error;

  // Username availability, reported by UsernameAvailabilityField.
  UsernameStatus? _usernameStatus;
  bool _usernameChecking = false;

  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    AppTheme.applySystemOverlay(context);
    _loadLookups();
  }

  Future<void> _loadLookups() async {
    final results = await Future.wait([
      FarmerApplicationLookups.fetchOwnershipTypes(),
      FarmerApplicationLookups.fetchAvailableCrops(),
      FarmerApplicationLookups.fetchMonthlyContributionAmount(),
    ]);
    if (!mounted) return;
    setState(() {
      _ownershipOptions = results[0] as List<String>;
      _availableCrops = results[1] as List<String>;
      _monthlyContributionAmount = results[2] as double;
    });
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _surnameCtrl.dispose();
    _firstNameCtrl.dispose();
    _middleInitialCtrl.dispose();
    _emailDebounce?.cancel();
    _phoneDebounce?.cancel();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _farmNameCtrl.dispose();
    _streetCtrl.dispose();
    _buildingCtrl.dispose();
    _houseNoCtrl.dispose();
    _landAreaCtrl.dispose();
    _yearsFarmingCtrl.dispose();
    super.dispose();
  }

  // ── Password generation ─────────────────────────────────────────────────────

  void _generatePassword() {
    setState(() {
      _passwordCtrl.text = generateAccountPassword();
      _obscurePassword = false;
    });
  }

  // ── Steps ──────────────────────────────────────────────────────────────────

  /// First error on the Personal Information step, or null when it passes.
  String? _personalStepError(AppLocalizations l10n) {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return l10n.registerFixHighlightedFields;
    }
    final dob = _dateOfBirth;
    if (dob == null || _gender == null) {
      return l10n.registerFixHighlightedFields;
    }
    if (!AppUtils.isAtLeast18(dob)) return l10n.addMemberAgeRequirement;
    // The username must be confirmed free. A check that could not run
    // (UsernameStatus.error) is not a verdict: the database decides.
    if (_usernameChecking || _usernameStatus == null) {
      return l10n.registerCheckingUsername;
    }
    if (_usernameStatus == UsernameStatus.taken) {
      return l10n.registerUsernameTaken;
    }
    return null;
  }

  bool get _isFarmComplete {
    final area = double.tryParse(_landAreaCtrl.text.trim());
    final years = int.tryParse(_yearsFarmingCtrl.text.trim());
    return _farmNameCtrl.text.trim().isNotEmpty &&
        _streetCtrl.text.trim().isNotEmpty &&
        _houseNoCtrl.text.trim().isNotEmpty &&
        area != null &&
        area > 0 &&
        years != null &&
        years >= 0 &&
        (_ownershipType?.trim().isNotEmpty ?? false);
  }

  bool get _areDocumentsComplete =>
      _residencyDoc != null && _farmingDoc != null && _validIdDoc != null;

  bool get _isAgreementComplete =>
      _agreedBylaws && _agreedOrientation && _agreedCapitalFee;

  Future<void> _pickDoc(ValueChanged<MembershipDocumentPick> onPicked) async {
    final l10n = AppLocalizations.of(context);
    try {
      final doc = await MembershipDocumentService.pickDocument(l10n);
      if (doc != null && mounted) {
        setState(() {
          onPicked(doc);
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  void _onNext() {
    final l10n = AppLocalizations.of(context);
    if (_step == 0) {
      final error = _personalStepError(l10n);
      setState(() => _error = error);
      if (error == null) setState(() => _step = 1);
      return;
    }
    if (_step == 1) {
      if (!(_formKey.currentState?.validate() ?? false) || !_isFarmComplete) {
        setState(() => _error = l10n.registerFixHighlightedFields);
        return;
      }
      setState(() {
        _step = 2;
        _error = null;
      });
      return;
    }
    if (_step == 2) {
      if (!_areDocumentsComplete) {
        setState(() => _error = l10n.appDocMissingError);
        return;
      }
      setState(() {
        _step = 3;
        _error = null;
      });
      return;
    }
    if (_step == 3) {
      if (!_isAgreementComplete) {
        setState(() => _error = l10n.appAgreementRequiredError);
        return;
      }
      setState(() {
        _step = 4;
        _error = null;
      });
    }
  }

  void _onBack() {
    if (_step > 0) {
      setState(() {
        _step--;
        _error = null;
      });
      return;
    }
    context.pop();
  }

  String _fullName() => PersonName.compose(
    firstName: _firstNameCtrl.text,
    middleInitial: _middleInitialCtrl.text,
    surname: _surnameCtrl.text,
    suffix: _suffix,
  );

  String _addressLine() => FarmerRegistrationAddress.composeLine(
    houseNo: _houseNoCtrl.text,
    building: _buildingCtrl.text,
    street: _streetCtrl.text,
  );

  // ── Save ───────────────────────────────────────────────────────────────────

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    // Everything was checked step by step; check again in case a field changed.
    final personalError = _personalStepError(l10n);
    if (personalError != null) {
      setState(() {
        _error = personalError;
        _step = 0;
      });
      return;
    }
    if (!_isFarmComplete) {
      setState(() {
        _error = l10n.registerFieldRequired;
        _step = 1;
      });
      return;
    }
    if (!_areDocumentsComplete) {
      setState(() {
        _error = l10n.appDocMissingError;
        _step = 2;
      });
      return;
    }
    if (!_isAgreementComplete) {
      setState(() {
        _error = l10n.appAgreementRequiredError;
        _step = 3;
      });
      return;
    }

    // An Officer's new account goes to the Manager for approval first.
    if (!await confirmOfficerSubmission(context)) return;
    if (!mounted) return;

    setState(() {
      _isSaving = true;
      _error = null;
    });

    final username = normalizeUsername(_usernameCtrl.text);
    try {
      final outcome = await _repo.createMemberQueued(
        username: username,
        password: _passwordCtrl.text.trim(),
        surname: _surnameCtrl.text,
        firstName: _firstNameCtrl.text,
        middleInitial: _middleInitialCtrl.text,
        suffix: _suffix,
        phoneNumber: _phoneCtrl.text.trim(),
        contactEmail: _emailCtrl.text.trim(),
        dateOfBirth: _dateOfBirth,
        gender: _gender,
        farmName: _farmNameCtrl.text.trim(),
        street: _streetCtrl.text.trim(),
        building: _buildingCtrl.text.trim(),
        houseNo: _houseNoCtrl.text.trim(),
        landAreaHectares: double.parse(_landAreaCtrl.text.trim()),
        yearsFarming: int.parse(_yearsFarmingCtrl.text.trim()),
        farmOwnershipType: _ownershipType!,
        primaryCrops: List<String>.from(_selectedCrops),
        residencyDoc: _residencyDoc!,
        farmingDoc: _farmingDoc!,
        validIdDoc: _validIdDoc!,
        bylawsAgreed: _agreedBylaws,
        orientationAgreed: _agreedOrientation,
      );

      if (!mounted) return;
      setState(() => _isSaving = false);

      if (outcome == SaveOutcome.queued) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.savedOnDeviceSyncLater)),
        );
        context.pop(true);
        return;
      }

      await _showCreatedDialog(username);
      if (mounted) context.pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      final msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.toLowerCase().contains('username') &&
          msg.toLowerCase().contains('already taken')) {
        setState(() {
          _error = l10n.addMemberUsernameTakenRetry;
          _step = 0;
        });
      } else {
        setState(() => _error = msg.isEmpty ? l10n.addMemberCreateFailed : msg);
      }
    }
  }

  /// Shared "Account Created" dialog with the username shown once.
  Future<void> _showCreatedDialog(String username) {
    final l10n = AppLocalizations.of(context);
    return showAccountCreatedDialog(
      context,
      username: username,
      statusMessage: HiveService.isOfficer
          ? l10n.addMemberCreatedOfficerNote
          : l10n.addMemberCreatedManagerNote,
      buttonLabel: l10n.addMemberClose,
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  Widget _buildStepper(AppLocalizations l10n, ColorScheme cs) {
    final titles = [
      l10n.registerStepPersonal,
      l10n.appStepFarmInfo,
      l10n.appStepDocuments,
      l10n.appStepAgreement,
      l10n.registerStepReview,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.registerStepIndicator(_step + 1, titles.length),
          style: GoogleFonts.inter(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          titles[_step],
          style: GoogleFonts.poppins(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (_step + 1) / titles.length,
            minHeight: 4,
            backgroundColor: AppConstants.primaryGreen.withValues(alpha: 0.12),
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      ],
    );
  }

  /// Step 1: sign-in details and personal information.
  Widget _personalFields(
    AppLocalizations l10n,
    ColorScheme cs,
    SaganaColors sagana,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ManagerNoticeCard(
          title: l10n.addMemberAdminNoticeTitle,
          body: l10n.addMemberAdminNoticeBody,
        ),
        const SizedBox(height: 20),

        // ── Account Credentials ─────────────────────────────
        AccountFormSection(
          icon: Icons.lock_person_rounded,
          title: l10n.addMemberSectionCredentials,
          cs: cs,
          sagana: sagana,
          children: [
            AccountFieldLabel(label: l10n.addMemberUsernameLabel, cs: cs),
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
                l10n.addMemberUsernameHelp,
                style: GoogleFonts.inter(
                  fontSize: 11,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 14),
            AccountFieldLabel(label: l10n.addMemberPasswordLabel, cs: cs),
            TemporaryPasswordField(
              controller: _passwordCtrl,
              obscure: _obscurePassword,
              onToggleObscure: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
              onGenerate: _generatePassword,
              requiredMessage: l10n.addMemberPasswordRequired,
              tooShortMessage: l10n.passwordRequirements,
            ),
          ],
        ),
        const SizedBox(height: 16),

        // ── Personal Information ─────────────────────────────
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
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AccountFieldLabel(label: l10n.addMemberEmailLabel, cs: cs),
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
                          final taken = await AuthService.isEmailTaken(t);
                          if (!mounted || _emailCtrl.text.trim() != t) return;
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
                    hintText: AppLocalizations.of(context).mlkBuyerEmailHint,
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
              ],
            ),
            const SizedBox(height: 14),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AccountFieldLabel(label: l10n.addMemberPhoneLabel, cs: cs),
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
                          final taken = await AuthService.isPhoneTaken(t);
                          if (!mounted || _phoneCtrl.text.trim() != t) return;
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
              ],
            ),
            const SizedBox(height: 14),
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
                        onChanged: (d) => setState(() => _dateOfBirth = d),
                        hint: l10n.addMemberSelectHint,
                        requiredMessage: l10n.addMemberDobRequired,
                        underAgeMessage: l10n.addMemberAgeRequirement,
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
                        options: _kGenderOptions(l10n),
                        onChanged: (v) => setState(() => _gender = v),
                        hint: l10n.addMemberSelectHint,
                        requiredMessage: l10n.addMemberGenderRequired,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }

  /// Step 3: what will be created. The password is not shown.
  List<Widget> _summary(AppLocalizations l10n, ColorScheme cs) {
    final notProvided = l10n.registerReviewNotProvided;
    final email = _emailCtrl.text.trim();
    final phone = _phoneCtrl.text.trim();
    final dob = _dateOfBirth;
    final gender = _gender == null ? null : _kGenderOptions(l10n)[_gender];

    final sagana = context.saganaColors;

    Widget sectionCard({
      required String title,
      required int stepTarget,
      required List<Widget> rows,
    }) => Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(color: cs.outline.withValues(alpha: 0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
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
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() {
                  _step = stepTarget;
                  _error = null;
                }),
                child: Text(l10n.registerEdit),
              ),
            ],
          ),
          const Divider(height: 12),
          ...rows,
        ],
      ),
    );

    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 11.5,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );

    String date(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    return [
      sectionCard(
        title: l10n.registerStepPersonal,
        stepTarget: 0,
        rows: [
          row(l10n.fullName, _fullName()),
          row(
            l10n.registerUsernameLabel.replaceAll(' *', ''),
            normalizeUsername(_usernameCtrl.text),
          ),
          row(l10n.emailAddress, email.isEmpty ? notProvided : email),
          row(l10n.phoneNumber, phone.isEmpty ? notProvided : phone),
          row(l10n.addMemberDobLabel, dob == null ? notProvided : date(dob)),
          row(l10n.registerGenderLabel, gender ?? notProvided),
        ],
      ),
      sectionCard(
        title: l10n.appStepFarmInfo,
        stepTarget: 1,
        rows: [
          row(l10n.appFarmAddressTitle, _addressLine()),
          row(
            l10n.appFarmNameLabel.replaceAll(' *', ''),
            _farmNameCtrl.text.trim(),
          ),
          row(
            l10n.appFarmLandAreaLabel.replaceAll(' *', ''),
            '${_landAreaCtrl.text.trim()} ha',
          ),
          row(
            l10n.appFarmYearsLabel.replaceAll(' *', ''),
            _yearsFarmingCtrl.text.trim(),
          ),
          row(
            l10n.appFarmOwnershipLabel.replaceAll(' *', ''),
            _ownershipType ?? notProvided,
          ),
          row(
            l10n.appPrimaryCropsLabel,
            _selectedCrops.isEmpty
                ? l10n.appSummaryCropsNone
                : _selectedCrops.join(', '),
          ),
        ],
      ),
      sectionCard(
        title: l10n.appSummaryDocuments,
        stepTarget: 2,
        rows: [
          row(
            l10n.appDocResidencyTitle.replaceAll(' *', ''),
            _residencyDoc?.fileName ?? notProvided,
          ),
          row(
            l10n.appDocFarmingTitle.replaceAll(' *', ''),
            _farmingDoc?.fileName ?? notProvided,
          ),
          row(
            l10n.appDocValidIdTitle.replaceAll(' *', ''),
            _validIdDoc?.fileName ?? notProvided,
          ),
        ],
      ),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cs.primaryContainer.withValues(alpha: 0.28),
          borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        ),
        child: Text(
          HiveService.isOfficer
              ? l10n.appOfficerPendingNote
              : l10n.appManagerAutoApproveNote,
          style: GoogleFonts.inter(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
      ),
      const SizedBox(height: 12),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final sagana = context.saganaColors;
    final cs = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final last = _step == _stepCount - 1;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          SubPageTopBar(title: l10n.addMemberTitle, onBack: _onBack),
          Expanded(
            child: SafeArea(
              child: Form(
                key: _formKey,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    _buildStepper(l10n, cs),
                    const SizedBox(height: 20),

                    // Step 1 stays mounted (hidden) on the later steps, as on
                    // the Register screen, so what was typed is kept.
                    Visibility(
                      visible: _step == 0,
                      maintainState: true,
                      child: _personalFields(l10n, cs, sagana),
                    ),
                    if (_step == 1)
                      FarmInformationStepSection(
                        farmNameCtrl: _farmNameCtrl,
                        streetCtrl: _streetCtrl,
                        buildingCtrl: _buildingCtrl,
                        houseNoCtrl: _houseNoCtrl,
                        landAreaCtrl: _landAreaCtrl,
                        yearsFarmingCtrl: _yearsFarmingCtrl,
                        ownershipType: _ownershipType,
                        ownershipOptions: _ownershipOptions,
                        onOwnershipChanged: (v) =>
                            setState(() => _ownershipType = v),
                        availableCrops: _availableCrops,
                        selectedCrops: _selectedCrops,
                        onToggleCrop: (crop) => setState(() {
                          if (_selectedCrops.contains(crop)) {
                            _selectedCrops.remove(crop);
                          } else {
                            _selectedCrops.add(crop);
                          }
                        }),
                      ),
                    if (_step == 2)
                      UploadDocumentsStepSection(
                        residencyDoc: _residencyDoc,
                        farmingDoc: _farmingDoc,
                        validIdDoc: _validIdDoc,
                        onPickResidency: () =>
                            _pickDoc((d) => _residencyDoc = d),
                        onPickFarming: () => _pickDoc((d) => _farmingDoc = d),
                        onPickValidId: () => _pickDoc((d) => _validIdDoc = d),
                      ),
                    if (_step == 3)
                      MembershipAgreementStepSection(
                        agreedBylaws: _agreedBylaws,
                        agreedOrientation: _agreedOrientation,
                        agreedCapitalFee: _agreedCapitalFee,
                        monthlyContributionAmount: _monthlyContributionAmount,
                        onBylawsChanged: (v) =>
                            setState(() => _agreedBylaws = v),
                        onOrientationChanged: (v) =>
                            setState(() => _agreedOrientation = v),
                        onCapitalFeeChanged: (v) =>
                            setState(() => _agreedCapitalFee = v),
                      ),
                    if (last) ..._summary(l10n, cs),

                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cs.errorContainer.withValues(alpha: 0.50),
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusMd,
                          ),
                        ),
                        child: Text(
                          _error!,
                          style: GoogleFonts.inter(
                            fontSize: 13,
                            color: cs.error,
                          ),
                        ),
                      ),
                    ],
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PrimaryButton(
                label: last
                    ? (_isSaving
                          ? l10n.addMemberCreating
                          : l10n.addMemberCreateButton)
                    : l10n.registerNext,
                isLoading: _isSaving,
                onPressed: last
                    ? (_isSaving ? null : _save)
                    : _onNext,
                icon: last ? Icons.person_add_alt_1_rounded : null,
              ),
              if (_step > 0) ...[
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: _isSaving ? null : _onBack,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                  child: Text(
                    l10n.registerBack,
                    style: GoogleFonts.poppins(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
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
}
