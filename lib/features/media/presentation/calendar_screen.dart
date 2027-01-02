import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/grpc/clients/media_client.dart'
    show CalendarEntry, CalendarResponse, CatalogItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/image_sizing.dart';
import '../../../shared/utils/held_glide.dart';
import '../../../shared/widgets/language_badge.dart';
import '../../../shared/widgets/open_catalog_item.dart';
import '../../../shared/widgets/plugin_filter.dart';
import '../../../shared/widgets/tv_back_button.dart';
import '../../../shared/widgets/tv_focusable.dart';
import '../calendar.dart';
import '../data/media_repository.dart';
import '../my_list.dart';
import '../plugin_filter.dart';

/// "Calendario": what comes out in the next [kCalendarDays] days, every
/// plugin together (like La mia lista), grouped by day. Filters: "Solo le
/// mie" (the series this profile follows, marked by the server) and one
/// plugin, both on what came back: a filter never asks again. One layout for every platform: rows are
/// D-pad stops on a TV and plain taps elsewhere.
///
/// [embedded]: a tab of the phone's bottom bar — no back button.
class CalendarScreen extends StatefulWidget {
  final bool embedded;

  /// At the sides, where the page has others beside it to line up with.
  final double? margin;

  /// Opens a live event: each shell has its own (the phone's sheet, the
  /// desktop's dialog); without one, the TV's D-pad popup.
  final void Function(BuildContext context, String pluginId, CatalogItem item)?
      openLive;

  /// Bumped by the phone's shell every time this tab is selected again:
  /// reloads the data without rebuilding the screen (see didUpdateWidget).
  final int reload;
  const CalendarScreen(
      {super.key,
      this.embedded = false,
      this.margin,
      this.reload = 0,
      this.openLive});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  final _repo = getIt<MediaRepository>();
  final _firstRowFn = FocusNode();
  final _mineFn = FocusNode();
  final _list = ScrollController();

  CalendarResponse? _data;
  Object? _error;
  bool _loading = false;
  bool _followedOnly = false;
  String _plugin = ''; // '' = every plugin
  PluginDirectory _dir = PluginDirectory.empty;
  // The last one, for the list shown at once: a hidden plugin's releases would
  // be there until ListPlugins answers.
  static (MediaRepository, String, PluginDirectory)? _lastDir;

  // The filters are remembered per profile (CalendarFilters).
  String get _profileId => getIt<AuthInterceptor>().profileId ?? '';

  void _saveFilters() {
    CalendarFilters(followedOnly: _followedOnly, plugin: _plugin)
        .write(getIt<SharedPreferences>(), _profileId)
        .catchError((_) {});
  }

  void _setPlugin(String p) {
    setState(() => _plugin = p);
    _saveFilters();
  }

  @override
  void initState() {
    super.initState();
    _firstRowFn.addListener(_showFirstDay);
    MyList.instance.addListener(_listChanged);
    MyList.instance.seriesSaved.addListener(_load);
    try {
      final f = CalendarFilters.read(getIt<SharedPreferences>(), _profileId);
      _followedOnly = f.followedOnly;
      _plugin = f.plugin;
    } catch (_) {}
    final profile = _profileId;
    if (_lastDir case (final repo, final id, final dir)
        when identical(repo, _repo) && id == profile) {
      _dir = dir;
    }
    _load();
    PluginDirectory.load(_repo).then((d) {
      if (!identical(d, PluginDirectory.empty)) _lastDir = (_repo, profile, d);
      if (!mounted) return;
      setState(() {
        _dir = d;
        // Hidden from the side menu since it was chosen: back to "Tutti".
        if (!d.shows(_plugin)) _plugin = '';
      });
    });
  }

  @override
  void didUpdateWidget(CalendarScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The shell reselects this tab without re-keying it, so the State (scroll
    // position, an answer in flight, the plugin directory) survives: a new
    // key would throw it away and load the plugin directory again — a
    // ListPlugins per visit that only feeds the plugin chip.
    if (widget.reload != oldWidget.reload) _load();
  }

  /// Back on the first row: its day too, which is no stop for the remote and
  /// stayed out of view above it.
  void _showFirstDay() {
    if (!_firstRowFn.hasFocus || !_list.hasClients) return;
    glideTo(_list, 0, far: double.infinity, ms: 200);
  }

  @override
  void dispose() {
    MyList.instance.removeListener(_listChanged);
    MyList.instance.seriesSaved.removeListener(_load);
    _list.dispose();
    _firstRowFn.dispose();
    _mineFn.dispose();
    super.dispose();
  }

  void _listChanged() {
    if (mounted) setState(() {});
  }

  /// Shows the last answer at once, if it is this profile's and today's, and
  /// asks for a new one under it.
  Future<void> _load() async {
    // Only the last request started may write its answer: a superseded one
    // was marked before the change that started the other.
    final token = ++_loadToken;
    setState(() {
      _data = _repo.lastCalendar(days: kCalendarDays);
      _loading = true;
      _error = null;
    });
    try {
      final r = await _repo.getCalendar(days: kCalendarDays);
      if (!mounted || token != _loadToken) return;
      setState(() {
        _data = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  int _loadToken = 0;

  void _toggleMine() {
    setState(() => _followedOnly = !_followedOnly);
    _saveFilters();
  }

  String _name(String pluginId) => _dir.name(pluginId);

  void _open(CalendarEntry e) {
    final target = calendarOpenTarget(e);
    if (target != null) {
      final openLive = widget.openLive;
      if (target.mediaType == 'live' && openLive != null) {
        openLive(context, e.pluginId, target);
      } else {
        openCatalogItem(context, e.pluginId, target);
      }
      return;
    }
    final day = calendarReleaseTime(e);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        content: Text(day == null
            ? 'Non ancora disponibile'
            : 'Previsto ${calendarDayLabel(day, DateTime.now()).toLowerCase()}'
                '${calendarTimeLabel(e).isEmpty ? '' : ' alle ${calendarTimeLabel(e)}'}: '
                'non ancora disponibile'),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // One unit for every platform: 1080p px scaled to the screen, kept
    // readable on a phone and not oversized on a big monitor.
    final u = (size.height / 1080).clamp(0.45, 0.75);
    final hPad = widget.margin ?? (size.width * 0.04).clamp(16.0, 72.0);

    final all = _data?.entries ?? const <CalendarEntry>[];
    final added = {
      for (final i in MyList.instance.items)
        if (i.mediaType == 'series') '${i.pluginId}|${i.mediaId}'
    };
    // A plugin hidden from the side menu is hidden here too.
    final entries = [
      for (final e in all)
        if (_dir.shows(e.pluginId) &&
            (_plugin.isEmpty || e.pluginId == _plugin) &&
            (!_followedOnly || calendarFollowed(e, added)))
          e
    ];
    // A phone: a "Solo seguite" switch and a plugin menu instead of the
    // row of chips (made for the D-pad, and too wide for a phone).
    final compact = size.width < 600;
    // Of the whole calendar, "Solo le mie" or not (a long watchlist needs the
    // choice as much), in the side menu's order; the remembered plugin stays a
    // choice even when nothing of it came back.
    final choices =
        _dir.choices({for (final e in all) e.pluginId}, remembered: _plugin);
    final days = groupCalendar(entries);
    final failed = _data?.failedPlugins ?? const <String>[];

    final header = Padding(
      padding: EdgeInsets.fromLTRB(hPad, 28 * u, hPad, 12 * u),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            if (!widget.embedded) ...[
              TvBackButton(
                onTap: () => context.pop(),
                onFocusDown: () => _mineFn.requestFocus(),
              ),
              SizedBox(width: 16 * u),
            ],
            Text('Calendario',
                style: TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 40 * u,
                    fontWeight: FontWeight.w800)),
          ]),
          SizedBox(height: 16 * u),
          if (compact)
            _PhoneFilters(
              followedOnly: _followedOnly,
              onFollowedOnly: (_) => _toggleMine(),
              plugin: _plugin,
              plugins: choices,
              name: _name,
              onPlugin: _setPlugin,
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              child: Row(children: [
                FilterChipButton(
                  u: u,
                  focusNode: _mineFn,
                  label: 'Solo le mie',
                  icon: _followedOnly
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  selected: _followedOnly,
                  onTap: _toggleMine,
                  onDown: () => _firstRowFn.requestFocus(),
                ),
                if (choices.length > 1 || _plugin.isNotEmpty) ...[
                  SizedBox(width: 20 * u),
                  ...pluginFilterChips(
                    u: u,
                    plugin: _plugin,
                    choices: choices,
                    name: _name,
                    onPlugin: _setPlugin,
                    onDown: () => _firstRowFn.requestFocus(),
                  ),
                ],
              ]),
            ),
        ],
      ),
    );

    Widget body;
    var problem = '';
    final code = _error is GrpcError ? (_error as GrpcError).code : null;
    final old = code == StatusCode.unimplemented;
    if (_error != null) {
      // DEADLINE_EXCEEDED is the client's own timeout and UNAVAILABLE a
      // connection that went away: neither message was written by the server
      // for display (see grpcMessage), so grpc-dart's English "Deadline
      // exceeded" would land here verbatim, saying nothing about the server.
      final slow =
          code == StatusCode.deadlineExceeded || code == StatusCode.unavailable;
      problem = old
          ? 'Questo server non ha ancora il calendario delle uscite.'
          : slow
              ? 'Il server non ha risposto in tempo.'
              : grpcMessage(_error!);
    }
    if (_loading && _data == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null && days.isEmpty) {
      body = _Message(
        u: u,
        text: problem,
        action: old ? null : 'Riprova',
        onAction: old ? null : _load,
      );
    } else if (days.isEmpty) {
      body = _Message(
        u: u,
        text: _followedOnly
            ? 'Nessuna uscita in arrivo per le serie che segui.'
            : 'Nessuna uscita nei prossimi giorni.',
      );
    } else {
      final now = DateTime.now();
      // A day, then its releases: widgets only for the ones on screen.
      final rows = <Object>[
        for (final d in days) ...[d.day, ...d.entries],
      ];
      Widget note(String text, EdgeInsets padding) => Padding(
            padding: padding,
            child: Text(text,
                style: TextStyle(color: AppTheme.textLow, fontSize: 20 * u)),
          );
      body = ListView.builder(
        controller: _list,
        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 40 * u),
        itemCount: rows.length + (failed.isEmpty ? 0 : 1),
        itemBuilder: (_, i) {
          if (i == rows.length) {
            return note('Non hanno risposto: ${failed.map(_name).join(', ')}.',
                EdgeInsets.only(top: 24 * u));
          }
          final row = rows[i];
          if (row is DateTime) {
            return Padding(
              padding: EdgeInsets.only(top: 20 * u, bottom: 10 * u),
              child: Text(calendarDayLabel(row, now),
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 28 * u,
                      fontWeight: FontWeight.w700)),
            );
          }
          final e = row as CalendarEntry;
          final first = i == 1; // under the first day
          return _Row(
            u: u,
            entry: e,
            followed: calendarFollowed(e, added),
            pluginName:
                _plugin.isEmpty && choices.length > 1 ? _name(e.pluginId) : '',
            focusNode: first ? _firstRowFn : null,
            autofocus: first,
            onUp: first ? () => _mineFn.requestFocus() : null,
            onTap: () => _open(e),
          );
        },
      );
      if (_error != null) {
        // The list is still the last one that came: said, not thrown away.
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            note('Elenco non aggiornato. $problem',
                EdgeInsets.fromLTRB(hPad, 0, hPad, 4 * u)),
            Expanded(child: body),
          ],
        );
      }
    }

    return TvFocusable(
      canRequestFocus: false,
      onEsc: widget.embedded ? null : () => context.pop(),
      builder: (context, _) => Scaffold(
        backgroundColor: AppTheme.bg,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [header, Expanded(child: body)],
          ),
        ),
      ),
    );
  }
}

/// The phone's filters: the plugin menu ("Tutti i plugin" or one) and the
/// "Solo seguite" switch on one line.
class _PhoneFilters extends StatelessWidget {
  final bool followedOnly;
  final ValueChanged<bool> onFollowedOnly;
  final String plugin;
  final List<String> plugins;
  final String Function(String pluginId) name;
  final ValueChanged<String> onPlugin;
  const _PhoneFilters({
    required this.followedOnly,
    required this.onFollowedOnly,
    required this.plugin,
    required this.plugins,
    required this.name,
    required this.onPlugin,
  });

  @override
  Widget build(BuildContext context) {
    // The menu takes what it needs (up to all the room left), the switch
    // stays at the right edge.
    return Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      if (plugins.length > 1 || plugin.isNotEmpty)
        Flexible(
          child: PluginFilterPill(
              plugin: plugin, plugins: plugins, name: name, onPlugin: onPlugin),
        ),
      if (plugins.length <= 1 && plugin.isEmpty) const Spacer(),
      const SizedBox(width: 12),
      Row(mainAxisSize: MainAxisSize.min, children: [
        const Text('Solo seguite',
            style: TextStyle(color: AppTheme.textMid, fontSize: 15)),
        const SizedBox(width: 4),
        Switch(
          value: followedOnly,
          activeThumbColor: AppTheme.textHigh,
          activeTrackColor: AppTheme.primary,
          // Off: the app's surfaces, not Material's white outline.
          inactiveThumbColor: AppTheme.textMid,
          inactiveTrackColor: AppTheme.surface2,
          trackOutlineColor: WidgetStateProperty.resolveWith((st) =>
              st.contains(WidgetState.selected)
                  ? AppTheme.primary
                  : AppTheme.border),
          onChanged: onFollowedOnly,
        ),
      ]),
    ]);
  }
}

class _Row extends StatelessWidget {
  final double u;
  final CalendarEntry entry;
  final bool followed;
  final String pluginName;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback? onUp;
  final VoidCallback onTap;
  const _Row({
    required this.u,
    required this.entry,
    required this.followed,
    required this.pluginName,
    required this.onTap,
    this.focusNode,
    this.autofocus = false,
    this.onUp,
  });

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final episode = calendarLandscapeThumb(e);
    // A phone: no time column (the time leads the small line) and
    // "Previsto" under the text instead of at the far right.
    final compact = MediaQuery.sizeOf(context).width < 600;
    // An episode's still is landscape; a film's poster portrait.
    final thumbH = (compact ? 84 : 96) * u;
    final thumbW = episode ? thumbH * 16 / 9 : thumbH * 2 / 3;
    final time = calendarTimeLabel(e);
    final sub = calendarSubtitle(e);
    final liveNow = calendarLiveNow(e);
    final dim = !e.available && !liveNow;
    final thumbUrl = calendarThumbUrl(e);
    // On air: "In diretta" in the live cards' red, where "Previsto" goes.
    final onAir = Container(
      padding: EdgeInsets.symmetric(horizontal: 14 * u, vertical: 6 * u),
      decoration: BoxDecoration(
        color: Colors.red,
        borderRadius: BorderRadius.circular(20 * u),
      ),
      child: Text('In diretta',
          style: TextStyle(
              color: Colors.white,
              fontSize: 19 * u,
              fontWeight: FontWeight.w700)),
    );
    final previsto = Container(
      padding: EdgeInsets.symmetric(horizontal: 14 * u, vertical: 6 * u),
      decoration: BoxDecoration(
        border: Border.all(color: AppTheme.textLow),
        borderRadius: BorderRadius.circular(20 * u),
      ),
      child: Text('Previsto',
          style: TextStyle(color: AppTheme.textMid, fontSize: 19 * u)),
    );
    // No announced hour: "In giornata" at the head of the small line (on
    // every layout), "--:--" where the hour would stand.
    final when = time.isEmpty ? kCalendarAllDayLabel : (compact ? time : '');
    final small =
        [when, sub, pluginName].where((s) => s.isNotEmpty).join('  ·  ');
    return Padding(
      padding: EdgeInsets.only(bottom: 10 * u),
      child: TvFocusable(
        focusNode: focusNode,
        autofocus: autofocus,
        onActivate: onTap,
        onUp: onUp,
        builder: (context, focused) => Container(
          padding: EdgeInsets.all(10 * u),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: focused ? 0.10 : 0.04),
            borderRadius: BorderRadius.circular(12 * u),
            border: Border.all(
                color: focused ? AppTheme.primary : Colors.transparent,
                width: 2),
          ),
          child: Row(children: [
            if (!compact)
              SizedBox(
                width: 110 * u,
                // Centred, one line: a larger text scale (web, desktop)
                // shrinks the hour rather than breaking it.
                child: Center(
                  // No announced hour: "--:--", dimmed, in the hour's place.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(time.isNotEmpty ? time : '--:--',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                            color: time.isNotEmpty
                                ? AppTheme.textMid
                                : AppTheme.textLow,
                            fontSize: 24 * u,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            // Drawn straight into a rounded box, dimmed by a colour filter
            // for "Previsto": no clip layer and no Opacity's offscreen layer
            // per row (weak TV GPUs pay for each, and most rows can be
            // "Previsto").
            SizedBox(
              width: thumbW,
              height: thumbH,
              child: thumbUrl.isEmpty
                  ? _thumbBox(u)
                  : CachedNetworkImage(
                      imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                      imageUrl: posterSrc(
                          thumbUrl, cacheWidthFor(context, thumbW),
                          proxy: true),
                      memCacheWidth: cacheWidthFor(context, thumbW),
                      fadeInDuration: Duration.zero,
                      imageBuilder: (_, image) => DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8 * u),
                          image: DecorationImage(
                            // imageBuilder receives the provider unwrapped:
                            // memCacheWidth applied only to the widget
                            // octo_image built and then threw away.
                            // Re-wrapping shares that ResizeImageKey, so the
                            // thumb is decoded once at cacheWidth instead of
                            // a second time at its native resolution.
                            image: ResizeImage.resizeIfNeeded(
                                cacheWidthFor(context, thumbW), null, image),
                            fit: BoxFit.cover,
                            colorFilter: dim
                                ? const ColorFilter.mode(
                                    Color(0x8C000000), BlendMode.srcATop)
                                : null,
                          ),
                        ),
                      ),
                      placeholder: (_, __) => _thumbBox(u),
                      errorWidget: (_, __, ___) => _thumbBox(u),
                    ),
            ),
            SizedBox(width: 18 * u),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    if (followed) ...[
                      Icon(Icons.bookmark_rounded,
                          size: 24 * u, color: AppTheme.primary),
                      SizedBox(width: 6 * u),
                    ],
                    Flexible(
                      child: Text(calendarTitle(e),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppTheme.textHigh,
                              fontSize: 26 * u,
                              fontWeight: FontWeight.w700)),
                    ),
                    // Which version comes out: sub and dub of the same title
                    // are separate releases (often minutes or episodes apart).
                    if (languageBadges(e.item.extra['lang'] ?? '')
                        .isNotEmpty) ...[
                      SizedBox(width: 10 * u),
                      LanguageBadgePill(lang: e.item.extra['lang'] ?? ''),
                    ],
                  ]),
                  if (small.isNotEmpty) ...[
                    SizedBox(height: 4 * u),
                    Text(
                      small,
                      maxLines: compact ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(color: AppTheme.textMid, fontSize: 21 * u),
                    ),
                  ],
                  if ((dim || liveNow) && compact) ...[
                    SizedBox(height: 8 * u),
                    liveNow ? onAir : previsto,
                  ],
                ],
              ),
            ),
            if ((dim || liveNow) && !compact) ...[
              SizedBox(width: 12 * u),
              liveNow ? onAir : previsto,
            ],
          ]),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final double u;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const _Message(
      {required this.u, required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.event_rounded, size: 56 * u, color: AppTheme.textLow),
          SizedBox(height: 14 * u),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMid, fontSize: 24 * u)),
          if (action != null) ...[
            SizedBox(height: 18 * u),
            FilterChipButton(
                u: u, label: action!, autofocus: true, onTap: onAction!),
          ],
        ]),
      );
}

/// A thumbnail's empty rounded box (no picture, loading or failed).
Widget _thumbBox(double u) => DecoratedBox(
      decoration: BoxDecoration(
        color: AppTheme.surface2,
        borderRadius: BorderRadius.circular(8 * u),
      ),
    );
