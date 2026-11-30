import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'shell_drawer_scope.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/constants/app_constants.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/theme/sagana_colors.dart';
import '../../data/services/admin_profile_state_service.dart';
import '../../data/services/auth_service.dart';
import '../../data/services/notification_badge_service.dart';
import '../../routes/app_routes.dart';
import 'app_dialog.dart';
import 'profile_avatar.dart';
import 'sagana_logo_mark.dart';
import 'shared_widgets.dart';

/// Shared Sign Out confirmation for every Admin screen that hosts the
/// Navigation Drawer — reproduces AdminSettingsScreen's exact confirm ->
/// clear profile state -> logout -> return to Login flow, so the Drawer's
/// Sign Out row behaves identically no matter which root screen it was
/// opened from.
Future<void> confirmAdminSignOut(BuildContext context) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await AppDialog.show<bool>(
    context: context,
    child: ConfirmDialog(
      title: l10n.adminProfileSignOutTitle,
      message: l10n.adminProfileSignOutMessage,
      confirmLabel: l10n.adminProfileSignOut,
      cancelLabel: l10n.issueLoanCancel,
    ),
  );
  if (confirmed == true) {
    AdminProfileStateService.instance.clear();
    await AuthService.logout();
    if (context.mounted) context.go(signedOutDestination());
  }
}

class AdminTopBar extends StatelessWidget {
  final String title;
  final int unreadCount;
  final VoidCallback? onBroadcastTap;
  final VoidCallback? onNotificationTap;
  final VoidCallback? onProfileTap;
  // Whether the SAGANA icon opens the Navigation Drawer. Deliberately a
  // bool rather than a caller-supplied VoidCallback: Scaffold.of(context)
  // must be called with a context that is a DESCENDANT of the Scaffold
  // being opened, not the screen's own outer build context (which sits
  // above the Scaffold it's about to return) — so this must be resolved
  // from AdminTopBar's own build context below, not from the caller.
  final bool enableMenu;

  const AdminTopBar({
    super.key,
    required this.title,
    this.unreadCount = 0,
    this.onBroadcastTap,
    this.onNotificationTap,
    this.onProfileTap,
    this.enableMenu = false,
  });

  @override
  Widget build(BuildContext context) {
    final profileState = AdminProfileStateService.instance;
    final sagana =
        Theme.of(context).extension<SaganaColors>() ?? SaganaColors.light;
    final cs = Theme.of(context).colorScheme;

    if (profileState.profile == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (profileState.profile == null) {
          unawaited(profileState.refresh());
        }
      });
    }

    return AnimatedBuilder(
      animation: profileState,
      builder: (context, _) {
        final displayName =
            profileState.fullName ??
            AppLocalizations.of(context).programHistRoleManager;
        final profilePhotoUrl = profileState.profilePhotoUrl;

        return ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: Container(
              height: 64 + MediaQuery.paddingOf(context).top,
              padding: EdgeInsets.fromLTRB(
                20,
                MediaQuery.paddingOf(context).top,
                20,
                0,
              ),
              decoration: BoxDecoration(
                color: sagana.glassBackground,
                border: Border(
                  bottom: BorderSide(color: cs.outline.withValues(alpha: 0.18)),
                ),
              ),
              child: Row(
                children: [
                  // SAGANA icon — opens the Navigation Drawer when
                  // enableMenu is set (root/primary screens only); stays
                  // branding-only, non-interactive otherwise, so
                  // secondary screens reusing this bar are unaffected.
                  SaganaLogoMark(
                    onTap: enableMenu
                        ? () => openNavigationDrawer(context)
                        : null,
                  ),

                  // Primary screens: logo | title. Secondary screens that reuse
                  // this bar keep the plain logo and title.
                  if (enableMenu)
                    const SaganaLogoDivider()
                  else
                    const SizedBox(width: 12),

                  // Title
                  Expanded(
                    child: Text(
                      title,
                      style: GoogleFonts.poppins(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),

                  // Broadcast
                  GestureDetector(
                    onTap:
                        onBroadcastTap ??
                        () => context.push(AppRoutes.announcementDashboard),
                    behavior: HitTestBehavior.opaque,
                    // 48 px tap area (the Android guideline); the icon looks the same.
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
                      child: Icon(
                        Icons.campaign_rounded,
                        color: cs.primary,
                        size: 26,
                      ),
                    ),
                  ),

                  const SizedBox(width: 0),

                  // Notifications (with unread badge)
                  GestureDetector(
                    onTap:
                        onNotificationTap ??
                        () => context.push(AppRoutes.adminNotifications),
                    behavior: HitTestBehavior.opaque,
                    // The dot comes from the shared badge service, so it shows on
                    // every primary screen, not only where a count was loaded.
                    child: Padding(
                      padding: const EdgeInsets.all(11),
                      child: ListenableBuilder(
                      listenable: NotificationBadgeService.instance,
                      builder: (context, _) => Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(
                            Icons.notifications_outlined,
                            color: cs.primary,
                            size: 26,
                          ),
                          if (NotificationBadgeService.instance.hasUnread)
                            Positioned(
                              top: -2,
                              right: -2,
                              child: Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: AppConstants.errorRed,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: sagana.glassBackground,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    ),
                  ),

                  const SizedBox(width: 1),

                  // Profile / avatar (48 px tap area around the 38 px circle)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap:
                        onProfileTap ??
                        () => context.push(AppRoutes.adminProfile),
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.80),
                        width: 2,
                      ),
                    ),
                    child: ProfileAvatar(
                      photoUrl: profilePhotoUrl,
                      displayName: displayName,
                      radius: 19,
                      onTap:
                          onProfileTap ??
                          () => context.push(AppRoutes.adminProfile),
                    ),
                  ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class AdminTopBarDelegate extends SliverPersistentHeaderDelegate {
  final String title;
  final int unreadCount;
  final VoidCallback? onBroadcastTap;
  final VoidCallback? onNotificationTap;
  final VoidCallback? onProfileTap;
  final bool enableMenu;

  /// The status-bar height the bar grows by (pass `MediaQuery.paddingOf(context).top`).
  final double topPadding;

  const AdminTopBarDelegate({
    required this.title,
    this.topPadding = 0,
    this.unreadCount = 0,
    this.onBroadcastTap,
    this.onNotificationTap,
    this.onProfileTap,
    this.enableMenu = false,
  });

  @override
  double get minExtent => 64 + topPadding;
  @override
  double get maxExtent => 64 + topPadding;
  @override
  bool shouldRebuild(covariant AdminTopBarDelegate old) =>
      old.unreadCount != unreadCount ||
      old.title != title ||
      old.topPadding != topPadding;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return AdminTopBar(
      title: title,
      unreadCount: unreadCount,
      onBroadcastTap: onBroadcastTap,
      onNotificationTap: onNotificationTap,
      onProfileTap: onProfileTap,
      enableMenu: enableMenu,
    );
  }
}
