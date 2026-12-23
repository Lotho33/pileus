import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../../core/motion.dart';
import '../bloc/auth_bloc.dart';
import '../../../shared/utils/back_dispatch.dart';
import '../bloc/auth_event.dart';
import '../bloc/auth_state.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/db/models/local_profile.dart';
import '../../../core/di/injection.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/utils/image_sizing.dart';
import '../../../shared/widgets/avatar_picker_dialog.dart';
import '../../../shared/widgets/default_avatars.dart';
import '../../../shared/widgets/on_screen_keyboard.dart';
import '../../../shared/widgets/pileus_spinner.dart';
import '../../../shared/widgets/settings/dialog_action_button.dart';
import '../../../shared/widgets/tv_focusable.dart';
import 'widgets/profile_pin_dialog.dart';
import '../../../shared/widgets/profile_avatar_cache.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

class ProfileSelectionScreen extends StatefulWidget {
  const ProfileSelectionScreen({super.key});

  @override
  State<ProfileSelectionScreen> createState() => _ProfileSelectionScreenState();
}

class _ProfileSelectionScreenState extends State<ProfileSelectionScreen> {
  List<LocalProfile> _lastProfiles = [];

  // Dedupes _maybeOpenPinDialog between the two paths that can trigger it
  // (see initState's doc) so the same occurrence never opens the dialog
  // twice — set the instant a profileId is handled, not on the dialog's own
  // completion, since a cancel (unlocked == false) must not re-trigger it on
  // the next rebuild either.
  String? _handledPinProfileId;

  @override
  void initState() {
    super.initState();
    // BlocConsumer's `listener` only fires for emissions AFTER this screen
    // starts listening — it never replays whatever the bloc's state already
    // was the moment this screen mounted. That's exactly the common case
    // here: main.dart's app-level listener is what actually reacted to
    // ProfileSelectionRequired(openPinForProfileId: ...) and navigated to
    // /profiles in the first place (both for AuthBloc._onAppStarted's cold-
    // start gating and a ProfileLockedEvent bounce from deep inside the
    // app) — by the time *this* widget's own listener attaches, that
    // emission is already old news. Reading the bloc's current state
    // directly here is what actually catches it; the listener below only
    // covers a state change that happens while this screen stays mounted.
    final state = getIt<AuthBloc>().state;
    if (state is ProfileSelectionRequired) {
      _lastProfiles = state.profiles;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeOpenPinDialog(context, state);
      });
    }
  }

  Future<void> _maybeOpenPinDialog(
      BuildContext context, ProfileSelectionRequired state) async {
    final pinFor = state.openPinForProfileId;
    if (pinFor == null || pinFor == _handledPinProfileId) return;
    _handledPinProfileId = pinFor;
    final profile =
        state.profiles.where((p) => p.profileId == pinFor).firstOrNull;
    if (profile == null) return;
    final unlocked = await showProfileUnlockDialog(context,
        profileId: profile.profileId, profileName: profile.profileName);
    if (unlocked && context.mounted) {
      context.read<AuthBloc>().add(SelectProfileEvent(profile.profileId));
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<AuthBloc, AuthState>(
      listener: (context, state) {
        if (state is AuthenticatedState) {
          context.go('/home');
        } else if (state is AuthError) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(state.message), backgroundColor: Colors.red),
          );
        } else if (state is ProfileSelectionRequired) {
          _lastProfiles = state.profiles;
          _maybeOpenPinDialog(context, state);
        }
      },
      builder: (context, state) {
        if (state is ProfileSelectionRequired) _lastProfiles = state.profiles;
        if (_lastProfiles.isNotEmpty || state is ProfileSelectionRequired) {
          return _ProfileSelectionView(profiles: _lastProfiles);
        }
        return Scaffold(
          backgroundColor: const Color(0xFF0D0D1A),
          body: Center(
              child: PileusSpinner(
                  size: AppScale.spinnerL(context),
                  color: const Color(0xFF7C6AF7))),
        );
      },
    );
  }
}

class _ProfileSelectionView extends StatefulWidget {
  final List<LocalProfile> profiles;
  const _ProfileSelectionView({required this.profiles});

  @override
  State<_ProfileSelectionView> createState() => _ProfileSelectionViewState();
}

class _ProfileSelectionViewState extends State<_ProfileSelectionView> {
  int _focusedIndex = 0;
  List<FocusNode> _fns = [];
  // Escape hatch for the case none of the local profiles can actually be
  // reached from here — every one of them PIN-protected and locked, with
  // no "change server" anywhere on this screen to back out of that and
  // connect to a different Mycelium instead. Desktop/mobile have the same
  // gap on their own profile-selection screen (unlike the pairing screen,
  // which already has "Cambia server" on all 3 platforms).
  final _changeServerFn = FocusNode();

  void _rebuildFns(int count) {
    for (final f in _fns) {
      f.dispose();
    }
    _fns = List.generate(count + 1, (_) => FocusNode());
  }

  @override
  void initState() {
    super.initState();
    _rebuildFns(widget.profiles.length);
    // The row's highlight follows _focusedIndex, which stays put while
    // "Cambia server" has focus (↑ goes back there): repaint so the card
    // drops its highlight meanwhile — only one thing looks focused.
    _changeServerFn.addListener(_onChangeServerFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fns.isNotEmpty) _fns[0].requestFocus();
    });
  }

  void _onChangeServerFocus() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_ProfileSelectionView old) {
    super.didUpdateWidget(old);
    if (old.profiles.length != widget.profiles.length) {
      // A profile just created: focus lands on it (OK enters it), as on
      // Vega. Otherwise (one removed) back to the first.
      final known = {for (final p in old.profiles) p.profileId};
      final added =
          widget.profiles.indexWhere((p) => !known.contains(p.profileId));
      final target = added >= 0 ? added : 0;
      setState(() {
        _focusedIndex = target;
        _rebuildFns(widget.profiles.length);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _fns.length > target) _fns[target].requestFocus();
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  @override
  void dispose() {
    for (final f in _fns) {
      f.dispose();
    }
    _changeServerFn.removeListener(_onChangeServerFocus);
    _changeServerFn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width > 900;
    // Responsive card size: ~10% of screen width, clamped 110–154 px
    final cardSize = (size.width * 0.10).clamp(110.0, 154.0);

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
            event.logicalKey == LogicalKeyboardKey.arrowRight) {
          final last = _fns.length - 1;
          final next = event.logicalKey == LogicalKeyboardKey.arrowLeft
              ? (_focusedIndex > 0 ? _focusedIndex - 1 : last)
              : (_focusedIndex < last ? _focusedIndex + 1 : 0);
          setState(() => _focusedIndex = next);
          _fns[next].requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _changeServerFn.requestFocus();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.goBack) {
          if (context.canPop()) {
            if (consumeBackEvent()) context.pop();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0D0D1A),
        body: Stack(
          children: [
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment(0, -0.6),
                    radius: 1.2,
                    colors: [Color(0x337C6AF7), Color(0x000D0D1A)],
                  ),
                ),
              ),
            ),
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Chi sta guardando?',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: AppScale.title(context),
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                    ),
                  ),
                  SizedBox(height: AppScale.space(context, 64.8)),
                  // The window on the Linux/X11 dev target can still be
                  // settling into its final (fullscreen) geometry a frame or
                  // two after Flutter's first paint — see
                  // _enterNativeFullscreen() in main.dart — which briefly
                  // reports a smaller MediaQuery size before snapping to the
                  // real one. cardSize derives straight from that size, so
                  // the avatars and the add-profile card (same cardSize)
                  // used to visibly "pop" to their final size. Tweening the
                  // value itself smooths that out regardless of what causes
                  // cardSize to change, rather than chasing the window
                  // manager's timing.
                  TweenAnimationBuilder<double>(
                    duration: motionDuration(const Duration(milliseconds: 350)),
                    curve: Curves.easeOut,
                    tween: Tween<double>(end: cardSize),
                    builder: (context, animatedCardSize, _) => _ProfileRow(
                      profiles: widget.profiles,
                      fns: _fns,
                      focusedIndex:
                          _changeServerFn.hasFocus ? -1 : _focusedIndex,
                      onFocused: (i) => setState(() => _focusedIndex = i),
                      isWide: isWide,
                      cardSize: animatedCardSize,
                    ),
                  ),
                  SizedBox(height: AppScale.space(context, 32)),
                  TvFocusable(
                    focusNode: _changeServerFn,
                    onActivate: () =>
                        context.read<AuthBloc>().add(const ChangeServerEvent()),
                    onUp: () => _fns[_focusedIndex].requestFocus(),
                    builder: (context, focused) => Text(
                      'Cambia server',
                      style: TextStyle(
                        color: focused ? Colors.white : Colors.white38,
                        fontSize: AppScale.caption(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which accent a profile's tile gets: a 31-multiplier hash of its name in
/// 32-bit signed arithmetic — the same as pileus-vega (ProfilesScreen.tsx
/// accentFor), so a profile has one color everywhere. String.hashCode was
/// not that: it differs between the VM and the web, and across Dart
/// releases.
int profileAccentIndex(String name, int count) {
  var h = 0;
  for (final r in name.runes) {
    h = (h * 31 + r).toSigned(32);
  }
  return h.abs() % count;
}

// ─── Profile row ──────────────────────────────────────────────────────────────

class _ProfileRow extends StatelessWidget {
  final List<LocalProfile> profiles;
  final List<FocusNode> fns;
  final int focusedIndex;
  final void Function(int) onFocused;
  final bool isWide;
  final double cardSize;

  const _ProfileRow({
    required this.profiles,
    required this.fns,
    required this.focusedIndex,
    required this.onFocused,
    required this.isWide,
    required this.cardSize,
  });

  @override
  Widget build(BuildContext context) {
    final cards = <Widget>[
      ...profiles.asMap().entries.map((e) => _ProfileCard(
            profile: e.value,
            focusNode: fns[e.key],
            focused: focusedIndex == e.key,
            onFocused: () => onFocused(e.key),
            onSelect: () => _selectProfile(context, e.value),
            cardSize: cardSize,
          )),
      _AddProfileCard(
        focusNode: fns[profiles.length],
        focused: focusedIndex == profiles.length,
        onFocused: () => onFocused(profiles.length),
        cardSize: cardSize,
      ),
    ];

    final wrapGap = AppScale.space(context, isWide ? 40 : 24);
    return Wrap(
      spacing: wrapGap,
      runSpacing: wrapGap,
      alignment: WrapAlignment.center,
      children: cards,
    );
  }
}

/// A profile that's `pinProtected && !unlocked` (see LocalProfile's doc)
/// gets the PIN dialog first — SelectProfileEvent only ever fires once
/// either that succeeds, or the profile didn't need it in the first place.
Future<void> _selectProfile(BuildContext context, LocalProfile profile) async {
  if (profile.pinProtected && !profile.unlocked) {
    final unlocked = await showProfileUnlockDialog(context,
        profileId: profile.profileId, profileName: profile.profileName);
    if (!unlocked || !context.mounted) return;
  }
  if (context.mounted) {
    context.read<AuthBloc>().add(SelectProfileEvent(profile.profileId));
  }
}

// ─── Profile card ─────────────────────────────────────────────────────────────

class _ProfileCard extends StatelessWidget {
  final LocalProfile profile;
  final FocusNode focusNode;
  final bool focused;
  final VoidCallback onFocused;
  final VoidCallback onSelect;
  final double cardSize;

  const _ProfileCard({
    required this.profile,
    required this.focusNode,
    required this.focused,
    required this.onFocused,
    required this.onSelect,
    required this.cardSize,
  });

  @override
  Widget build(BuildContext context) {
    final colors = [
      const Color(0xFF7C6AF7),
      const Color(0xFF4FC3F7),
      const Color(0xFFE040FB),
      const Color(0xFF26A69A),
      const Color(0xFFEF5350),
    ];
    final accent =
        colors[profileAccentIndex(profile.profileName, colors.length)];

    return Focus(
      focusNode: focusNode,
      onFocusChange: (v) {
        if (v) onFocused();
      },
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: onSelect,
        child: AnimatedScale(
          scale: focused ? AppScale.focusScaleCard : 1.0,
          duration: AppScale.focusDuration,
          curve: AppScale.focusCurve,
          child: SizedBox(
            width: cardSize + 6,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedContainer(
                      duration: AppScale.focusDuration,
                      curve: AppScale.focusCurve,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: focused ? accent : Colors.transparent,
                          width: 3,
                        ),
                        boxShadow: focused
                            ? AppScale.focusGlow(accent, alpha: 0.5, blur: 24)
                            : [],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(13),
                        child: isDefaultAvatarUrl(profile.avatarUrl)
                            ? DefaultAvatarView(
                                index: defaultAvatarIndex(profile.avatarUrl),
                                size: cardSize)
                            : profile.avatarUrl.isNotEmpty
                                ? CachedNetworkImage(
                                    // Web-only, no-op on every other platform — see image_sizing.dart's
                                    // "ImageRenderMethodForWeb.HttpGet" section for why every
                                    // CachedNetworkImage call site in the app sets this.
                                    imageRenderMethodForWeb:
                                        ImageRenderMethodForWeb.HttpGet,
                                    imageUrl: profile.avatarUrl,
                                    cacheManager: profileAvatarCache,
                                    cacheKey: profileAvatarCacheKey(
                                        profile.avatarUrl),
                                    width: cardSize,
                                    height: cardSize,
                                    fit: BoxFit.cover,
                                    memCacheWidth:
                                        cacheWidthFor(context, cardSize),
                                    fadeInDuration: Duration.zero,
                                    // Neutral, not the initial: for the instant
                                    // the picture takes to come off disk the
                                    // initial read as a different avatar.
                                    placeholder: (_, __) => SizedBox(
                                      width: cardSize,
                                      height: cardSize,
                                      child: const ColoredBox(
                                          color: AppTheme.surface2),
                                    ),
                                    errorWidget: (_, __, ___) =>
                                        _AvatarFallback(
                                      name: profile.profileName,
                                      accent: accent,
                                      size: cardSize,
                                    ),
                                  )
                                : _AvatarFallback(
                                    name: profile.profileName,
                                    accent: accent,
                                    size: cardSize),
                      ),
                    ),
                    // PIN lock badge — pinProtected && !unlocked, see
                    // LocalProfile's doc. Bottom-right, matching how a
                    // streaming-app profile picker usually marks a
                    // restricted/locked profile without hiding the avatar.
                    if (profile.pinProtected && !profile.unlocked)
                      Positioned(
                        right: -4,
                        bottom: -4,
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: const Color(0xFF1C1C2E),
                            border:
                                Border.all(color: Colors.white24, width: 1.5),
                          ),
                          child: const Icon(Icons.lock,
                              size: 16, color: Colors.white70),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  profile.profileName,
                  style: TextStyle(
                    color: focused ? Colors.white : Colors.white70,
                    fontSize: AppScale.caption(context),
                    fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AvatarFallback extends StatelessWidget {
  final String name;
  final Color accent;
  final double size;
  const _AvatarFallback(
      {required this.name, required this.accent, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.8),
            accent.withValues(alpha: 0.3)
          ],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

// ─── Add profile card ─────────────────────────────────────────────────────────

class _AddProfileCard extends StatelessWidget {
  final FocusNode focusNode;
  final bool focused;
  final VoidCallback onFocused;
  final double cardSize;

  const _AddProfileCard({
    required this.focusNode,
    required this.focused,
    required this.onFocused,
    required this.cardSize,
  });

  Future<void> _showDialog(BuildContext context) async {
    final name = await showDialog<String>(
      animationStyle: AppScale.dialogAnimation,
      context: context,
      builder: (ctx) => const _AddProfileDialog(),
    );
    if (name == null || !context.mounted) return;
    // Second step: initial (preselected) or a built-in avatar. Back cancels
    // the creation, like "Annulla" on the name dialog.
    final avatarUrl = await showAvatarPicker(context,
        title: 'Avatar di $name', initialName: name);
    if (avatarUrl == null || !context.mounted) return;
    context
        .read<AuthBloc>()
        .add(CreateProfileEvent(name: name, avatarUrl: avatarUrl));
  }

  @override
  Widget build(BuildContext context) {
    // Highlight is driven by the parent's `focused` flag (derived from
    // _focusedIndex), NOT by this widget's own FocusNode state — same as
    // _ProfileCard. After the "add profile" dialog closes, Flutter restores
    // keyboard focus to this card's node for a beat before the post-frame
    // requestFocus() moves it onto the freshly created profile; if the
    // highlight followed the real focus node it would light up here at the
    // same time as profile 0, so both cards looked selected and it wasn't
    // clear which one Select would hit.
    return TvFocusable(
      focusNode: focusNode,
      onFocusChange: (v) {
        if (v) onFocused();
      },
      onActivate: () => _showDialog(context),
      builder: (context, _) => AnimatedScale(
        scale: focused ? AppScale.focusScaleCard : 1.0,
        duration: AppScale.focusDuration,
        curve: AppScale.focusCurve,
        child: SizedBox(
          width: cardSize + 6,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: AppScale.focusDuration,
                curve: AppScale.focusCurve,
                width: cardSize,
                height: cardSize,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: focused ? Colors.white : Colors.white24,
                    width: 3,
                  ),
                  color: Colors.white.withValues(alpha: focused ? 0.08 : 0.04),
                ),
                child: Icon(
                  Icons.add_rounded,
                  color: focused ? Colors.white : Colors.white38,
                  size: cardSize * 0.35,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Aggiungi profilo',
                style: TextStyle(
                  color: focused ? Colors.white : Colors.white38,
                  fontSize: AppScale.caption(context),
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Add profile dialog ───────────────────────────────────────────────────────

class _AddProfileDialog extends StatefulWidget {
  const _AddProfileDialog();

  @override
  State<_AddProfileDialog> createState() => _AddProfileDialogState();
}

class _AddProfileDialogState extends State<_AddProfileDialog> {
  final _nameCtrl = TextEditingController();
  final _nameFn = FocusNode();
  final _cancelFn = FocusNode();
  final _createFn = FocusNode();
  final _keyboardKey = GlobalKey<OnScreenKeyboardState>();

  @override
  void initState() {
    super.initState();
    // Was _nameFn (the name display field) — read-only, same reasoning as
    // settings_text_dialog.dart's own field: a remote has no physical
    // keyboard, typing only happens through OnScreenKeyboard below.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyboardKey.currentState?.firstFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _nameFn.dispose();
    _cancelFn.dispose();
    _createFn.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      // Same reasoning as initState: send the user back to the keyboard,
      // not the inert display field, so they can actually fix it.
      _keyboardKey.currentState?.firstFocusNode.requestFocus();
      return;
    }
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF1C1C2E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 64),
      child: TvFocusable(
        canRequestFocus: false,
        onEsc: () => Navigator.pop(context, null),
        builder: (context, _) => ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(32, 28, 32, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Nuovo profilo',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: AppScale.label(context),
                      fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 24),
                // Ancestor-only catcher — see server_discovery_screen.dart's
                // manual-address field for the same idiom. Was previously a
                // bare TextField with no D-pad-native way to type a name at
                // all.
                TvFocusable(
                  canRequestFocus: false,
                  onDown: () =>
                      _keyboardKey.currentState?.firstFocusNode.requestFocus(),
                  // Not OnScreenTextDisplay — this one's an underline +
                  // floating-label look, not the bordered-box style every
                  // other display field shares, so it's simpler replicated
                  // directly than bent into that widget's API. Same reason
                  // as OnScreenTextDisplay's own doc: a real EditableText
                  // (what used to be here) creates a DOM input a browser can
                  // attach an unwanted IME to on web — this is a plain Text,
                  // nothing for one to attach to.
                  builder: (context, _) => Focus(
                    focusNode: _nameFn,
                    child: ListenableBuilder(
                      listenable: _nameCtrl,
                      builder: (context, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Nome',
                              style: TextStyle(
                                  color: Colors.white54, fontSize: 12)),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.only(bottom: 6),
                            decoration: const BoxDecoration(
                              border: Border(
                                  bottom: BorderSide(color: Colors.white24)),
                            ),
                            child: Text(
                              _nameCtrl.text,
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: AppScale.caption(context)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                OnScreenKeyboard(
                  key: _keyboardKey,
                  controller: _nameCtrl,
                  // No "Invio" — the name is confirmed with the "Crea"
                  // button below. Space stays (names can have spaces).
                  showEnter: false,
                  onSubmit: _submit,
                  onNavigateUp: () => _nameFn.requestFocus(),
                  // Previously missing — the keyboard's own bottom row had
                  // nowhere to send focus on a Down press, so "Annulla"/"Crea"
                  // were unreachable by D-pad entirely.
                  onNavigateDown: () => _cancelFn.requestFocus(),
                ),
                const SizedBox(height: 28),
                Row(
                  children: [
                    Expanded(
                      child: DialogActionButton(
                        label: 'Annulla',
                        primary: false,
                        focusNode: _cancelFn,
                        onPressed: () => Navigator.pop(context, null),
                        onUp: () => _keyboardKey.currentState?.firstFocusNode
                            .requestFocus(),
                        onRight: () => _createFn.requestFocus(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DialogActionButton(
                        label: 'Crea',
                        primary: true,
                        focusNode: _createFn,
                        onPressed: _submit,
                        onUp: () => _keyboardKey.currentState?.firstFocusNode
                            .requestFocus(),
                        onLeft: () => _cancelFn.requestFocus(),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
