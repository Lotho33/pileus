import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/utils/svg_pad.dart';
import '../../../../core/motion.dart';
import '../../../../core/grpc/clients/media_client.dart' show PluginInfo;
import '../../../../core/di/injection.dart';
import '../../../../core/grpc/host_resolver.dart' show myceliumHttpBase;
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/media_type.dart';
import '../../../../shared/utils/time_format.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../audio/audio_controller.dart';
import '../../../audio/presentation/tv/tv_audio_pages.dart'
    show openTvNowPlaying;
import '../../bloc/plugin_bloc.dart';
import '../../bloc/plugin_event.dart';
import '../../my_list.dart';
import '../../plugin_kinds.dart';

// ── plugin display names & icons ───────────────────────────────────────────
// Public (not home_screen.dart-private) — used both by PluginNav below and
// by home_screen.dart itself for the quick-search panel's plugin name.

// assets/branding/pileus_wordmark.svg's own <svg viewBox> width/height.
const double _kWordmarkAspect = 1578.305115 / 708.277230;
// assets/branding/pileus_icon.svg's own <svg viewBox> width/height — same
// source splash_screen.dart's _kIconAspect uses.
const double _kIconAspect = 1516.099470 / 1229.844208;

/// Display name for a plugin. The server is authoritative — `PluginInfo.name`
/// comes from the manifest `name:` and every plugin sets it; the raw id is
/// only a last resort if a manifest somehow omits it. No per-plugin
/// hard-coding here: this widget knows nothing about which plugins exist.
String pluginLabel(PluginInfo p) => p.name.isNotEmpty ? p.name : p.pluginId;

/// The kinds a plugin can be of, in the order they are offered (the phone's
/// KindSelector, the TV menu's pill).
const pluginKindLabels = [
  (MediaKind.standard, 'Video'),
  (MediaKind.music, 'Musica'),
  (MediaKind.podcast, 'Podcast'),
];

IconData pluginKindIcon(MediaKind kind) => switch (kind) {
      MediaKind.music => Icons.music_note_rounded,
      MediaKind.podcast => Icons.podcasts_rounded,
      _ => Icons.movie_rounded,
    };

// Icon SVG bodies by plugin id. "" = the server has none (fall back to a
// glyph); a missing key = not known yet. Seeded from disk, so the side menu
// paints the real icons on the first frame after a launch instead of the
// generic glyph while they download.
final Map<String, String> _pluginSvgCache = {};

// Persisted across launches in SharedPreferences, like the home layout
// cache (MediaRepository's 'layoutcache:' rows): one key per plugin.
const _pluginIconPrefsPrefix = 'pluginicon:';

// One background revalidation per plugin per session, shared by every
// PluginIcon showing it: each awaits the same request.
final Map<String, Future<String?>> _pluginSvgFetches = {};

String? _diskPluginSvg(String pluginId) {
  try {
    return getIt<SharedPreferences>()
        .getString('$_pluginIconPrefsPrefix$pluginId');
  } catch (_) {
    return null; // prefs not registered (tests)
  }
}

void _storePluginSvg(String pluginId, String body) {
  try {
    final prefs = getIt<SharedPreferences>();
    final key = '$_pluginIconPrefsPrefix$pluginId';
    if (body.isEmpty) {
      prefs.remove(key);
    } else if (prefs.getString(key) != body) {
      prefs.setString(key, body);
    }
  } catch (_) {}
}

// Fetches the icon from the server: its body, "" when the server answers
// that the plugin has none, null when the request failed (keep what we have).
Future<String?> _fetchPluginSvg(String pluginId) async {
  final base = myceliumHttpBase();
  if (base == null) return null;
  try {
    final res = await http
        .get(Uri.parse('$base/plugin-icon/$pluginId'))
        .timeout(const Duration(seconds: 4));
    final ct = res.headers['content-type'] ?? '';
    if (res.statusCode == 200 && ct.contains('svg')) return res.body;
    if (res.statusCode == 404) return '';
  } catch (_) {
    // network/timeout: the cached icon stays
  }
  return null;
}

/// The plugin's branding icon for the side menu: the server-served SVG
/// (`GET /plugin-icon/{id}`), tinted to [color]; falls back to a Material glyph
/// while loading or when the server has none.
class PluginIcon extends StatefulWidget {
  final String pluginId;
  final double size;
  final Color color;
  const PluginIcon({
    super.key,
    required this.pluginId,
    required this.size,
    required this.color,
  });

  @override
  State<PluginIcon> createState() => PluginIconState();
}

class PluginIconState extends State<PluginIcon> {
  // null = deciding, "" = no icon, non-empty = svg body
  String? _body;
  String? get _svg => _body;
  set _svg(String? body) {
    _body = body;
    _padded = null;
  }

  /// The air around a logo, as a share of its side.
  static const _iconPad = 0.08;
  String? _padded;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(PluginIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The nav list is built positionally (no per-item keys), so reordering
    // the plugins hands this same element a different pluginId. Without
    // this, `_svg` kept the icon fetched for whoever used to sit in this
    // slot — the name updated, the icon didn't.
    if (oldWidget.pluginId != widget.pluginId) {
      _svg = null;
      _resolve();
    }
  }

  // Synchronous first: memory, then disk — no glyph flash on a launch when the
  // icon was seen before. Then one background check per session picks up an
  // icon the plugin changed (or a plugin that dropped its icon).
  void _resolve() {
    final id = widget.pluginId;
    var known = _pluginSvgCache[id];
    if (known == null) {
      known = _diskPluginSvg(id);
      if (known != null) _pluginSvgCache[id] = known;
    }
    _svg = known;
    _revalidate(id);
  }

  Future<void> _revalidate(String id) async {
    final body =
        await _pluginSvgFetches.putIfAbsent(id, () => _fetchPluginSvg(id));
    if (body == null) {
      // Request failed: keep the cached icon; with none, settle on the glyph
      // for now (a later launch retries).
      if (_pluginSvgCache[id] == null) _pluginSvgCache[id] = '';
      if (mounted && widget.pluginId == id && _svg == null) {
        setState(() => _svg = '');
      }
      return;
    }
    if (_pluginSvgCache[id] != body) {
      _pluginSvgCache[id] = body;
      _storePluginSvg(id, body);
    }
    if (mounted && widget.pluginId == id && _svg != body) {
      setState(() => _svg = body);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Shown only until the server's SVG (`GET /plugin-icon/{id}`, manifest
    // `icon:`) loads, or if a plugin ships none. Generic on purpose.
    final fallback = Icon(
      Icons.extension_rounded,
      size: widget.size,
      color: widget.color,
    );
    if (_svg == null || _svg!.isEmpty) return fallback;
    // As big as it was, with its air outside the box the row gives it.
    return Transform.scale(
      scale: 1 + 2 * _iconPad,
      child: SvgPicture.string(
        _padded ??= padSvg(_svg!, _iconPad),
        width: widget.size,
        height: widget.size,
        colorFilter: ColorFilter.mode(widget.color, BlendMode.srcIn),
        placeholderBuilder: (_) => fallback,
      ),
    );
  }
}

// ── plugin nav (side panel) ─────────────────────────────────────────────────
// Extracted from home_screen.dart — second piece split out per the design
// audit's file-size recommendation (§08), after HomeHeroBackground.

class PluginNav extends StatefulWidget {
  final List<PluginInfo> plugins;
  final int selectedIndex;
  final List<FocusNode> pluginFocusNodes;
  final ValueChanged<int> onPluginSelected;
  final ValueChanged<int> onPluginFocused;
  final VoidCallback onClose;

  /// Whether the menu is on screen: each time it opens, it shows the plugins
  /// of the open one's kind.
  final ValueListenable<bool> open;

  const PluginNav({
    super.key,
    required this.plugins,
    required this.selectedIndex,
    required this.pluginFocusNodes,
    required this.onPluginSelected,
    required this.onPluginFocused,
    required this.onClose,
    required this.open,
  });

  @override
  State<PluginNav> createState() => _PluginNavState();
}

class _PluginNavState extends State<PluginNav> with TickerProviderStateMixin {
  final FocusNode _settingsFn = FocusNode();
  final FocusNode _myListFn = FocusNode();
  final FocusNode _audioFn = FocusNode();
  final FocusNode _calendarFn = FocusNode();

  final FocusNode _kindsFn = FocusNode();

  // Picked on the pill; null: the open plugin's.
  MediaKind? _picked;
  // The last plugin opened of each kind, for as long as the home lives.
  final _lastOf = <MediaKind, String>{};
  // A held arrow's own repeats, no more often than this.
  Timer? _gap;
  bool _held = false;
  final _scroll = ScrollController();
  // Where the pill's white fill is, in places from the left, and how far in
  // the list of the picked kind has come (from the right, or the left).
  late final _fill = AnimationController(vsync: this, upperBound: 2);
  late final _enter = AnimationController(vsync: this, value: 1);
  int _fillTo = 0;
  bool _fromRight = true;
  // Rows out of view: above, below.
  final _more = ValueNotifier((false, false));

  PluginInfo get _opened =>
      widget.plugins[widget.selectedIndex.clamp(0, widget.plugins.length - 1)];

  List<MediaKind> get _kinds {
    final has = {for (final p in widget.plugins) PluginKinds.of(p)};
    return [
      for (final (kind, _) in pluginKindLabels)
        if (has.contains(kind)) kind
    ];
  }

  MediaKind get _kind {
    final picked = _picked;
    return picked != null && _kinds.contains(picked)
        ? picked
        : PluginKinds.of(_opened);
  }

  /// The plugins in the list, by their place among all.
  List<int> get _shown {
    final kind = _kind;
    return [
      for (var i = 0; i < widget.plugins.length; i++)
        if (PluginKinds.of(widget.plugins[i]) == kind) i
    ];
  }

  // Everything ↑/↓ go through, from the top. "In riproduzione" is there only
  // with something on, "La mia lista" on a server that has it.
  List<FocusNode> get _order => [
        if (_kinds.length > 1) _kindsFn,
        for (final i in _shown) widget.pluginFocusNodes[i],
        if (AudioController.instance.active) _audioFn,
        if (MyList.instance.supported) _myListFn,
        _calendarFn,
        _settingsFn,
      ];

  void _step(int by) {
    if (_kindsFn.hasFocus) {
      if (by > 0) _focusList();
      return;
    }
    final order = _order;
    final at = order.indexWhere((n) => n.hasFocus);
    final to = at + by;
    if (at >= 0 && to >= 0 && to < order.length) order[to].requestFocus();
  }

  void _up() => _press(-1);
  void _down() => _press(1);

  void _press(int by) {
    _held = false;
    _step(by);
  }

  /// From the pill: the open plugin if it is in the list, else the last one
  /// used of this kind, else the first.
  void _focusList() {
    final shown = _shown;
    int? at(String? id) {
      for (final i in shown) {
        if (widget.plugins[i].pluginId == id) return i;
      }
      return null;
    }

    final i = at(_opened.pluginId) ?? at(_lastOf[_kind]) ?? shown.first;
    widget.pluginFocusNodes[i].requestFocus();
  }

  // Changes the list only: no plugin is opened, no home is loaded.
  void _pick(MediaKind kind) {
    if (kind == _kind) return;
    final to = _kinds.indexOf(kind);
    final time = AppScale.motion(const Duration(milliseconds: 180));
    setState(() {
      _picked = kind;
      _fromRight = to > _fillTo;
    });
    // From wherever they are: quick presses don't queue up.
    _fillTo = to;
    _fill.animateTo(to.toDouble(), duration: time, curve: AppScale.focusCurve);
    _enter.value = 0;
    _enter.animateTo(1, duration: time, curve: AppScale.focusCurve);
  }

  void _pickNext(int by) {
    final kinds = _kinds;
    final to = kinds.indexOf(_kind) + by;
    if (to >= 0 && to < kinds.length) _pick(kinds[to]);
  }

  // A held arrow. Left to Flutter's own search by position, it could jump
  // from the last row in view to the entries below, past those still to be
  // scrolled to. ←/→ held do nothing more than the press did.
  KeyEventResult _onHeld(FocusNode _, KeyEvent e) {
    if (e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final by = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight => 0,
      _ => null,
    };
    if (by == null) return KeyEventResult.ignored;
    if (by != 0 && !(_gap?.isActive ?? false)) {
      _gap = Timer(const Duration(milliseconds: 90), () {});
      _held = true;
      _step(by);
    }
    return KeyEventResult.handled;
  }

  // How far the signs of more rows reach over the list.
  double get _edge => MediaQuery.sizeOf(context).height * (48.0 / 1080.0);

  bool _onScroll(Notification n) {
    final ScrollMetrics? m = switch (n) {
      ScrollMetricsNotification() => n.metrics,
      ScrollUpdateNotification() => n.metrics,
      _ => null,
    };
    if (m == null) return false;
    // Less than this is the margin of a row, not a row.
    final least = _edge / 6;
    _more.value = (m.extentBefore > least, m.extentAfter > least);
    // "In riproduzione" came in: the list got shorter over the focused row.
    if (n is ScrollMetricsNotification) {
      for (final node in widget.pluginFocusNodes) {
        if (node.hasFocus) _reveal(node, glide: false);
      }
    }
    return false;
  }

  // Scrolls only for a row out of view or under a sign of more rows: put at
  // the top every time, the list slid away from under the first ↓.
  void _reveal(FocusNode node, {required bool glide}) {
    final row = node.context;
    if (!mounted || row == null || !row.mounted || !_scroll.hasClients) return;
    final box = row.findRenderObject();
    final view = RenderAbstractViewport.maybeOf(box);
    if (box is! RenderBox || view == null) return;
    final at = _scroll.position;
    final top = view.getOffsetToReveal(box, 0).offset;
    final least = top + box.size.height + _edge - at.viewportDimension;
    final to = math
        .min(math.max(at.pixels, least), math.max(top - _edge, least))
        .clamp(at.minScrollExtent, at.maxScrollExtent);
    if ((to - at.pixels).abs() < 0.5) return;
    glide
        ? motionScrollTo(at, to,
            duration: const Duration(milliseconds: 200), curve: Curves.ease)
        : at.jumpTo(to);
  }

  void _onOpen() {
    if (!widget.open.value || _picked == null) return;
    setState(() => _picked = null);
    _placeFill();
  }

  // Without a glide: the menu opens, or a refresh changed the kinds.
  void _placeFill() {
    final to = math.max(0, _kinds.indexOf(_kind));
    if (to == _fillTo) return;
    _fillTo = to;
    _fill.value = to.toDouble();
    _enter.value = 1;
  }

  void _noteOpened() {
    if (widget.plugins.isEmpty) return;
    _lastOf[PluginKinds.of(_opened)] = _opened.pluginId;
  }

  @override
  void initState() {
    super.initState();
    widget.open.addListener(_onOpen);
    _noteOpened();
    if (widget.plugins.isNotEmpty) _placeFill();
  }

  @override
  void didUpdateWidget(PluginNav old) {
    super.didUpdateWidget(old);
    if (old.open != widget.open) {
      old.open.removeListener(_onOpen);
      widget.open.addListener(_onOpen);
    }
    _noteOpened();
    _placeFill();
    // A refresh can take the focused row (now of another kind) or the pill
    // out of the menu, or give the rows new nodes (a plugin more or less):
    // the keys would go nowhere.
    final order = _order;
    final renewed = widget.open.value &&
        old.pluginFocusNodes != widget.pluginFocusNodes &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        !order.any((n) => n.hasFocus);
    if (renewed ||
        [_kindsFn, ...widget.pluginFocusNodes]
            .any((n) => n.hasFocus && !order.contains(n))) {
      _focusList();
    }
  }

  @override
  void dispose() {
    widget.open.removeListener(_onOpen);
    _gap?.cancel();
    _fill.dispose();
    _enter.dispose();
    _scroll.dispose();
    _more.dispose();
    _kindsFn.dispose();
    _settingsFn.dispose();
    _myListFn.dispose();
    _audioFn.dispose();
    _calendarFn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Color(0xF2141428), Color(0xD8141428)],
        ),
      ),
      // Width comes from the AnimatedPositioned this is embedded in (see
      // _HomeViewState.build()) — a single panel now, no need for the
      // ClipRect+double-AnimatedPositioned slide trick the old main/sub
      // layout required.
      child: SafeArea(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onHeld,
          child: _buildMainPanel(context),
        ),
      ),
    );
  }

  Widget _buildMainPanel(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    final kinds = _kinds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: sh * (48.0 / 1080.0)),
        Padding(
          padding: EdgeInsets.symmetric(
              horizontal: sh * (32.0 / 1080.0), vertical: sh * (4.0 / 1080.0)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              SvgPicture.asset(
                'assets/branding/pileus_icon.svg',
                height: sh * 0.075,
                width: sh * 0.075 * _kIconAspect,
                colorFilter:
                    const ColorFilter.mode(AppTheme.textHigh, BlendMode.srcIn),
              ),
              SizedBox(width: sh * (10.0 / 1080.0)),
              SvgPicture.asset(
                'assets/branding/pileus_wordmark.svg',
                height: sh * 0.075,
                width: sh * 0.075 * _kWordmarkAspect,
                colorFilter:
                    const ColorFilter.mode(AppTheme.textHigh, BlendMode.srcIn),
              ),
            ],
          ),
        ),
        SizedBox(height: sh * (16.0 / 1080.0)),
        if (kinds.length > 1)
          _KindPill(
            kinds: kinds,
            selected: _kind,
            fill: _fill,
            focusNode: _kindsFn,
            onPick: (kind) {
              _pick(kind);
              // By mouse: the row that had the focus may be gone.
              _kindsFn.requestFocus();
            },
            onEnter: _focusList,
            onLeft: () => _pickNext(-1),
            onRight: () => _pickNext(1),
            onEsc: widget.onClose,
          ),
        Expanded(
          // A Column, every row built: a lazy list has no node to focus for
          // the rows out of view. Each scrolls itself into view when it gets
          // the focus (see _PluginNavItemState). The entries below stay
          // pinned to the bottom.
          child: _MoreRows(
            more: _more,
            edge: _edge,
            child: ClipRect(
              child: _Entering(
                at: _enter,
                fromRight: _fromRight,
                child: NotificationListener<Notification>(
                  onNotification: _onScroll,
                  child: SingleChildScrollView(
                    key: ValueKey(_kind),
                    controller: _scroll,
                    child: Column(
                      children: [
                        for (final i in _shown)
                          _PluginNavItem(
                            plugin: widget.plugins[i],
                            isSelected: i == widget.selectedIndex,
                            focusNode: widget.pluginFocusNodes[i],
                            onTap: () => widget.onPluginSelected(i),
                            onFocused: () => widget.onPluginFocused(i),
                            // A glide per step lags behind a held arrow.
                            onReveal: (node) => _reveal(node, glide: !_held),
                            onFocusUp: _up,
                            onFocusDown: _down,
                            onNavigateRight: widget.onClose,
                            onNavigateLeft: widget.onClose,
                            onEsc: widget.onClose,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const Divider(color: AppTheme.border, height: 1),
        ValueListenableBuilder(
          valueListenable: AudioController.instance.nowPlaying,
          builder: (context, now, _) => now.$1 == null
              ? const SizedBox.shrink()
              : _NavAction(
                  icon: Icons.graphic_eq_rounded,
                  label: 'In riproduzione',
                  focusNode: _audioFn,
                  onTap: () => openTvNowPlaying(context),
                  onFocusUp: _up,
                  onFocusDown: _down,
                  onNavigateRight: widget.onClose,
                  onEsc: widget.onClose,
                ),
        ),
        // Profilo folded into Impostazioni; "Esci" moved there too, so this
        // panel is now just plugin switching + one way into settings.
        ListenableBuilder(
          listenable: MyList.instance,
          builder: (context, _) => !MyList.instance.supported
              ? const SizedBox.shrink()
              : _NavAction(
                  icon: Icons.bookmark_rounded,
                  label: 'La mia lista',
                  focusNode: _myListFn,
                  onTap: () => context.push('/mylist'),
                  onFocusUp: _up,
                  onFocusDown: _down,
                  onNavigateRight: widget.onClose,
                  onEsc: widget.onClose,
                ),
        ),
        _NavAction(
          icon: Icons.event_rounded,
          label: 'Calendario',
          focusNode: _calendarFn,
          onTap: () => context.push('/calendar'),
          onFocusUp: _up,
          onFocusDown: _down,
          onNavigateRight: widget.onClose,
          onEsc: widget.onClose,
        ),
        _NavAction(
          icon: Icons.settings_rounded,
          label: 'Impostazioni',
          focusNode: _settingsFn,
          onTap: () {
            // Impostazioni > Plugin runs its own PluginBloc instance (factory
            // in injection.dart) — a reorder committed there never reaches
            // this screen's instance on its own. Force a silent catch-up
            // refresh once the user comes back.
            final pluginBloc = context.read<PluginBloc>();
            context.push('/settings').then((_) {
              pluginBloc.add(const RefreshPluginsEvent());
            });
          },
          onFocusUp: _up,
          onFocusDown: _down,
          onNavigateRight: widget.onClose,
          onEsc: widget.onClose,
        ),
        SizedBox(height: sh * (24.0 / 1080.0)),
      ],
    );
  }
}

// ── kinds pill ─────────────────────────────────────────────────────────────

/// Video · Musica · Podcast at the top of the menu: one stop for the focus,
/// ←/→ change the kind. The picked one is filled in white, the focus is the
/// violet border of the rows.
class _KindPill extends StatelessWidget {
  final List<MediaKind> kinds;
  final MediaKind selected;

  /// Where the white fill is, in places from the left.
  final Animation<double> fill;
  final FocusNode focusNode;
  final ValueChanged<MediaKind> onPick;
  final VoidCallback onEnter;
  final VoidCallback onLeft;
  final VoidCallback onRight;
  final VoidCallback onEsc;

  const _KindPill({
    required this.kinds,
    required this.selected,
    required this.fill,
    required this.focusNode,
    required this.onPick,
    required this.onEnter,
    required this.onLeft,
    required this.onRight,
    required this.onEsc,
  });

  @override
  Widget build(BuildContext context) {
    final s = MediaQuery.sizeOf(context).height / 1080.0;
    final style = DefaultTextStyle.of(context)
        .style
        .merge(TextStyle(fontSize: 22 * s, fontWeight: FontWeight.w700));
    final labels = [
      for (final (kind, label) in pluginKindLabels)
        if (kinds.contains(kind)) (kind, label)
    ];
    return TvFocusable(
      focusNode: focusNode,
      semanticLabel: labels.firstWhere((l) => l.$1 == selected).$2,
      onActivate: onEnter,
      onUp: () {},
      onDown: onEnter,
      onLeft: onLeft,
      onRight: onRight,
      onEsc: onEsc,
      builder: (context, focused) => AnimatedContainer(
        duration: AppScale.motion(const Duration(milliseconds: 180)),
        margin: EdgeInsets.fromLTRB(16 * s, 4 * s, 16 * s, 12 * s),
        padding: EdgeInsets.all(4 * s),
        decoration: BoxDecoration(
          color: focused
              ? AppTheme.primary.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: focused ? AppTheme.primary : AppTheme.border, width: 2),
        ),
        child: LayoutBuilder(builder: (context, box) {
          final widths = <double>[];
          for (final (_, label) in labels) {
            final p = TextPainter(
              text: TextSpan(text: label, style: style),
              textDirection: TextDirection.ltr,
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout();
            widths.add(p.width.ceilToDouble() + 1);
            p.dispose();
          }
          // The words always whole: less room around them first, then no
          // icons, and only then all of it smaller.
          final n = labels.length;
          final text = widths.reduce((a, b) => a + b);
          final icon = 26 * s, gap = 6 * s, least = 7 * s;
          double around(double used) => (box.maxWidth - used) / (2 * n);
          final withIcons = around(text + n * (icon + gap));
          final icons = withIcons >= least;
          final pad = math.max(icons ? withIcons : around(text), least);
          final places = <(double, double)>[];
          var x = 0.0;
          for (final w in widths) {
            final all = w + 2 * pad + (icons ? icon + gap : 0);
            places.add((x, all));
            x += all;
          }
          Widget row(Color ink, {required bool taps}) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < n; i++)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: taps ? () => onPick(labels[i].$1) : null,
                      child: Container(
                        width: places[i].$2,
                        padding: EdgeInsets.symmetric(vertical: 12 * s),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (icons) ...[
                              Icon(pluginKindIcon(labels[i].$1),
                                  size: icon, color: ink),
                              SizedBox(width: gap),
                            ],
                            Text(labels[i].$2,
                                maxLines: 1,
                                softWrap: false,
                                style: style.copyWith(color: ink)),
                          ],
                        ),
                      ),
                    ),
                ],
              );
          // The white fill with the dark words on it, over the light ones and
          // cut to where it has got to: painting alone, no layout.
          return RepaintBoundary(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Stack(children: [
                row(AppTheme.textHigh, taps: true),
                Positioned.fill(
                  child: IgnorePointer(
                    child: ClipRRect(
                      clipper: _FillClipper(fill, places),
                      child: ColoredBox(
                        color: AppTheme.textHigh,
                        child: row(AppTheme.bg, taps: false),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          );
        }),
      ),
    );
  }
}

class _FillClipper extends CustomClipper<RRect> {
  final Animation<double> at;

  /// Left edge and width of each kind.
  final List<(double, double)> places;
  _FillClipper(this.at, this.places) : super(reclip: at);

  @override
  RRect getClip(Size size) {
    final last = places.length - 1;
    final v = at.value.clamp(0.0, last.toDouble());
    final (x0, w0) = places[v.floor()];
    final (x1, w1) = places[v.ceil()];
    final t = v - v.floor();
    return RRect.fromRectAndRadius(
        Rect.fromLTWH(x0 + (x1 - x0) * t, 0, w0 + (w1 - w0) * t, size.height),
        const Radius.circular(10));
  }

  @override
  bool shouldReclip(_FillClipper old) =>
      old.at != at || !listEquals(old.places, places);
}

/// The list of the kind just picked, on its way in: moved and faded as one
/// picture.
class _Entering extends StatelessWidget {
  final Animation<double> at;
  final bool fromRight;
  final Widget child;
  const _Entering(
      {required this.at, required this.fromRight, required this.child});

  @override
  Widget build(BuildContext context) => SlideTransition(
        position: at.drive(Tween(
            begin: Offset(fromRight ? 0.12 : -0.12, 0), end: Offset.zero)),
        child: FadeTransition(
          opacity: at,
          child: RepaintBoundary(child: child),
        ),
      );
}

/// The list with a fade and a small arrow over the edge past which there are
/// more rows. Drawn over it: no height taken, no focus.
class _MoreRows extends StatelessWidget {
  final ValueNotifier<(bool, bool)> more;
  final double edge;
  final Widget child;
  const _MoreRows(
      {required this.more, required this.edge, required this.child});

  Widget _sign({required bool up, required bool shown}) => Positioned(
        left: 0,
        right: 0,
        top: up ? 0 : null,
        bottom: up ? null : 0,
        height: edge,
        child: IgnorePointer(
          child: AnimatedOpacity(
            key: ValueKey(up ? 'more-above' : 'more-below'),
            opacity: shown ? 1 : 0,
            duration: AppScale.motion(const Duration(milliseconds: 180)),
            curve: AppScale.focusCurve,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: up ? Alignment.bottomCenter : Alignment.topCenter,
                  end: up ? Alignment.topCenter : Alignment.bottomCenter,
                  colors: const [Color(0x00141428), Color(0xF2141428)],
                ),
              ),
              child: Align(
                alignment: up ? Alignment.topCenter : Alignment.bottomCenter,
                child: Icon(
                    up
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: edge * 0.75,
                    color: AppTheme.textHigh),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          child,
          ValueListenableBuilder(
            valueListenable: more,
            builder: (_, value, __) => Stack(children: [
              _sign(up: true, shown: value.$1),
              _sign(up: false, shown: value.$2),
            ]),
          ),
        ],
      );
}

// ── plugin nav item ────────────────────────────────────────────────────────

class _PluginNavItem extends StatefulWidget {
  final PluginInfo plugin;
  final bool isSelected;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final VoidCallback onFocused;
  final ValueChanged<FocusNode> onReveal;
  final VoidCallback? onFocusUp;
  final VoidCallback? onFocusDown;
  final VoidCallback? onNavigateRight;
  final VoidCallback? onNavigateLeft;
  final VoidCallback? onEsc;

  const _PluginNavItem({
    required this.plugin,
    required this.isSelected,
    required this.focusNode,
    required this.onTap,
    required this.onFocused,
    required this.onReveal,
    this.onFocusUp,
    this.onFocusDown,
    this.onNavigateRight,
    this.onNavigateLeft,
    this.onEsc,
  });

  @override
  State<_PluginNavItem> createState() => _PluginNavItemState();
}

class _PluginNavItemState extends State<_PluginNavItem> {
  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    return TvFocusable(
      focusNode: widget.focusNode,
      onFocusChange: (v) {
        // Guard + defer: this fires from a FocusNode listener, which can run
        // while the panel is being torn down (Esc / dpad-left / picking a
        // plugin all remove it). Calling Scrollable.ensureVisible then does
        // Scrollable.maybeOf(context) → registers this element as a
        // dependent of a _ScrollableScope that's already unmounting, which
        // trips `assert(_dependents.isEmpty)` in framework.dart. context.mounted
        // is false once the element leaves the active tree; the post-frame
        // hop also lets any in-flight teardown settle first.
        if (!v || !context.mounted) return;
        widget.onFocused();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!context.mounted) return;
          widget.onReveal(widget.focusNode);
        });
      },
      onActivate: widget.onTap,
      onUp: widget.onFocusUp,
      onDown: widget.onFocusDown,
      onLeft: widget.onNavigateLeft,
      onRight: widget.onNavigateRight,
      onEsc: widget.onEsc ?? widget.onNavigateLeft,
      builder: (context, focused) {
        final active = widget.isSelected || focused;
        return AnimatedContainer(
          duration: AppScale.motion(const Duration(milliseconds: 180)),
          margin: EdgeInsets.symmetric(
              horizontal: sh * (16.0 / 1080.0), vertical: sh * (4.0 / 1080.0)),
          padding: EdgeInsets.symmetric(
              horizontal: sh * (24.0 / 1080.0), vertical: sh * (20.0 / 1080.0)),
          decoration: BoxDecoration(
            // The border is the focus's alone: on the page being shown too it
            // looked like a second focus, stronger than the real one.
            color: focused
                ? AppTheme.primary.withValues(alpha: 0.2)
                : widget.isSelected
                    ? AppTheme.primary.withValues(alpha: 0.12)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: focused ? AppTheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(
            children: [
              PluginIcon(
                pluginId: widget.plugin.pluginId,
                size: AppScale.iconL(context),
                color: active
                    ? AppTheme.textHigh
                    : AppTheme.textHigh.withValues(alpha: 0.45),
              ),
              SizedBox(width: sh * (16.0 / 1080.0)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      pluginLabel(widget.plugin),
                      style: TextStyle(
                        color: active
                            ? AppTheme.textHigh
                            : AppTheme.textHigh.withValues(alpha: 0.6),
                        fontSize: AppScale.label(context),
                        fontWeight: widget.isSelected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (widget.plugin.needsConfig ||
                        !widget.plugin.reachable ||
                        widget.plugin.statusLabel.isNotEmpty)
                      const SizedBox(height: 3),
                    PluginStatusIndicator(plugin: widget.plugin),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ── status badge ─────────────────────────────────────────────────────────

/// Small colored status pill for a [PluginInfo] — "config richiesta",
/// "non raggiungibile", or a self-reported error/syncing status. Renders
/// nothing if the plugin has nothing to report.
///
/// Used here (the home side-nav) AND by plugin_settings_screen.dart — that
/// screen used to show none of this despite already loading the same data,
/// while a stale comment claimed it did. One shared widget instead of two
/// copies of this cascade drifting apart.
class PluginStatusIndicator extends StatelessWidget {
  final PluginInfo plugin;
  const PluginStatusIndicator({super.key, required this.plugin});

  @override
  Widget build(BuildContext context) {
    if (plugin.needsConfig) {
      return const _StatusBadge(
          label: 'config richiesta', color: Color(0xFFf59e0b));
    }
    // reachable is the automatic "the backend actually answered a liveness
    // check recently" signal — separate from statusLabel (self-reported by
    // the plugin, e.g. "syncing" during an import) and specifically meant to
    // catch the case statusLabel can't: a plugin that's gone quiet (process
    // died, gRPC channel stuck, repeated background task failures) without
    // ever self-reporting an error, so statusLabel is still whatever it last
    // successfully reported. Takes priority over statusLabel for exactly
    // that reason.
    if (!plugin.reachable) {
      return _StatusBadge(
          label: 'non raggiungibile · ultimo contatto: '
              '${lastSeenLabel(plugin.lastOkUnix.toInt())}',
          color: const Color(0xFFef4444));
    }
    if (plugin.statusLabel == 'error') {
      return _StatusBadge(
          label:
              plugin.statusDetail.isNotEmpty ? plugin.statusDetail : 'errore',
          color: const Color(0xFFef4444));
    }
    if (plugin.statusLabel == 'syncing') {
      return _StatusBadge(
          label: plugin.statusDetail.isNotEmpty
              ? plugin.statusDetail
              : 'sincronizzazione…',
          color: const Color(0xFF38bdf8));
    }
    return const SizedBox.shrink();
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  const _StatusBadge({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    final fs = (sh * (13.2 / 1080.0)).clamp(8.0, 34.5);
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: sh * (6.0 / 1080.0), vertical: sh * (2.0 / 1080.0)),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
            color: AppTheme.textHigh,
            fontSize: fs,
            fontWeight: FontWeight.w700),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

// ── nav action ───────────────────────────────────────────────────────────

class _NavAction extends StatefulWidget {
  final IconData icon;
  final String label;
  final FocusNode focusNode;
  final VoidCallback? onTap;
  final VoidCallback? onFocusUp;
  final VoidCallback? onFocusDown;
  final VoidCallback? onNavigateRight;
  final VoidCallback? onEsc;

  const _NavAction({
    required this.icon,
    required this.label,
    required this.focusNode,
    this.onTap,
    this.onFocusUp,
    this.onFocusDown,
    this.onNavigateRight,
    this.onEsc,
  });

  @override
  State<_NavAction> createState() => _NavActionState();
}

class _NavActionState extends State<_NavAction> {
  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    return TvFocusable(
      focusNode: widget.focusNode,
      onActivate: widget.onTap,
      onUp: widget.onFocusUp,
      onDown: widget.onFocusDown,
      onRight: widget.onNavigateRight,
      onEsc: widget.onEsc,
      builder: (context, focused) => AnimatedContainer(
        duration: AppScale.motion(const Duration(milliseconds: 180)),
        margin: EdgeInsets.symmetric(
            horizontal: sh * (16.0 / 1080.0), vertical: sh * (4.0 / 1080.0)),
        padding: EdgeInsets.symmetric(
            horizontal: sh * (24.0 / 1080.0), vertical: sh * (20.0 / 1080.0)),
        // Same violet focus treatment as the plugin rows above.
        decoration: BoxDecoration(
          color: focused
              ? AppTheme.primary.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: focused ? AppTheme.primary : Colors.transparent,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Icon(widget.icon,
                size: AppScale.iconL(context),
                color: focused
                    ? AppTheme.textHigh
                    : AppTheme.textHigh.withValues(alpha: 0.55)),
            SizedBox(width: sh * (20.0 / 1080.0)),
            Expanded(
              child: Text(widget.label,
                  style: TextStyle(
                    color: focused
                        ? AppTheme.textHigh
                        : AppTheme.textHigh.withValues(alpha: 0.55),
                    fontSize: sh * 0.0238,
                  ),
                  overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}
