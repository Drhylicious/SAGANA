import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/app_localizations.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/sagana_colors.dart';
import '../../../data/models/farmer_profile_model.dart';
import '../../../data/repositories/farmer_details_repository.dart';
import '../../../data/services/connectivity_service.dart';
import '../../../data/services/membership_document_service.dart';
import '../../../routes/app_routes.dart';
import '../../widgets/cached_data_notice.dart';
import '../../widgets/member_profile_cards.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/sub_page_top_bar.dart';
import '../../widgets/top_bar_spacer.dart';

/// Dedicated screen displaying all supporting membership documents submitted
/// or uploaded when a farmer member was created (self-registration or
/// staff-assisted creation). Accessible to all authorized Managers and Officers
/// (View Only and Manage), and persists after the farmer becomes active.
class FarmerDocumentsScreen extends StatefulWidget {
  final String farmerId;

  const FarmerDocumentsScreen({
    super.key,
    required this.farmerId,
  });

  @override
  State<FarmerDocumentsScreen> createState() => _FarmerDocumentsScreenState();
}

class _FarmerDocumentsScreenState extends State<FarmerDocumentsScreen> {
  final _repo = FarmerDetailsRepository();
  FarmerProfileModel? _profile;
  bool _isLoading = true;
  bool _isOnline = ConnectivityService.instance.isOnline;
  StreamSubscription<bool>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    AppTheme.applySystemOverlay(context);
    _connectivitySub = ConnectivityService.instance.onConnectivityChanged
        .listen((v) {
          if (mounted) setState(() => _isOnline = v);
        });
    if (widget.farmerId.trim().isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (context.canPop()) {
          context.pop();
        } else {
          context.go(AppRoutes.farmerManagement);
        }
      });
      return;
    }
    _load();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final profile = await _repo.fetchFarmerProfile(widget.farmerId);
    if (!mounted) return;
    setState(() {
      _profile = profile;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final sagana = context.saganaColors;

    if (_isLoading) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: Column(
          children: [
            SubPageTopBar(
              title: l10n.farmerDocumentsTitle,
              onBack: () => context.pop(),
            ),
            const Expanded(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: SkeletonList(),
              ),
            ),
          ],
        ),
      );
    }

    if (_profile == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: Column(
          children: [
            SubPageTopBar(
              title: l10n.farmerDocumentsTitle,
              onBack: () => context.pop(),
            ),
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: cs.outline,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.farmerDetailsNotFound,
                      style: GoogleFonts.poppins(
                        fontSize: 15,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextButton(
                      onPressed: () => context.pop(),
                      child: Text(l10n.farmerDetailsGoBack),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final profile = _profile!;
    final docs = <_FarmerDocumentItem>[
      _FarmerDocumentItem(
        title: l10n.appDocResidencyTitle.replaceAll(' *', ''),
        url: profile.proofOfResidencyUrl,
        fileName: profile.proofOfResidencyName,
        icon: Icons.home_work_outlined,
      ),
      _FarmerDocumentItem(
        title: l10n.appDocFarmingTitle.replaceAll(' *', ''),
        url: profile.proofOfFarmingUrl,
        fileName: profile.proofOfFarmingName,
        icon: Icons.agriculture_outlined,
      ),
      _FarmerDocumentItem(
        title: l10n.appDocValidIdTitle.replaceAll(' *', ''),
        url: profile.validIdUrl,
        fileName: profile.validIdName,
        icon: Icons.badge_outlined,
      ),
    ];
    final hasAnyDoc = docs.any((d) => d.hasFile);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          Column(
            children: [
              const TopBarSpacer(height: 64),
              CachedDataNotice(
                screen: FarmerDetailsRepository.cacheScreens(
                  widget.farmerId,
                ).first,
                otherScreens: FarmerDetailsRepository.cacheScreens(
                  widget.farmerId,
                ).skip(1).toList(),
                isOnline: _isOnline,
                offlineMessage: l10n.offlineStaffBody,
              ),
              Expanded(
                child: RefreshIndicator(
                  color: cs.primary,
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                    children: [
                      MemberIdentityCard(profile: profile),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: sagana.cardBackground,
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusLg,
                          ),
                          border: Border.all(
                            color: cs.outline.withValues(alpha: 0.14),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.appSummaryDocuments,
                              style: GoogleFonts.poppins(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l10n.farmerDocumentsSubtitle,
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 14),
                            if (!hasAnyDoc)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest.withValues(
                                    alpha: 0.35,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppConstants.radiusMd,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.description_outlined,
                                      size: 20,
                                      color: cs.outline,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        l10n.farmerDocumentsEmpty,
                                        style: GoogleFonts.inter(
                                          fontSize: 12.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else
                              for (var i = 0; i < docs.length; i++) ...[
                                if (i > 0) const SizedBox(height: 10),
                                _DocumentCard(item: docs[i]),
                              ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SubPageTopBar(
              title: l10n.farmerDocumentsTitle,
              onBack: () => context.pop(),
            ),
          ),
        ],
      ),
    );
  }
}

class _FarmerDocumentItem {
  final String title;
  final String? url;
  final String? fileName;
  final IconData icon;

  const _FarmerDocumentItem({
    required this.title,
    required this.url,
    required this.fileName,
    required this.icon,
  });

  bool get hasFile => url != null && url!.trim().isNotEmpty;
}

class _DocumentCard extends StatelessWidget {
  final _FarmerDocumentItem item;

  const _DocumentCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;
    final hasFile = item.hasFile;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: hasFile
            ? cs.primary.withValues(alpha: 0.04)
            : cs.surfaceContainerHighest.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(
          color: hasFile
              ? cs.primary.withValues(alpha: 0.18)
              : cs.outline.withValues(alpha: 0.14),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: hasFile
                  ? cs.primary.withValues(alpha: 0.12)
                  : cs.outline.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppConstants.radiusSm),
            ),
            child: Icon(
              item.icon,
              size: 20,
              color: hasFile ? cs.primary : cs.outline,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hasFile
                      ? (item.fileName?.trim().isNotEmpty == true
                            ? item.fileName!
                            : item.title)
                      : l10n.farmerDocumentsMissing,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: hasFile ? cs.onSurfaceVariant : cs.outline,
                  ),
                ),
              ],
            ),
          ),
          if (hasFile) ...[
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () => MembershipDocumentService.openPreview(
                context,
                title: item.title,
                url: item.url,
                fileName: item.fileName,
              ),
              icon: const Icon(Icons.visibility_outlined, size: 16),
              label: Text(l10n.appDocPreviewBtn),
            ),
          ],
        ],
      ),
    );
  }
}
