import '../../../core/theme/sagana_colors.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import '../../widgets/shared_widgets.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:go_router/go_router.dart';
import '../../../core/animations/staggered_entrance.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/input_validation_utils.dart';
import '../../../core/utils/navigation_utils.dart';
import '../../../data/repositories/auth_repository.dart';
import '../../../data/models/suspension_notice.dart';
import '../../../data/models/user_model.dart';
import '../../../data/services/auth_service.dart';
import '../../../data/services/hive_service.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/auth_visuals.dart';
import '../../widgets/suspension_dialogs.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.otpEligibility, this.signIn});

  /// Tests: stands in for the sign-in call (AuthRepository.login).
  @visibleForTesting
  final Future<UserModel> Function({
    required String identifier,
    required String password,
  })?
  signIn;

  /// Tests: stands in for the database's answer to "may this email get a reset
  /// code?" (AuthService.canUseOtpReset).
  @visibleForTesting
  final Future<bool> Function(String identifier)? otpEligibility;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _identifierController = TextEditingController();
  final _passwordController = TextEditingController();
  final _authRepository = AuthRepository();

  bool _obscurePassword = true;
  bool _rememberMe = false;
  bool _isLoading = false;
  bool _isForgotPasswordLoading = false;
  String? _errorMessage;

  late final AnimationController _entranceController;
  late final Animation<double> _fadeAnimation;
  late final Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    _rememberMe = HiveService.getRememberMe();
    if (_rememberMe) {
      final saved = HiveService.getRememberedIdentifier();
      if (saved != null) {
        _identifierController.text = saved;
      }
    }
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..forward();
    _fadeAnimation = CurvedAnimation(
      parent: _entranceController,
      curve: const Interval(0, 0.8, curve: Curves.easeOut),
    );
    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entranceController,
            curve: const Interval(0.15, 1, curve: Curves.easeOutCubic),
          ),
        );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppTheme.applySystemOverlay(context);
  }

  @override
  void dispose() {
    _identifierController.dispose();
    _passwordController.dispose();
    _entranceController.dispose();
    super.dispose();
  }

  // ─── Actions ─────────────────────────────────────────────────────────────────

  Future<void> _handleLogin() async {
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final user = await (widget.signIn ?? _authRepository.login)(
        identifier: _identifierController.text,
        password: _passwordController.text,
      );

      await HiveService.saveRememberMe(
        remember: _rememberMe,
        identifier: _identifierController.text,
      );

      if (!mounted) return;

      String route;
      switch (user.role) {
        case AppConstants.roleAdmin:
          route = AppRoutes.adminDashboard;
          break;
        case 'officer':
          route = AppRoutes.adminDashboard;
          break;
        case AppConstants.roleFarmer:
          route = AppRoutes.farmerDashboard;
          break;
        case AppConstants.roleBuyer:
          route = AppRoutes.marketplaceBrowse;
          break;
        default:
          route = AppRoutes.farmerDashboard;
      }

      context.go(route);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      // A suspended account is already signed out; show the red notice
      // instead of an ordinary error line.
      if (e is AccountSuspendedException) {
        await showSuspensionNotice(context: context, notice: e.notice);
        return;
      }
      // A wrong pair for something typed as an EMAIL gets one extra sentence: an
      // email only signs in once it is verified, and the username always does.
      // (Said the same for every email, so it reveals nothing about accounts.)
      final typedEmail = _emailPattern.hasMatch(
        _identifierController.text.trim(),
      );
      setState(
        () => _errorMessage = typedEmail && AuthService.isInvalidCredentials(e)
            ? AppLocalizations.of(context).loginEmailNotVerifiedHint
            : AuthService.parseAuthError(e),
      );
    }
  }

  // A valid email address format. Anything else is a username.
  static final _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// A real bottom sheet: it slides up from the bottom edge.
  Future<T?> _showSlidingSheet<T>({required WidgetBuilder builder}) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: builder,
    );
  }

  Future<void> _showForgotPassword() async {
    // Guard against rapid/repeated taps stacking multiple Forgot Password
    // sheets while the async eligibility check (and the sheet itself) is
    // still in flight.
    if (_isForgotPasswordLoading) return;
    setState(() => _isForgotPasswordLoading = true);
    try {
      // The emailed reset code is for an email address that has been VERIFIED
      // (Edit Profile -> Verify Email) and is the account's sign-in email;
      // everyone else (anyone whose email is not verified) is routed to
      // Password Assistance, where the Manager sets a
      // temporary password. The database answers this in can_use_otp_reset();
      // the same rule is enforced again when the email is sent, so skipping
      // this screen does not help.
      final identifier = _identifierController.text.trim();
      // A username always gets Request Password Assistance, even when its account
      // has an email on file. Only a valid email that belongs to a SAGANA account
      // gets the reset-link flow.
      final isEmail = _emailPattern.hasMatch(identifier);
      final canUseOtp =
          isEmail &&
          await (widget.otpEligibility ?? AuthService.canUseOtpReset)(
            identifier,
          );
      if (!mounted) return;
      if (canUseOtp) {
        await _showAdminResetSheet(prefill: identifier);
      } else {
        // An email that cannot be used gets the same explanation whether the
        // address is unknown, has no verification, or belongs to nobody, so
        // this reveals nothing about which accounts exist.
        await _showContactAdminSheet(typedEmail: isEmail);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = AuthService.parseAuthError(e));
      }
    } finally {
      if (mounted) setState(() => _isForgotPasswordLoading = false);
    }
  }

  Future<void> _showAdminResetSheet({required String prefill}) async {
    final emailController = TextEditingController(text: prefill);
    try {
      await _showSlidingSheet(
        builder: (context) => _ForgotPasswordSheet(
          emailController: emailController,
          onSend: (email) async {
            await _authRepository.sendPasswordReset(email);
            if (!context.mounted) return;
            context.popRoute();
            if (!mounted) return;
            context.pushRoute(
              '${AppRoutes.resetPasswordCallback}?email=${Uri.encodeComponent(email)}',
            );
          },
        ),
      );
    } finally {
      emailController.dispose();
    }
  }

  Future<void> _showContactAdminSheet({bool typedEmail = false}) async {
    await _showSlidingSheet(
      builder: (context) => _ContactAdminSheet(
        // An email is not a username: when one was typed the person is asked for
        // their username inside the sheet.
        username: typedEmail ? '' : _identifierController.text.trim(),
        typedEmail: typedEmail,
      ),
    );
  }

  // ─── Build ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          const AuthBackground(),
          SafeArea(
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: SlideTransition(
                position: _slideAnimation,
                // Centering the content vertically (rather than letting it
                // simply stack from the top, which on a normal-height phone
                // leaves a large, visually unbalanced gap below the Admin
                // note) — LayoutBuilder + a minHeight-constrained Column
                // still scrolls normally on shorter viewports or once the
                // keyboard is open, since SingleChildScrollView only kicks
                // in when content actually exceeds the available height.
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppConstants.spacingSafeH,
                        vertical: AppConstants.spacingSectionV,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight:
                              (constraints.maxHeight -
                                      2 * AppConstants.spacingSectionV)
                                  .clamp(0, double.infinity),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const OfflineStatusCard(),
                            StaggeredEntrance(index: 0, child: _LogoSection()),
                            const SizedBox(height: 32),
                            StaggeredEntrance(
                              index: 1,
                              child: _AuthCard(
                                formKey: _formKey,
                                identifierController: _identifierController,
                                passwordController: _passwordController,
                                obscurePassword: _obscurePassword,
                                onTogglePassword: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                                rememberMe: _rememberMe,
                                onRememberMeChanged: (value) {
                                  setState(() => _rememberMe = value);
                                  if (!value) {
                                    HiveService.saveRememberMe(remember: false);
                                  }
                                },
                                errorMessage: _errorMessage,
                                isLoading: _isLoading,
                                onLogin: _handleLogin,
                                onForgotPassword: _showForgotPassword,
                                isForgotPasswordLoading:
                                    _isForgotPasswordLoading,
                                onRegister: () =>
                                    context.pushRoute(AppRoutes.register),
                              ),
                            ),
                            const SizedBox(height: 24),
                            StaggeredEntrance(index: 2, child: _AdminNote()),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Background
// ─────────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────────
// Logo Section
// ─────────────────────────────────────────────────────────────────────────────

class _LogoSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Icon circle
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.saganaColors.cardBackground,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 12,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Image.asset(
            'assets/images/sagana_icon.png',
            width: 64,
            height: 64,
          ),
        ),

        const SizedBox(height: 16),

        Text(
          AppConstants.appName,
          style: GoogleFonts.poppins(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.primary,
            letterSpacing: -0.5,
          ),
        ),

        const SizedBox(height: 4),

        Text(
          AppLocalizations.of(context).enhEmpoweringTheFutureOfFarming,
          style: GoogleFonts.poppins(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Auth Card
// ─────────────────────────────────────────────────────────────────────────────

class _AuthCard extends StatelessWidget {
  final GlobalKey<FormState> formKey;
  final TextEditingController identifierController;
  final TextEditingController passwordController;
  final bool obscurePassword;
  final VoidCallback onTogglePassword;
  final bool rememberMe;
  final ValueChanged<bool> onRememberMeChanged;
  final String? errorMessage;
  final bool isLoading;
  final VoidCallback onLogin;
  final VoidCallback onForgotPassword;
  final bool isForgotPasswordLoading;
  final VoidCallback onRegister;

  const _AuthCard({
    required this.formKey,
    required this.identifierController,
    required this.passwordController,
    required this.obscurePassword,
    required this.onTogglePassword,
    required this.rememberMe,
    required this.onRememberMeChanged,
    required this.errorMessage,
    required this.isLoading,
    required this.onLogin,
    required this.onForgotPassword,
    required this.isForgotPasswordLoading,
    required this.onRegister,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppConstants.radiusXl),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: context.saganaColors.cardBackground.withValues(alpha: 0.70),
            borderRadius: BorderRadius.circular(AppConstants.radiusXl),
            border: Border.all(
              color: Theme.of(
                context,
              ).colorScheme.outlineVariant.withValues(alpha: 0.50),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF455A64).withValues(alpha: 0.05),
                blurRadius: 50,
                offset: const Offset(0, 20),
              ),
            ],
          ),
          child: Form(
            key: formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Identifier field
                _InputLabel(AppLocalizations.of(context).enhUsernameEmail),
                const SizedBox(height: 6),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: identifierController,
                  builder: (_, value, __) => _EmailField(
                    controller: identifierController,
                    isUsername: !value.text.trim().contains('@'),
                  ),
                ),

                const SizedBox(height: 20),

                // Password field
                _InputLabel(AppLocalizations.of(context).password),
                const SizedBox(height: 6),
                _PasswordField(
                  controller: passwordController,
                  obscureText: obscurePassword,
                  onToggle: onTogglePassword,
                ),

                // Remember me + Forgot password
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: InkWell(
                        onTap: () => onRememberMeChanged(!rememberMe),
                        borderRadius: BorderRadius.circular(8),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Checkbox(
                                value: rememberMe,
                                onChanged: (v) =>
                                    onRememberMeChanged(v ?? false),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                              Flexible(
                                child: Text(
                                  AppLocalizations.of(context).loginRememberMe,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: isForgotPasswordLoading
                          ? null
                          : onForgotPassword,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 4,
                        ),
                        // 48 px tap height (the Android guideline); was a 17 px strip.
                        minimumSize: const Size(48, 48),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      child: Text(
                        AppLocalizations.of(context).enhForgotPassword,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 8),

                // Error message
                if (errorMessage != null) ...[
                  _ErrorBanner(message: errorMessage!),
                  const SizedBox(height: 16),
                ],

                // Sign in button
                AuthGradientButton(
                  label: AppLocalizations.of(context).registerSignIn,
                  isLoading: isLoading,
                  onPressed: onLogin,
                  gradientColors: const [
                    Color(0xFFFCAB28), // secondary-container / harvest
                    Color(0xFF835400), // secondary
                  ],
                  glowColor: AppConstants.amber,
                ),

                const SizedBox(height: 20),

                // Register link
                Center(
                  child: RichText(
                    text: TextSpan(
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      children: [
                        TextSpan(
                          text: AppLocalizations.of(context).enhNewToSAGANA,
                        ),
                        WidgetSpan(
                          child: GestureDetector(
                            onTap: onRegister,
                            child: Text(
                              AppLocalizations.of(context).enhCreateAnAccount,
                              style: GoogleFonts.inter(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Input Helpers
// ─────────────────────────────────────────────────────────────────────────────

class _InputLabel extends StatelessWidget {
  final String text;
  const _InputLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: GoogleFonts.poppins(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}

class _EmailField extends StatelessWidget {
  final TextEditingController controller;
  final bool isUsername;

  const _EmailField({required this.controller, required this.isUsername});

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      keyboardType: isUsername
          ? TextInputType.text
          : TextInputType.emailAddress,
      autocorrect: false,
      style: GoogleFonts.inter(
        fontSize: 14,
        color: Theme.of(context).colorScheme.onSurface,
      ),
      decoration: authFieldDecoration(
        context: context,
        hint: isUsername
            ? AppLocalizations.of(context).enhEnterYourUsernameOrEmail
            : 'manager@sp3.coop',
        icon: isUsername ? Icons.badge_outlined : Icons.mail_outline_rounded,
      ),
      // Judged from the text at validation time. (isUsername only changes the
      // hint and keyboard; it is captured when the card is built, so using it
      // here let "abc@" through on the first press.)
      validator: validateLoginIdentifier,
    );
  }
}

class _PasswordField extends StatelessWidget {
  final TextEditingController controller;
  final bool obscureText;
  final VoidCallback onToggle;

  const _PasswordField({
    required this.controller,
    required this.obscureText,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      obscureText: obscureText,
      style: GoogleFonts.inter(
        fontSize: 14,
        color: Theme.of(context).colorScheme.onSurface,
      ),
      decoration: authFieldDecoration(
        context: context,
        hint: '••••••••',
        icon: Icons.lock_outline_rounded,
        suffix: IconButton(
          icon: Icon(
            obscureText
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            size: 20,
            color: Theme.of(context).colorScheme.outline,
          ),
          onPressed: onToggle,
        ),
      ),
      validator: (v) {
        if (v == null || v.isEmpty) {
          return AppLocalizations.of(context).addMemberPasswordRequired;
        }
        // No length rule here: the minimum applies only when choosing a password.
        return null;
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Error Banner
// ─────────────────────────────────────────────────────────────────────────────

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppConstants.errorRed.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(
          color: AppConstants.errorRed.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: AppConstants.errorRed,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: AppConstants.errorRed,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Admin Note
// ─────────────────────────────────────────────────────────────────────────────

class _AdminNote extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: context.saganaColors.cardBackground.withValues(alpha: 0.50),
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(
          color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.15),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: Theme.of(
              context,
            ).colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              AppLocalizations.of(
                context,
              ).enhManagerAccessIsManagedBySPCooperativeStaff,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Forgot Password Bottom Sheet
// ─────────────────────────────────────────────────────────────────────────────

class _ForgotPasswordSheet extends StatefulWidget {
  final TextEditingController emailController;
  final Future<void> Function(String email) onSend;

  const _ForgotPasswordSheet({
    required this.emailController,
    required this.onSend,
  });

  @override
  State<_ForgotPasswordSheet> createState() => _ForgotPasswordSheetState();
}

class _ForgotPasswordSheetState extends State<_ForgotPasswordSheet> {
  bool _isSending = false;
  String? _error;

  Future<void> _handleSend() async {
    final email = widget.emailController.text.trim();
    if (email.isEmpty) {
      setState(
        () => _error = AppLocalizations.of(
          context,
        ).enhPleaseEnterYourEmailAddress,
      );
      return;
    }
    final regex = RegExp(r'^[^@]+@[^@]+\.[^@]+');
    if (!regex.hasMatch(email)) {
      setState(
        () => _error = AppLocalizations.of(context).enhEnterAValidEmailAddress,
      );
      return;
    }

    setState(() {
      _isSending = true;
      _error = null;
    });

    try {
      await widget.onSend(email);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = AppLocalizations.of(
            context,
          ).enhCouldNotSendResetLinkPleaseTryAgain;
          _isSending = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 36),
        decoration: BoxDecoration(
          color: context.saganaColors.cardBackground,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppConstants.radiusXl),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Handle
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 20),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.outline.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),

            Text(
              AppLocalizations.of(context).farmerMgmtActionResetPassword,
              style: GoogleFonts.poppins(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),

            const SizedBox(height: 8),

            Text(
              AppLocalizations.of(
                context,
              ).enhEnterTheEmailAddressLinkedToYourSAGANA,
              style: GoogleFonts.inter(
                fontSize: 14,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),

            const SizedBox(height: 24),

            TextField(
              controller: widget.emailController,
              keyboardType: TextInputType.emailAddress,
              style: GoogleFonts.inter(fontSize: 14),
              decoration: authFieldDecoration(
                context: context,
                hint: AppLocalizations.of(context).enhYourEmailAddress,
                icon: Icons.mail_outline_rounded,
              ),
            ),

            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  color: AppConstants.errorRed,
                ),
              ),
            ],

            const SizedBox(height: 24),

            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: _isSending ? null : _handleSend,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.primaryGreen,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  ),
                ),
                child: _isSending
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Colors.white,
                          ),
                        ),
                      )
                    : Text(
                        AppLocalizations.of(context).enhSendResetLink,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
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
// Contact Admin Sheet — farmer / staff / buyer path
// ─────────────────────────────────────────────────────────────────────────────
//
// These roles authenticate with a SAGANA username, not a real email
// address, so there's no inbox an automated reset link could reach.
// Password assistance has to go through the SP3 office instead.

class _ContactAdminSheet extends StatefulWidget {
  final String username;

  /// The person typed an email address that cannot receive a reset code.
  final bool typedEmail;
  const _ContactAdminSheet({required this.username, this.typedEmail = false});

  @override
  State<_ContactAdminSheet> createState() => _ContactAdminSheetState();
}

class _ContactAdminSheetState extends State<_ContactAdminSheet> {
  bool _isSubmitting = false;
  bool _requestSent = false;
  late final TextEditingController _usernameCtrl = TextEditingController(
    text: widget.username,
  );

  String get _username => _usernameCtrl.text.trim();
  bool get _hasUsername => _username.isNotEmpty;

  @override
  void dispose() {
    _usernameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 36),
          decoration: BoxDecoration(
            color: context.saganaColors.cardBackground,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(AppConstants.radiusXl),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Handle
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.outline.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: AppConstants.primaryGreen.withValues(alpha: 0.10),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.support_agent_rounded,
                  color: Theme.of(context).colorScheme.primary,
                  size: 28,
                ),
              ),

              const SizedBox(height: 16),

              Text(
                AppLocalizations.of(context).enhNeedHelpSigningIn,
                style: GoogleFonts.poppins(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),

              const SizedBox(height: 8),

              Text(
                AppLocalizations.of(
                  context,
                ).enhYouCanRequestATemporaryPasswordFromThe,
                style: GoogleFonts.inter(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  height: 1.5,
                ),
              ),

              const SizedBox(height: 20),

              // An email was typed that cannot be sent a reset code: say why, in
              // words that are the same for every such address, and ask for the
              // username the Manager's request is made with.
              if (widget.typedEmail) ...[
                Container(
                  key: const ValueKey('recovery-verified-only-notice'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppConstants.warningAmber.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        AppLocalizations.of(
                          context,
                        ).recoveryEmailVerifiedOnlyTitle,
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        AppLocalizations.of(
                          context,
                        ).recoveryEmailVerifiedOnlyBody,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          height: 1.45,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('recovery-username'),
                  controller: _usernameCtrl,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: AppLocalizations.of(
                      context,
                    ).recoveryUsernameLabel,
                    prefixIcon: const Icon(Icons.person_outline_rounded),
                  ),
                ),
                const SizedBox(height: 4),
              ],

              if (_requestSent) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppConstants.successGreen.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                  ),
                  child: Text(
                    AppLocalizations.of(
                      context,
                    ).enhRequestSentAnSPManagerWillAssistYou,
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      color: AppConstants.successGreen,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],

              if (!_hasUsername && !widget.typedEmail) ...[
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: AppConstants.errorRed,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppLocalizations.of(
                          context,
                        ).enhPleaseEnterYourUsernameOnTheLoginScreen,
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: AppConstants.errorRed,
                        ),
                      ),
                    ),
                  ],
                ),
              ],

              const SizedBox(height: 24),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => context.popRoute(),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusMd,
                          ),
                        ),
                      ),
                      child: Text(
                        AppLocalizations.of(context).cancel,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed:
                          (_isSubmitting || _requestSent || !_hasUsername)
                          ? null
                          : _handleRequest,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.primaryGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusMd,
                          ),
                        ),
                      ),
                      child: _isSubmitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Colors.white,
                                ),
                              ),
                            )
                          : Text(
                              _requestSent
                                  ? AppLocalizations.of(context).enhRequestSent
                                  : AppLocalizations.of(
                                      context,
                                    ).enhRequestTemporaryPassword,
                              textAlign: TextAlign.center,
                              style: GoogleFonts.poppins(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleRequest() async {
    if (!_hasUsername) return;
    setState(() => _isSubmitting = true);
    try {
      await AuthService.requestPasswordAssistance(_username);
    } catch (_) {
      // Deliberately no error surfaced here either — see the RPC's
      // enumeration-safety note. Whether it's a network hiccup or the
      // username not existing, the person sees the same outcome.
    }
    if (!mounted) return;
    setState(() {
      _isSubmitting = false;
      _requestSent = true;
    });
  }
}
