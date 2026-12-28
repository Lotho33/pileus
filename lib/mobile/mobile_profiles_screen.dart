import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/motion.dart';
import '../core/db/models/local_profile.dart';
import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/auth/bloc/auth_state.dart';
import '../features/auth/presentation/profile_selection_screen.dart'
    show profileAccentIndex;
import '../shared/widgets/avatar_picker_dialog.dart';
import '../shared/widgets/default_avatars.dart';
import '../shared/widgets/native_pin_dialogs.dart';
import '../shared/widgets/text_prompt_dialog.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import '../shared/utils/tap_guard.dart';
import '../shared/widgets/profile_avatar_cache.dart';
import 'widgets/press_scale.dart';

/// Phone/tablet profile picker (native app and the web app on a touch
/// screen): tap an avatar to enter, "+" to create one (system keyboard
/// dialog). Centred like the TV's, big tiles, a spinner on the one entering.
class MobileProfilesScreen extends StatefulWidget {
  const MobileProfilesScreen({super.key});

  @override
  State<MobileProfilesScreen> createState() => _MobileProfilesScreenState();
}

class _MobileProfilesScreenState extends State<MobileProfilesScreen> {
  List<LocalProfile> _profiles = const [];
  // Dedupes _maybeOpenPinDialog between initState and the BlocListener below
  // — see initState's doc for why both exist.
  String? _handledPinProfileId;
  // Entering a profile (prefs/profile sync) can take a moment on a slow
  // link — show it, instead of a screen that looks like it ignored the tap.
  bool _entering = false;
  // The profile being entered: a spinner on its tile, the others dimmed.
  String? _enteringId;

  @override
  void initState() {
    super.initState();
    // BlocListener's `listener` only fires for emissions AFTER this screen
    // starts listening, never the one already current when it mounted —
    // and that's exactly the common case for openPinForProfileId: the app-
    // level listener (mobile_app.dart) is what reacted to it and navigated
    // here in the first place. Reading the bloc's current state directly
    // is what actually catches it.
    final s = getIt<AuthBloc>().state;
    if (s is ProfileSelectionRequired) {
      _profiles = s.profiles;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeOpenPinDialog(s);
      });
    }
  }

  Future<void> _create() async {
    if (!TapGuard.acquire()) return; // double tap — see tap_guard.dart
    final name = await showTextPrompt(
      context,
      title: 'Nuovo profilo',
      hint: 'Nome',
      confirmLabel: 'Crea',
    );
    if (name == null || name.isEmpty || !mounted) return;
    // Second step: initial (preselected) or a built-in avatar. Dismissing
    // it cancels the creation, like "Annulla" on the name prompt.
    final avatarUrl = await showAvatarPicker(context,
        title: 'Avatar di $name', initialName: name, tileSize: 64);
    if (avatarUrl == null) return;
    getIt<AuthBloc>().add(CreateProfileEvent(name: name, avatarUrl: avatarUrl));
  }

  // Same as _selectProfile in profile_selection_screen.dart (TV) — a
  // pinProtected && !unlocked profile gets the PIN dialog first.
  Future<void> _select(LocalProfile profile) async {
    if (profile.pinProtected && !profile.unlocked) {
      final unlocked = await showNativePinUnlockDialog(context,
          profileId: profile.profileId, profileName: profile.profileName);
      if (!unlocked || !mounted) return;
    }
    setState(() {
      _entering = true;
      _enteringId = profile.profileId;
    });
    getIt<AuthBloc>().add(SelectProfileEvent(profile.profileId));
  }

  // Runs once per emitted state, unlike a builder — the auto-open case: see
  // profile_selection_screen.dart's _maybeOpenPinDialog for the full
  // rationale (a remembered default that couldn't auto-enter, or a mid-
  // session ProfileLockedEvent bounce).
  Future<void> _maybeOpenPinDialog(ProfileSelectionRequired state) async {
    final pinFor = state.openPinForProfileId;
    if (pinFor == null || pinFor == _handledPinProfileId) return;
    _handledPinProfileId = pinFor;
    final profile =
        state.profiles.where((p) => p.profileId == pinFor).firstOrNull;
    if (profile == null) return;
    final unlocked = await showNativePinUnlockDialog(context,
        profileId: profile.profileId, profileName: profile.profileName);
    if (unlocked && mounted) {
      getIt<AuthBloc>().add(SelectProfileEvent(profile.profileId));
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<AuthBloc, AuthState>(
      bloc: getIt<AuthBloc>(),
      listener: (context, state) {
        if (state is! AuthLoading && _entering) {
          setState(() {
            _entering = false;
            _enteringId = null;
          });
        }
        if (state is ProfileSelectionRequired) {
          setState(() => _profiles = state.profiles);
          _maybeOpenPinDialog(state);
        } else if (state is AuthError) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(state.message),
            behavior: SnackBarBehavior.floating,
          ));
        }
      },
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: Stack(
          // The page as wide as the screen: left loose, it shrinks to its
          // widest child and everything sits off-centre to the left.
          fit: StackFit.expand,
          children: [
            // The TV picker's glow, toned down for a phone: a soft accent
            // light behind the title instead of a flat page.
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(0, -0.55),
                    radius: 0.9,
                    colors: [Color(0x332F2A5E), Color(0x00000000)],
                  ),
                ),
              ),
            ),
            SafeArea(child: LayoutBuilder(builder: _content)),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, BoxConstraints c) {
    // Two big tiles a row on a phone, more on a tablet or in landscape;
    // the row is centred whatever the count.
    const gap = 20.0;
    final avail = (c.maxWidth - 48).clamp(0.0, 720.0);
    final cols = avail < 420 ? 2 : (avail < 620 ? 3 : 4);
    final tile = ((avail - gap * (cols - 1)) / cols).clamp(96.0, 160.0);
    return SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: c.maxHeight),
        // Logo on top, "Cambia server" at the bottom, the picker centred in
        // between; scrolls once the profiles don't fit.
        child: IntrinsicHeight(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
            child: Column(
              children: [
                SvgPicture.asset(
                  'assets/branding/pileus_wordmark.svg',
                  height: 26,
                  colorFilter: const ColorFilter.mode(
                      AppTheme.textHigh, BlendMode.srcIn),
                ),
                const Spacer(),
                const SizedBox(height: 32),
                const Text(
                  'Chi sta guardando?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 32),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: gap,
                  runSpacing: 24,
                  children: [
                    for (final p in _profiles)
                      _ProfileTile(
                        profile: p,
                        size: tile,
                        entering: _enteringId == p.profileId,
                        dimmed:
                            _enteringId != null && _enteringId != p.profileId,
                        onTap: _entering ? null : () => _select(p),
                      ),
                    _AddTile(size: tile, onTap: _entering ? null : _create),
                  ],
                ),
                const SizedBox(height: 32),
                const Spacer(),
                // Escape hatch for the case none of the local profiles can
                // actually be reached from here — every one of them
                // PIN-protected and locked, with no way to back out and
                // connect to a different Mycelium instead.
                TextButton.icon(
                  onPressed: () =>
                      getIt<AuthBloc>().add(const ChangeServerEvent()),
                  style:
                      TextButton.styleFrom(foregroundColor: AppTheme.textMid),
                  icon: const Icon(Icons.dns_outlined, size: 18),
                  label: const Text('Cambia server'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileTile extends StatelessWidget {
  final LocalProfile profile;
  final double size;
  final bool entering;
  final bool dimmed;
  final VoidCallback? onTap;
  const _ProfileTile({
    required this.profile,
    required this.size,
    required this.entering,
    required this.dimmed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.14);
    return AnimatedOpacity(
      opacity: dimmed ? 0.35 : 1,
      duration: motionDuration(const Duration(milliseconds: 200)),
      child: PressScale(
        onTap: onTap,
        child: SizedBox(
          width: size,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: size,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        boxShadow: const [
                          BoxShadow(
                              color: Color(0x66000000),
                              blurRadius: 16,
                              offset: Offset(0, 6)),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: radius,
                        child: _avatar(),
                      ),
                    ),
                    if (entering)
                      ClipRRect(
                        borderRadius: radius,
                        child: const ColoredBox(
                          color: Color(0x88000000),
                          child: Center(
                            child: SizedBox.square(
                              dimension: 28,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.5, color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    if (profile.pinProtected && !profile.unlocked)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black54,
                          ),
                          child: const Icon(Icons.lock_rounded,
                              size: 15, color: Colors.white),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                profile.profileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: AppTheme.textHigh,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _avatar() {
    if (isDefaultAvatarUrl(profile.avatarUrl)) {
      return DefaultAvatarView(
        index: defaultAvatarIndex(profile.avatarUrl),
        size: size,
      );
    }
    if (profile.avatarUrl.isEmpty) return _initial();
    return CachedNetworkImage(
      // Web-only, no-op on every other platform — see image_sizing.dart's
      // "ImageRenderMethodForWeb.HttpGet" section for why every
      // CachedNetworkImage call site in the app sets this.
      imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
      imageUrl: profile.avatarUrl,
      cacheManager: profileAvatarCache,
      cacheKey: profileAvatarCacheKey(profile.avatarUrl),
      memCacheWidth: 320,
      fit: BoxFit.cover,
      placeholder: (_, __) => const ColoredBox(color: AppTheme.surface2),
      errorWidget: (_, __, ___) => _initial(),
    );
  }

  /// The TV picker's fallback: the name's initial on the profile's accent
  /// (same colour as on the TV and Vega), never an empty square.
  Widget _initial() {
    const colors = [
      Color(0xFF7C6AF7),
      Color(0xFF4FC3F7),
      Color(0xFFE040FB),
      Color(0xFF26A69A),
      Color(0xFFEF5350),
    ];
    final accent =
        colors[profileAccentIndex(profile.profileName, colors.length)];
    final name = profile.profileName.trim();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.8),
            accent.withValues(alpha: 0.3),
          ],
        ),
      ),
      child: Center(
        child: Text(
          name.isNotEmpty ? name.characters.first.toUpperCase() : '?',
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.42,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _AddTile extends StatelessWidget {
  final double size;
  final VoidCallback? onTap;
  const _AddTile({required this.size, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return PressScale(
      onTap: onTap,
      child: SizedBox(
        width: size,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: size,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(size * 0.14),
                  border: Border.all(color: AppTheme.border, width: 1.5),
                ),
                child: Icon(Icons.add_rounded,
                    color: AppTheme.textMid, size: size * 0.32),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Aggiungi profilo',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textMid, fontSize: 15),
            ),
          ],
        ),
      ),
    );
  }
}
