import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/utils/db_error_utils.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../data/models/farmer_profile_model.dart';
import '../../../data/repositories/farmer_profile_repository.dart';
import '../../../data/services/auth_service.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/membership_document_service.dart';
import '../../../data/services/offline_actions.dart';
import '../../widgets/app_dropdown_field.dart';
import '../../widgets/auth_visuals.dart';
import '../../widgets/farmer_application_steps.dart';
import '../../widgets/member_profile_cards.dart';
import '../../widgets/person_name_fields.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';

/// Dedicated screen for an applicant to review and edit their personal,
/// farm, document, and membership agreement information.
class PendingReviewDetailsScreen extends StatefulWidget {
  const PendingReviewDetailsScreen({super.key});

  @override
  State<PendingReviewDetailsScreen> createState() =>
      _PendingReviewDetailsScreenState();
}

class _PendingReviewDetailsScreenState
    extends State<PendingReviewDetailsScreen> {
  final _profileRepo = FarmerProfileRepository();

  // Personal information
  final _personalKey = GlobalKey<FormState>();
  final _name = PersonNameInput();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  Timer? _emailDebounce;
  Timer? _phoneDebounce;
  bool _isCheckingEmail = false;
  bool? _emailAvailable;
  bool _isCheckingPhone = false;
  bool? _phoneAvailable;
  DateTime? _dob;
  String? _gender;
  bool _editingPersonal = false;
  bool _savingPersonal = false;
  String? _personalError;

  // Farm, documents & membership agreement
  final _applicationKey = GlobalKey<FormState>();
  final _farmNameCtrl = TextEditingController();
  final _streetCtrl = TextEditingController();
  final _buildingCtrl = TextEditingController();
  final _houseNoCtrl = TextEditingController();
  final _landAreaCtrl = TextEditingController();
  final _yearsFarmingCtrl = TextEditingController();
  String? _ownershipType;
  List<String> _ownershipOptions = const ['Owned', 'Leased', 'Communal'];
  List<String> _availableCrops = const [];
  final List<String> _selectedCrops = [];
  MembershipDocumentPick? _residencyDoc;
  MembershipDocumentPick? _farmingDoc;
  MembershipDocumentPick? _validIdDoc;
  bool _editingFarm = false;
  bool _editingDocs = false;
  bool _savingApplication = false;
  String? _applicationError;

  FarmerProfileModel? _profile;
  bool _loading = true;
  bool _loadFailed = false;
  bool _isOnline = ConnectivityService.instance.isOnline;
  StreamSubscription<bool>? _connSub;

  @override
  void initState() {
    super.initState();
    _connSub = ConnectivityService.instance.onConnectivityChanged.listen((
      online,
    ) {
      if (!mounted) return;
      final wasOffline = !_isOnline;
      setState(() => _isOnline = online);
      if (online && (wasOffline || _loadFailed || _profile == null)) {
        _reload();
      }
    });
    _reload();
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _name.dispose();
    _emailDebounce?.cancel();
    _phoneDebounce?.cancel();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _farmNameCtrl.dispose();
    _streetCtrl.dispose();
    _buildingCtrl.dispose();
    _houseNoCtrl.dispose();
    _landAreaCtrl.dispose();
    _yearsFarmingCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final online = ConnectivityService.instance.isOnline;
    if (!online) {
      if (!mounted) return;
      setState(() {
        _isOnline = false;
        _loading = false;
        _loadFailed = true;
      });
      return;
    }

    if (mounted) {
      setState(() {
        _isOnline = true;
        _loading = true;
        _loadFailed = false;
      });
    }

    try {
      final results = await Future.wait([
        _profileRepo.fetchProfile(),
        FarmerApplicationLookups.fetchOwnershipTypes(),
        FarmerApplicationLookups.fetchAvailableCrops(),
      ]);
      if (!mounted) return;
      final profile = results[0] as FarmerProfileModel?;
      setState(() {
        _profile = profile;
        _ownershipOptions = results[1] as List<String>;
        _availableCrops = results[2] as List<String>;
        _loadFailed = profile == null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  void _toast(String msg, {bool ok = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.inter(fontSize: 13)),
        backgroundColor: ok ? AppConstants.midGreen : AppConstants.charcoal,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  String _formatDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, String> _genders(AppLocalizations l10n) => {
    'male': l10n.registerGenderMale,
    'female': l10n.registerGenderFemale,
    'prefer_not_to_say': l10n.registerGenderPreferNotToSay,
  };

  // ── Personal information ───────────────────────────────────────────────────

  void _startPersonalEdit() {
    final p = _profile;
    _name.load(
      fullName: p?.fullName,
      surnameValue: p?.surname,
      firstNameValue: p?.firstName,
      middleInitialValue: p?.middleInitial,
      suffixValue: p?.suffix,
    );
    _phoneCtrl.text = p?.phoneNumber ?? '';
    _emailCtrl.text = p?.contactEmail ?? '';
    setState(() {
      _dob = p?.dateOfBirth;
      _gender = p?.gender;
      _emailAvailable = null;
      _phoneAvailable = null;
      _isCheckingEmail = false;
      _isCheckingPhone = false;
      _personalError = null;
      _editingPersonal = true;
    });
  }

  void _cancelPersonal() {
    setState(() {
      _editingPersonal = false;
      _personalError = null;
    });
  }

  Future<void> _savePersonal() async {
    final l10n = AppLocalizations.of(context);
    if (!(_personalKey.currentState?.validate() ?? false)) return;
    if (_dob != null && !AppUtils.isAtLeast18(_dob!)) {
      setState(() => _personalError = l10n.pendingAgeError);
      return;
    }
    // Same email check as registration: when the address was changed, its
    // domain must be able to receive mail. The database enforces format and
    // uniqueness.
    final email = _emailCtrl.text.trim();
    final originalEmail = _profile?.contactEmail?.trim() ?? '';
    if (email.isNotEmpty &&
        email.toLowerCase() != originalEmail.toLowerCase()) {
      setState(() => _savingPersonal = true);
      try {
        final domain = await AuthService.checkEmailDomain(email);
        if (!mounted) return;
        if (domain == EmailDomainStatus.noMailServer) {
          setState(() {
            _savingPersonal = false;
            _personalError = l10n.registerEmailDomainInvalid;
          });
          return;
        }
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _savingPersonal = false;
          _personalError = l10n.errNetwork;
        });
        return;
      }
    }
    setState(() {
      _savingPersonal = true;
      _personalError = null;
    });
    try {
      await _profileRepo.updateApplicantDetails(
        name: _name.parts,
        phoneNumber: normalizePhilippineMobile(_phoneCtrl.text) ?? '',
        contactEmail: _emailCtrl.text.trim(),
        dateOfBirth: _dob,
        gender: _gender,
      );
      await _reload();
      if (!mounted) return;
      setState(() {
        _savingPersonal = false;
        _editingPersonal = false;
      });
      _toast(l10n.pendingDetailsUpdatedToast, ok: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingPersonal = false;
        _personalError = friendlyErrorMessage(e);
      });
    }
  }

  // ── Farm, documents & membership agreement ────────────────────────────────

  void _startFarmEdit() {
    final p = _profile;
    _farmNameCtrl.text = p?.farmName ?? '';
    _streetCtrl.text = p?.farmStreet ?? '';
    _buildingCtrl.text = p?.farmBuilding ?? '';
    _houseNoCtrl.text = p?.farmHouseNo ?? '';
    _landAreaCtrl.text =
        p?.landAreaHectares != null ? p!.landAreaHectares.toString() : '';
    _yearsFarmingCtrl.text =
        p?.yearsFarming != null ? p!.yearsFarming.toString() : '';
    _selectedCrops
      ..clear()
      ..addAll(p?.primaryCrops ?? const []);
    setState(() {
      _ownershipType = p?.farmOwnershipType;
      _residencyDoc = null;
      _farmingDoc = null;
      _validIdDoc = null;
      _editingFarm = true;
      _editingDocs = false;
      _applicationError = null;
    });
  }

  void _cancelFarm() {
    setState(() {
      _editingFarm = false;
      _applicationError = null;
    });
  }

  void _startDocsEdit() {
    setState(() {
      _residencyDoc = null;
      _farmingDoc = null;
      _validIdDoc = null;
      _editingDocs = true;
      _editingFarm = false;
      _applicationError = null;
    });
  }

  void _cancelDocs() {
    setState(() {
      _editingDocs = false;
      _applicationError = null;
    });
  }

  Future<void> _pickDoc(ValueChanged<MembershipDocumentPick> onPicked) async {
    final l10n = AppLocalizations.of(context);
    try {
      final doc = await MembershipDocumentService.pickDocument(l10n);
      if (doc != null && mounted) {
        setState(() {
          onPicked(doc);
          _applicationError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _applicationError = e.toString().replaceFirst('Exception: ', ''),
        );
      }
    }
  }

  Future<void> _saveFarm() async {
    final l10n = AppLocalizations.of(context);
    if (!(_applicationKey.currentState?.validate() ?? false)) return;
    final area = double.tryParse(_landAreaCtrl.text.trim());
    final years = int.tryParse(_yearsFarmingCtrl.text.trim());
    if (area == null ||
        area <= 0 ||
        years == null ||
        years < 0 ||
        (_ownershipType?.trim().isEmpty ?? true)) {
      setState(() => _applicationError = l10n.registerFixHighlightedFields);
      return;
    }
    if (!_hasAllRequiredDocs()) {
      setState(() => _applicationError = l10n.appDocMissingError);
      return;
    }
    await _submitApplicationUpdate(
      farmName: _farmNameCtrl.text.trim(),
      street: _streetCtrl.text.trim(),
      building: _buildingCtrl.text.trim(),
      houseNo: _houseNoCtrl.text.trim(),
      landAreaHectares: area,
      yearsFarming: years,
      farmOwnershipType: _ownershipType!,
      primaryCrops: List<String>.from(_selectedCrops),
    );
  }

  Future<void> _saveDocs() async {
    final l10n = AppLocalizations.of(context);
    final p = _profile;
    if (p == null) return;
    if (!_hasAllRequiredDocs()) {
      setState(() => _applicationError = l10n.appDocMissingError);
      return;
    }
    await _submitApplicationUpdate(
      farmName: p.farmName ?? '',
      street: p.farmStreet ?? '',
      building: p.farmBuilding,
      houseNo: p.farmHouseNo ?? '',
      landAreaHectares: p.landAreaHectares ?? 1,
      yearsFarming: p.yearsFarming ?? 0,
      farmOwnershipType: p.farmOwnershipType ?? _ownershipOptions.first,
      primaryCrops: p.primaryCrops,
    );
  }

  bool _hasAllRequiredDocs() {
    final hasResidency =
        _residencyDoc != null ||
        (_profile?.proofOfResidencyUrl?.isNotEmpty ?? false);
    final hasFarming =
        _farmingDoc != null ||
        (_profile?.proofOfFarmingUrl?.isNotEmpty ?? false);
    final hasValidId =
        _validIdDoc != null || (_profile?.validIdUrl?.isNotEmpty ?? false);
    return hasResidency && hasFarming && hasValidId;
  }

  Future<void> _submitApplicationUpdate({
    required String farmName,
    required String street,
    String? building,
    required String houseNo,
    required double landAreaHectares,
    required int yearsFarming,
    required String farmOwnershipType,
    required List<String> primaryCrops,
  }) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _savingApplication = true;
      _applicationError = null;
    });
    try {
      final outcome = await AuthService.updatePendingFarmerApplication(
        farmName: farmName,
        street: street,
        building: building,
        houseNo: houseNo,
        landAreaHectares: landAreaHectares,
        yearsFarming: yearsFarming,
        farmOwnershipType: farmOwnershipType,
        primaryCrops: primaryCrops,
        residencyDoc: _residencyDoc,
        farmingDoc: _farmingDoc,
        validIdDoc: _validIdDoc,
        bylawsAgreed: _profile?.bylawsAgreedAt != null,
        orientationAgreed: _profile?.orientationAgreedAt != null,
      );
      if (outcome == SaveOutcome.saved) {
        await _reload();
      }
      if (!mounted) return;
      setState(() {
        _savingApplication = false;
        _editingFarm = false;
        _editingDocs = false;
      });
      _toast(
        outcome == SaveOutcome.queued
            ? l10n.savedOnDeviceSyncLater
            : l10n.pendingDetailsUpdatedToast,
        ok: true,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingApplication = false;
        _applicationError = friendlyErrorMessage(e);
      });
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final sagana = context.saganaColors;
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(
        children: [
          // Same header height, background, and divider as the three tabs.
          SubPageTopBar(
            title: l10n.pendingReviewEditButton,
            onBack: () => context.pop(),
          ),
          Expanded(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: SkeletonList(),
                  )
                : (!_isOnline || _loadFailed || _profile == null)
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: cs.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.cloud_off_rounded,
                              size: 44,
                              color: cs.onSurfaceVariant,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              l10n.youAreOffline,
                              textAlign: TextAlign.center,
                              style: GoogleFonts.poppins(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              l10n.pendingOfflineProfileBody,
                              textAlign: TextAlign.center,
                              style: GoogleFonts.inter(
                                fontSize: 13.5,
                                height: 1.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 16),
                            OutlinedButton.icon(
                              onPressed: _reload,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: Text(l10n.retry),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
                    children: [
                      _card(
                        cs: cs,
                        sagana: sagana,
                        title: l10n.pendingPersonalInfoTitle,
                        trailing: _editingPersonal
                            ? null
                            : _editButton(
                                l10n.buyerAddressesEdit,
                                _startPersonalEdit,
                              ),
                        child: _editingPersonal
                            ? _personalForm(l10n, cs)
                            : _personalView(l10n, cs),
                      ),
                      const SizedBox(height: 16),
                      if (_profile != null) ...[
                        _card(
                          cs: cs,
                          sagana: sagana,
                          title: l10n.appStepFarmInfo,
                          trailing: _editingFarm
                              ? null
                              : _editButton(
                                  l10n.buyerAddressesEdit,
                                  _startFarmEdit,
                                ),
                          child: _editingFarm
                              ? _farmAndDocsForm(l10n, cs)
                              : MemberFarmSection(profile: _profile!),
                        ),
                        if (!_editingFarm) ...[
                          const SizedBox(height: 16),
                          _card(
                            cs: cs,
                            sagana: sagana,
                            title: l10n.appSummaryDocuments,
                            trailing: _editingDocs
                                ? null
                                : _editButton(
                                    l10n.buyerAddressesEdit,
                                    _startDocsEdit,
                                  ),
                            child: _editingDocs
                                ? _docsForm(l10n, cs)
                                : ApplicantDocumentsAndAgreementCard(
                                    residencyUrl: _profile!.proofOfResidencyUrl,
                                    residencyName:
                                        _profile!.proofOfResidencyName,
                                    farmingUrl: _profile!.proofOfFarmingUrl,
                                    farmingName: _profile!.proofOfFarmingName,
                                    validIdUrl: _profile!.validIdUrl,
                                    validIdName: _profile!.validIdName,
                                    bylawsAgreedAt: _profile!.bylawsAgreedAt,
                                    orientationAgreedAt:
                                        _profile!.orientationAgreedAt,
                                    showAgreement: false,
                                  ),
                          ),
                        ],
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _card({
    required ColorScheme cs,
    required SaganaColors sagana,
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: sagana.cardBackground,
        borderRadius: BorderRadius.circular(AppConstants.radiusXl),
        border: Border.all(color: cs.outline.withValues(alpha: 0.10)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
          ),
        ],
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
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _editButton(String label, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      child: Text(
        label,
        style: GoogleFonts.inter(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _infoRow(ColorScheme cs, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: GoogleFonts.inter(fontSize: 14, color: cs.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  Widget _personalView(AppLocalizations l10n, ColorScheme cs) {
    final p = _profile;
    final dob = p?.dateOfBirth;
    final gender = p?.gender;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _infoRow(
          cs,
          l10n.pendingFullNameLabel,
          p?.fullName ?? l10n.pendingNotSet,
        ),
        _infoRow(cs, l10n.emailAddress, p?.contactEmail ?? l10n.pendingNotSet),
        _infoRow(
          cs,
          l10n.pendingPhoneLabel,
          p?.phoneNumber ?? l10n.pendingNotSet,
        ),
        _infoRow(
          cs,
          l10n.pendingDobLabel,
          dob == null ? l10n.pendingNotSet : _formatDate(dob),
        ),
        _infoRow(cs, l10n.addMemberGenderLabel, switch (gender) {
          'male' => l10n.registerGenderMale,
          'female' => l10n.registerGenderFemale,
          'prefer_not_to_say' => l10n.registerGenderPreferNotToSay,
          _ => l10n.pendingNotSet,
        }),
      ],
    );
  }

  Widget _personalForm(AppLocalizations l10n, ColorScheme cs) {
    return Form(
      key: _personalKey,
      child: Column(
        children: [
          // The same name fields as sign-up. Never a single Full Name input.
          PersonNameFields(
            surnameController: _name.surname,
            firstNameController: _name.firstName,
            middleInitialController: _name.middleInitial,
            suffix: _name.suffix,
            onSuffixChanged: (v) => setState(() => _name.suffix = v),
            allowAllBlank: _name.legacyFullName != null,
            legacyFullName: _name.legacyFullName,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _emailCtrl,
            keyboardType: TextInputType.emailAddress,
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
                      excludeUserId: AuthService.currentUser?.id,
                    );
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
            decoration: authFieldDecoration(
              context: context,
              label: l10n.pendingEmailFieldLabel,
              icon: Icons.mail_outline_rounded,
              suffix: _isCheckingEmail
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
            ).copyWith(
              errorText: _emailAvailable == false ? l10n.registerEmailTaken : null,
            ),
            validator: (v) {
              final t = v?.trim() ?? '';
              if (t.isEmpty) return null;
              if (!isValidEmailFormat(t)) return l10n.registerInvalidEmail;
              if (_emailAvailable == false) return l10n.registerEmailTaken;
              return null;
            },
          ),
          const SizedBox(height: 12),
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
                      excludeUserId: AuthService.currentUser?.id,
                    );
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
            decoration: authFieldDecoration(
              context: context,
              label: l10n.pendingPhoneFieldLabel,
              icon: Icons.phone_outlined,
              suffix: _isCheckingPhone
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
            ).copyWith(
              errorText: _phoneAvailable == false ? l10n.registerPhoneTaken : null,
            ),
            validator: (v) {
              final t = v?.trim() ?? '';
              if (t.isEmpty) return null;
              if (t.length != 11 || !t.startsWith('09')) {
                return l10n.registerInvalidPhone;
              }
              if (_phoneAvailable == false) return l10n.registerPhoneTaken;
              return null;
            },
          ),
          const SizedBox(height: 12),
          InkWell(
            onTap: () async {
              final picked = await AppUtils.pickDateOfBirth(
                context,
                initialDate: _dob,
              );
              if (picked == null) return;
              if (!AppUtils.isAtLeast18(picked)) {
                if (!mounted) return;
                await AppUtils.showUnder18Dialog(context);
                return;
              }
              setState(() => _dob = picked);
            },
            child: InputDecorator(
              decoration: authFieldDecoration(
                context: context,
                label: l10n.pendingDobLabel,
                icon: Icons.cake_outlined,
              ),
              child: Text(
                _dob == null ? l10n.pendingSelectHint : _formatDate(_dob!),
                style: GoogleFonts.inter(fontSize: 14),
              ),
            ),
          ),
          const SizedBox(height: 12),
          AppDropdownField<String>(
            value: _gender,
            hintText: l10n.pendingSelectHint,
            labelText: l10n.pendingGenderFieldLabel,
            items: _genders(l10n).keys.toList(),
            itemLabel: (key) => _genders(l10n)[key]!,
            onChanged: (v) => setState(() => _gender = v),
          ),
          if (_personalError != null) ...[
            const SizedBox(height: 10),
            Text(
              _personalError!,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: AppConstants.errorRed,
              ),
            ),
          ],
          const SizedBox(height: 16),
          _editActions(
            l10n: l10n,
            saving: _savingPersonal,
            onCancel: _cancelPersonal,
            onSave: _savePersonal,
          ),
        ],
      ),
    );
  }

  Widget _farmAndDocsForm(AppLocalizations l10n, ColorScheme cs) {
    return Form(
      key: _applicationKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FarmInformationStepSection(
            farmNameCtrl: _farmNameCtrl,
            streetCtrl: _streetCtrl,
            buildingCtrl: _buildingCtrl,
            houseNoCtrl: _houseNoCtrl,
            landAreaCtrl: _landAreaCtrl,
            yearsFarmingCtrl: _yearsFarmingCtrl,
            ownershipType: _ownershipType,
            ownershipOptions: _ownershipOptions,
            onOwnershipChanged: (v) => setState(() => _ownershipType = v),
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
          const SizedBox(height: 20),
          UploadDocumentsStepSection(
            residencyDoc: _residencyDoc,
            farmingDoc: _farmingDoc,
            validIdDoc: _validIdDoc,
            existingResidencyName: _profile?.proofOfResidencyName,
            existingFarmingName: _profile?.proofOfFarmingName,
            existingValidIdName: _profile?.validIdName,
            onPickResidency: () => _pickDoc((d) => _residencyDoc = d),
            onPickFarming: () => _pickDoc((d) => _farmingDoc = d),
            onPickValidId: () => _pickDoc((d) => _validIdDoc = d),
          ),
          if (_applicationError != null) ...[
            const SizedBox(height: 10),
            Text(
              _applicationError!,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: AppConstants.errorRed,
              ),
            ),
          ],
          const SizedBox(height: 16),
          _editActions(
            l10n: l10n,
            saving: _savingApplication,
            onCancel: _cancelFarm,
            onSave: _saveFarm,
          ),
        ],
      ),
    );
  }

  Widget _docsForm(AppLocalizations l10n, ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UploadDocumentsStepSection(
          residencyDoc: _residencyDoc,
          farmingDoc: _farmingDoc,
          validIdDoc: _validIdDoc,
          existingResidencyName: _profile?.proofOfResidencyName,
          existingFarmingName: _profile?.proofOfFarmingName,
          existingValidIdName: _profile?.validIdName,
          onPickResidency: () => _pickDoc((d) => _residencyDoc = d),
          onPickFarming: () => _pickDoc((d) => _farmingDoc = d),
          onPickValidId: () => _pickDoc((d) => _validIdDoc = d),
        ),
        if (_applicationError != null) ...[
          const SizedBox(height: 10),
          Text(
            _applicationError!,
            style: GoogleFonts.inter(
              fontSize: 12,
              color: AppConstants.errorRed,
            ),
          ),
        ],
        const SizedBox(height: 16),
        _editActions(
          l10n: l10n,
          saving: _savingApplication,
          onCancel: _cancelDocs,
          onSave: _saveDocs,
        ),
      ],
    );
  }

  Widget _editActions({
    required AppLocalizations l10n,
    required bool saving,
    required VoidCallback onCancel,
    required Future<void> Function() onSave,
  }) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: saving ? null : onCancel,
            child: Text(l10n.pendingCancel),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton(
            onPressed: saving ? null : () => onSave(),
            child: saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(l10n.pendingSave),
          ),
        ),
      ],
    );
  }
}
