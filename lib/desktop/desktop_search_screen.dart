import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/voice_search.dart';
import '../shared/widgets/voice_search_flow.dart';
import '../core/di/injection.dart';
import '../core/grpc/clients/media_client.dart' show PluginInfo, SearchFilter;
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/media/bloc/discovery_bloc.dart';
import '../features/media/bloc/discovery_event.dart';
import '../features/media/bloc/discovery_state.dart';
import '../core/utils/media_type.dart';
import '../features/audio/presentation/audio_library.dart'
    show AudioSearchResults;
import '../features/audio/presentation/audio_widgets.dart'
    show AudioRowsSkeleton;
import '../features/media/paging.dart';
import '../features/media/plugin_kinds.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/bloc/plugin_state.dart';
import '../features/media/data/media_repository.dart';
import '../features/media/data/recent_searches.dart';
import '../features/media/data/search_filters_loader.dart';
import '../features/media/presentation/widgets/plugin_nav.dart'
    show pluginLabel;
import '../shared/widgets/filter_sheet.dart';
import '../shared/widgets/recent_searches_list.dart';
import '../shared/widgets/skeleton.dart';
import '../shared/responsive.dart';
import 'widgets/desktop_card.dart';
import 'widgets/desktop_top_bar.dart';
import '../shared/sdui/sdui_parser.dart' show resultsAreLive;

const _kMinLen = 2;

/// The plugin the search pane shows: the one already picked in it
/// ([current]), else the home's ([home]), else the first ready one.
@visibleForTesting
PluginInfo? resolveSearchPlugin(List<PluginInfo> plugins,
    {String? current, String? home}) {
  if (plugins.isEmpty) return null;
  for (final id in [current, home]) {
    if (id == null) continue;
    for (final p in plugins) {
      if (p.pluginId == id) return p;
    }
  }
  return plugins.firstWhere((p) => p.isReady, orElse: () => plugins.first);
}

/// Desktop search pane: a wide search field + plugin selector + filter
/// sheet, results in a responsive grid.
class DesktopSearchScreen extends StatefulWidget {
  /// Whether this section is on screen (desktop_shell.dart's IndexedStack
  /// keeps it alive while hidden) — see SearchFiltersLoader.setVisible.
  final bool visible;

  /// The plugin the home is showing (the shell's rail selection). Search
  /// starts there and follows it whenever it changes; the dropdown still
  /// picks another one for this pane alone.
  final String? homePluginId;

  /// The computer app: songs and episodes as rows, as on the phone; the
  /// cursor in the field whenever the section is chosen.
  final bool app;

  /// Goes up each time the section is chosen from the menu, also when it is
  /// the one already on screen.
  final int visit;

  const DesktopSearchScreen(
      {super.key,
      this.visible = true,
      this.homePluginId,
      this.app = false,
      this.visit = 0});

  @override
  State<DesktopSearchScreen> createState() => _DesktopSearchScreenState();
}

class _DesktopSearchScreenState extends State<DesktopSearchScreen> {
  late final DiscoveryBloc _bloc;
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  // Pagination — see mobile_search_screen.dart's identical
  // field for the full reasoning: LoadMoreSearchEvent existed (TV already
  // wired it up) but nothing on desktop/web ever dispatched it, so results
  // were silently capped at the first page.
  final _scrollCtrl = ScrollController();

  String? _pluginId;
  String _submitted = '';
  // See SearchFiltersLoader — same retrying loader as mobile/TV.
  late final _filtersLoader = SearchFiltersLoader(getIt<MediaRepository>())
    ..addListener(_onFiltersChanged);
  List<SearchFilter> get _filters => _filtersLoader.filters;
  final Map<String, String> _active = {};
  // Live-as-you-type search, matching TV's quick-search/search screens —
  // same 350ms debounce as those and as the mobile search screen.
  Timer? _debounce;
  static const _debounceDelay = Duration(milliseconds: 350);

  // The microphone: on the web where the browser recognizes speech
  // (voice_search_web.dart); never on Linux/Windows.
  bool _voice = false;
  Future<void> _listen() async {
    final text = await voiceSearch(context);
    if (!mounted || text == null) return;
    _ctrl.text = text;
    _recent.submit(_pluginId ?? '', text);
    _run();
  }

  @override
  void initState() {
    super.initState();
    VoiceSearch.available().then((v) {
      if (mounted && v) setState(() => _voice = true);
    });
    _bloc = DiscoveryBloc(
      getIt<MediaRepository>(),
      onSessionExpired: () =>
          getIt<AuthBloc>().add(const SessionExpiredEvent()),
      onProfileLocked: dispatchProfileLocked,
    );
    _scrollCtrl.addListener(_onScroll);
    _filtersLoader.setVisible(widget.visible);
    _recentSub = _bloc.stream.listen((s) {
      if (s is DiscoveryLoaded && s.searchQuery.isNotEmpty) {
        _recent.settled(s.pluginId, s.searchQuery,
            hasResults: s.items.isNotEmpty);
      }
    });
  }

  // "Ricerche recenti": a query is kept once it settles on results (see
  // RecentSearchRecorder).
  final _recent = RecentSearchRecorder();
  StreamSubscription<DiscoveryState>? _recentSub;

  @override
  void didUpdateWidget(DesktopSearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _filtersLoader.setVisible(widget.visible);
    if (widget.app) {
      if (widget.visible && widget.visit != oldWidget.visit) {
        // After the frame: an audio page closing over this one gives the focus
        // back too.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.visible) _focus.requestFocus();
        });
      } else if (oldWidget.visible && !widget.visible) {
        // The pane stays alive: hidden, the field would still be typed into,
        // and keep the space bar from the player.
        _focus.unfocus();
      }
    }
    final home = widget.homePluginId;
    if (home != null && home != oldWidget.homePluginId) {
      // Already rebuilding: no setState needed.
      _applyPlugin(home);
    }
  }

  void _onFiltersChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _recentSub?.cancel();
    _recent.dispose();
    _filtersLoader.dispose();
    _debounce?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _ctrl.dispose();
    _focus.dispose();
    _bloc.close();
    super.dispose();
  }

  // See mobile_search_screen.dart's identical method — same trigger, same
  // reasoning.
  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final s = _bloc.state;
    if (s is! DiscoveryLoaded || !canAutoLoadMore(s)) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 600) {
      _bloc.add(const LoadMoreSearchEvent());
    }
  }

  List<PluginInfo> _pluginsOf(PluginState s) =>
      s is PluginsLoaded ? s.plugins : const [];

  PluginInfo? _resolve(List<PluginInfo> plugins) {
    final found = resolveSearchPlugin(plugins,
        current: _pluginId, home: widget.homePluginId);
    if (found != null && found.pluginId != _pluginId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pluginId != found.pluginId) {
          _switchPlugin(found.pluginId);
        }
      });
    }
    return found;
  }

  void _switchPlugin(String id) {
    if (id == _pluginId) return;
    setState(() => _applyPlugin(id));
  }

  void _applyPlugin(String id) {
    if (id == _pluginId) return;
    _pluginId = id;
    _active.clear();
    _submitted = '';
    _ctrl.clear();
    _bloc.add(const ClearSearchEvent());
    _filtersLoader.setPlugin(id);
  }

  /// [unfocus] dismisses the field's focus — right for an explicit submit/
  /// clear/filter change, wrong for a live-as-you-type call.
  void _run({bool unfocus = true}) {
    _debounce?.cancel();
    final q = _ctrl.text.trim();
    final id = _pluginId;
    if (id == null) return;
    if (q.length < _kMinLen && _active.isEmpty) {
      if (_submitted.isNotEmpty) {
        setState(() => _submitted = '');
        _bloc.add(const ClearSearchEvent());
      }
      return;
    }
    if (unfocus) _focus.unfocus();
    setState(() => _submitted = q.isEmpty ? '·' : q);
    _bloc.add(
        SearchRequestEvent(pluginId: id, query: q, filters: Map.of(_active)));
  }

  void _onQueryChanged(String _) {
    _recent.typing();
    _debounce?.cancel();
    _debounce = Timer(_debounceDelay, () {
      if (mounted) _run(unfocus: false);
    });
  }

  static const _supportedFilterTypes = {
    'select',
    'multiselect',
    'bool',
    'number',
    'range',
  };

  /// Opens the filter sheet; while the filters are missing (loading or the
  /// last attempt failed) a click retries right away — see
  /// mobile_search_screen.dart's identical method.
  Future<void> _openFilters() async {
    if (_pluginId == null) return;
    if (!_filtersLoader.hasFilters) {
      await _filtersLoader.retryNow();
      if (!mounted) return;
    }
    if (!_filters.any((f) => _supportedFilterTypes.contains(f.type))) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_filtersLoader.status == FiltersStatus.error
            ? 'Filtri non disponibili al momento: riprovo in automatico.'
            : 'Questo plugin non ha filtri di ricerca.'),
      ));
      return;
    }
    final result = await showFilterSheet(context,
        filters: _filters, active: _active, centered: true);
    if (result == null || !mounted) return;
    setState(() => _active
      ..clear()
      ..addAll(result));
    _run();
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<PluginBloc, PluginState>(
      builder: (context, ps) {
        final plugins = _pluginsOf(ps);
        final active = _resolve(plugins);
        final hasFilters =
            _filters.any((f) => _supportedFilterTypes.contains(f.type));
        // Off once the plugin is known to have none (live, music, podcasts);
        // still on while loading or after an error: a tap retries.
        final canFilter = active != null &&
            (hasFilters ||
                (!_filtersLoader.hasFilters && !_filtersLoader.saidNone));

        return ResponsiveBuilder(
          builder: (context, bp, _) {
            final gutter = widget.app ? DesktopTopBar.edge : bp.gutter;
            return Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 20, gutter, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: _SearchField(
                            controller: _ctrl,
                            focusNode: _focus,
                            hint: active != null
                                ? 'Cerca in ${pluginLabel(active)}'
                                : 'Cerca…',
                            onChanged: _onQueryChanged,
                            onSubmit: () {
                              _recent.submit(_pluginId ?? '', _ctrl.text);
                              _run();
                            },
                            onVoice: _voice ? _listen : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (plugins.length > 1)
                        _PluginDropdown(
                          plugins: plugins,
                          value: active?.pluginId,
                          onChanged: (id) {
                            if (id != null) _switchPlugin(id);
                          },
                        ),
                      const SizedBox(width: 8),
                      // Always present so the toolbar doesn't reflow between
                      // plugins, and off for a plugin without filters:
                      // a spinner while the filters load, and a click while
                      // loading/failed retries at once (see _openFilters).
                      Badge(
                        isLabelVisible: _active.isNotEmpty,
                        label: Text('${_active.length}'),
                        child: OutlinedButton.icon(
                          onPressed: canFilter ? _openFilters : null,
                          icon: _filtersLoader.isLoading &&
                                  !_filtersLoader.saidNone
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.tune_rounded, size: 18),
                          label: const Text('Filtri'),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_active.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 4),
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final e in _active.entries)
                            InputChip(
                              label: Text(e.value),
                              onDeleted: () {
                                setState(() => _active.remove(e.key));
                                _run();
                              },
                              backgroundColor: AppTheme.surface2,
                              labelStyle: const TextStyle(
                                  fontSize: 12, color: AppTheme.textHigh),
                            ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: BlocBuilder<DiscoveryBloc, DiscoveryState>(
                    bloc: _bloc,
                    builder: (context, s) {
                      // A page too short to scroll never fires _onScroll: check
                      // once it's laid out.
                      if (s is DiscoveryLoaded && canAutoLoadMore(s)) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _onScroll();
                        });
                      }
                      if (_submitted.isEmpty) {
                        return RecentSearchesList(
                          pluginId: _pluginId ?? '',
                          onPick: (q) {
                            _ctrl.text = q;
                            _run();
                          },
                          fallback: _Hint(
                            icon: Icons.search_rounded,
                            text: hasFilters
                                ? 'Scrivi un titolo o imposta un filtro.'
                                : 'Scrivi e premi Invio.',
                          ),
                        );
                      }
                      if (s is DiscoveryLoading) {
                        if (widget.app &&
                            active != null &&
                            PluginKinds.of(active) != MediaKind.standard) {
                          return const AudioRowsSkeleton();
                        }
                        // Same grid as the results it stands in for.
                        final capH =
                            captionBoxHeight(context, bp.cardTitleSize);
                        final cellH = bp.cardWidth * 1.5 + 8 + capH + 20;
                        return PosterGridSkeleton(
                          maxCrossAxisExtent: bp.cardWidth + 24,
                          childAspectRatio: (bp.cardWidth + 24) / cellH,
                          padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 10),
                          spacing: 18,
                        );
                      }
                      if (s is DiscoveryError) {
                        return const _Hint(
                            icon: Icons.error_outline_rounded,
                            text: 'Ricerca non riuscita.');
                      }
                      if (s is DiscoveryLoaded) {
                        if (s.items.isEmpty) {
                          return const _Hint(
                              icon: Icons.sentiment_dissatisfied_rounded,
                              text: 'Nessun risultato.');
                        }
                        final capH =
                            captionBoxHeight(context, bp.cardTitleSize);
                        // Live events: the home's 16:9 live card (same
                        // 1.8× width), not a tall poster.
                        final live = resultsAreLive(s.items);
                        final cardW = live ? bp.cardWidth * 1.8 : bp.cardWidth;
                        final cellH = (live ? cardW * 9 / 16 : cardW * 1.5) +
                            8 +
                            capH +
                            20;
                        final audio = widget.app &&
                            s.items.every((i) => isAudioMediaType(i.mediaType));
                        return CustomScrollView(
                          controller: _scrollCtrl,
                          slivers: [
                            if (audio)
                              SliverPadding(
                                padding: EdgeInsets.symmetric(
                                    horizontal: gutter - 16, vertical: 8),
                                sliver: AudioSearchResults(
                                    pluginId: s.pluginId, items: s.items),
                              )
                            else
                              SliverPadding(
                                padding:
                                    EdgeInsets.fromLTRB(gutter, 10, gutter, 10),
                                sliver: SliverGrid(
                                  gridDelegate:
                                      SliverGridDelegateWithMaxCrossAxisExtent(
                                    maxCrossAxisExtent: cardW + 24,
                                    mainAxisExtent: cellH,
                                    mainAxisSpacing: 20,
                                    crossAxisSpacing: 18,
                                  ),
                                  delegate: SliverChildBuilderDelegate(
                                    (_, i) => Center(
                                      child: DesktopCard(
                                        pluginId: active?.pluginId ?? '',
                                        item: s.items[i],
                                        width: cardW,
                                        landscape: live,
                                        titleSize: bp.cardTitleSize,
                                        captionHeight: capH,
                                      ),
                                    ),
                                    childCount: s.items.length,
                                  ),
                                ),
                              ),
                            if (s.hasMore)
                              SliverToBoxAdapter(
                                child: _LoadMoreFooter(
                                  failed: s.loadMoreFailed,
                                  onRetry: () =>
                                      _bloc.add(const LoadMoreSearchEvent()),
                                ),
                              ),
                          ],
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;
  final VoidCallback? onVoice;
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onChanged,
    required this.onSubmit,
    this.onVoice,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      textInputAction: TextInputAction.search,
      onChanged: onChanged,
      onSubmitted: (_) => onSubmit(),
      style: const TextStyle(color: AppTheme.textHigh, fontSize: 15),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: AppTheme.surface,
        hintText: hint,
        hintStyle: const TextStyle(color: AppTheme.textLow, fontSize: 15),
        prefixIcon: const Icon(Icons.search, size: 20, color: AppTheme.textMid),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (_, v, __) => v.text.isEmpty
              ? (onVoice == null
                  ? const SizedBox.shrink()
                  : IconButton(
                      icon: const Icon(Icons.mic_rounded, size: 20),
                      color: AppTheme.textMid,
                      tooltip: 'Cerca con la voce',
                      onPressed: onVoice,
                    ))
              : IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  color: AppTheme.textMid,
                  onPressed: () {
                    controller.clear();
                    onSubmit();
                  },
                ),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

class _PluginDropdown extends StatelessWidget {
  final List<PluginInfo> plugins;
  final String? value;
  final ValueChanged<String?> onChanged;
  const _PluginDropdown(
      {required this.plugins, required this.value, required this.onChanged});

  PluginInfo? get _current {
    for (final p in plugins) {
      if (p.pluginId == value) return p;
    }
    return null;
  }

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final topLeft =
        box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay);
    final picked = await showMenu<String>(
      context: context,
      color: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      position:
          RelativeRect.fromLTRB(topLeft.dx, topLeft.dy + 4, topLeft.dx, 0),
      items: [
        for (final p in plugins)
          PopupMenuItem<String>(
            value: p.pluginId,
            child: Text(pluginLabel(p),
                style: TextStyle(
                    color: p.pluginId == value
                        ? AppTheme.primary
                        : AppTheme.textHigh,
                    fontSize: 13)),
          ),
      ],
    );
    if (picked != null && picked != value) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final label = _current != null ? pluginLabel(_current!) : 'Plugin';
    return Material(
      color: AppTheme.surface,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  style:
                      const TextStyle(color: AppTheme.textHigh, fontSize: 13)),
              const Icon(Icons.arrow_drop_down_rounded,
                  color: AppTheme.textMid),
            ],
          ),
        ),
      ),
    );
  }
}

/// Trailing "load more" row under the results grid — see
/// mobile_search_screen.dart's identical widget for why this exists
/// alongside the scroll-triggered auto-load.
class _LoadMoreFooter extends StatelessWidget {
  // The next page loads by itself as the grid nears its end (_onScroll):
  // this is a spinner while it comes, "Riprova" after it failed.
  final bool failed;
  final VoidCallback onRetry;
  const _LoadMoreFooter({required this.failed, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 40, top: 4),
      child: Center(
        child: !failed
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : TextButton(
                onPressed: onRetry,
                child: const Text('Riprova'),
              ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Hint({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: AppTheme.textLow),
          const SizedBox(height: 14),
          Text(text, style: const TextStyle(color: AppTheme.textMid)),
        ],
      ),
    );
  }
}
