// Part of search_screen.dart — split out for readability (plan 2e). The
// library file holds the shared imports, the ratio/threshold constants and
// the public SearchScreen entry point; private identifiers are shared across
// all parts.
part of '../search_screen.dart';

class _SearchView extends StatefulWidget {
  final String pluginId;
  final String pluginName;
  final String initialQuery;

  const _SearchView({
    required this.pluginId,
    required this.pluginName,
    this.initialQuery = '',
  });

  @override
  State<_SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<_SearchView> {
  final _controller = TextEditingController();
  // Recent searches — same rule as the quick search and the phone/desktop
  // screens (RecentSearchRecorder): settled on results, or a result opened.
  final _recent = RecentSearchRecorder();
  StreamSubscription<DiscoveryState>? _recentSub;
  // Manual back button in the toolbar — now the screen's initial focus and
  // the top of the D-pad chain.
  final _backBtnFn = FocusNode();
  // Captured from _SearchCarousel once results build their first card —
  // lets an explicit down-arrow from the search bar reach the results
  // without the carousel ever auto-stealing focus on its own. SafeFocusRef
  // (see lib/shared/utils/safe_focus.dart) since _SearchCarousel isn't
  // rendered in every DiscoveryState (loading/error/empty all fall through
  // to other widgets below without ever re-setting this) — same dangling-
  // FocusNode pattern home_screen.dart's quick search had before it was
  // fixed and migrated onto this same utility.
  final _firstResultFocus = SafeFocusRef();
  // The «Riprova» button of the DiscoveryError branch — with no results on
  // screen it's the only thing below the keyboard, and the only way out of a
  // failed search on a TV. This screen keeps focus on the keyboard (which
  // claims every arrow key), so ErrorRetryView is built with autofocus:
  // false and hands its button's node over instead: without this, Down out
  // of the grid's bottom row had nothing to land on and the button stayed
  // reachable by pointer only. SafeFocusRef for the same reason as
  // _firstResultFocus — the button only exists while that branch is the one
  // on screen, and its node is detached otherwise.
  final _errorRetryFn = FocusNode();
  late final _errorRetryFocus = SafeFocusRef()..set(_errorRetryFn);
  final _keyboardKey = GlobalKey<OnScreenKeyboardState>();
  final _filterBtnFn = FocusNode();
  final _voiceBtnFn = FocusNode();
  // The microphone (voice_search.dart): only where there's a recognizer.
  bool _voice = false;
  // Landing spot inside the filter panel once it opens — without this,
  // pressing select on _FilterBtn just slides the panel open while focus
  // stays behind on the button that opened it, leaving every filter chip
  // inside completely unreachable by remote.
  final _filterPanelFirstFn = FocusNode();
  // One per active-filter chip, keyed by filter id — the chip's own "✕" used
  // to be a bare GestureDetector, reachable only by touch/mouse. On TV the
  // remote had no way to remove a single filter here at all (only "Rimuovi
  // filtri" below the panel, or reopening the panel itself); see
  // _buildActiveFilterChips.
  final Map<String, FocusNode> _chipFns = {};
  FocusNode _chipFn(String id) => _chipFns.putIfAbsent(id, () => FocusNode());
  String _lastQuery = '';
  Timer? _debounceTimer;
  // True from the moment a keystroke changes the query until the debounced
  // _submit actually runs — surfaced as the same loading spinner
  // DiscoveryLoading drives, so typing a new character visibly
  // acknowledges/interrupts whatever was on screen right away instead of
  // leaving the previous (now stale) results looking unchanged for the
  // whole debounce + network round trip.
  bool _pendingSearch = false;
  // Keyboard recedes once the user is browsing results — otherwise it
  // permanently eats the vertical space the results carousel and the
  // focused-item info panel below it need to be readable.
  bool _keyboardVisible = true;

  // Retries until the plugin's filters arrive — see SearchFiltersLoader
  // (shared with mobile/desktop).
  late final _filtersLoader = SearchFiltersLoader(getIt<MediaRepository>())
    ..addListener(_onFiltersChanged);
  List<SearchFilter> get _availableFilters => _filtersLoader.filters;

  void _onFiltersChanged() {
    if (mounted) setState(() {});
  }

  // Last non-empty result set — kept on screen (with a small spinner over
  // it) while the next search loads. Swapping the whole carousel for a
  // full-screen spinner on every query tore down and rebuilt every card and
  // re-decoded every poster per keystroke pause: 30–150ms build frames on
  // the 1 GB Mi TV Stick.
  DiscoveryLoaded? _lastResults;
  final Map<String, String> _activeFilters = {};
  bool _filterPanelOpen = false;

  @override
  void initState() {
    super.initState();
    VoiceSearch.available().then((v) {
      if (mounted && v) setState(() => _voice = true);
    });
    // The on-screen keyboard mutates _controller directly (never through a
    // real IME) — a TextField's own onChanged only fires for IME-driven
    // edits, so it never actually fired for on-screen-keyboard keystrokes.
    // Listening to the controller itself (it's a ChangeNotifier) is what
    // makes live search actually reactive to it, regardless of where a
    // keystroke came from — this is also why the display field below no
    // longer needs to be a real TextField/EditableText at all.
    _controller.addListener(_onControllerChanged);
    // Text typed on a phone's remote lands here while this screen is open.
    RemoteReceiver.instance.attachText(_remoteText);
    _recentSub = context.read<DiscoveryBloc>().stream.listen((s) {
      if (s is DiscoveryLoaded && s.searchQuery.isNotEmpty) {
        _recent.settled(s.pluginId, s.searchQuery,
            hasResults: s.items.isNotEmpty);
      }
    });
    _filtersLoader.setPlugin(widget.pluginId);
    // Open with results already on screen: an empty query is a valid
    // request — every plugin answers it with its default (popularity)
    // ordering — so fire it now rather than showing a bare prompt until
    // the user types. A real initialQuery (came from the quick-search bar)
    // takes over below.
    if (widget.initialQuery.isEmpty) {
      context.read<DiscoveryBloc>().add(SearchRequestEvent(
            pluginId: widget.pluginId,
            query: '',
            filters: const {},
          ));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Land on the keyboard — that's what a search screen is for. The back
      // button (initial focus's old home was the now-unfocusable field) sits
      // one Up away from the keyboard's top row.
      _focusKeyboard();
      if (widget.initialQuery.isNotEmpty) {
        _controller.text = widget.initialQuery;
        _submit(widget.initialQuery);
      }
    });
  }

  /// Moves focus into the on-screen keyboard, revealing it first if it has
  /// receded behind the results.
  void _focusKeyboard() {
    if (_keyboardVisible) {
      _keyboardKey.currentState?.firstFocusNode.requestFocus();
    } else {
      setState(() => _keyboardVisible = true);
      // The keyboard needs a frame to mount before its first key's
      // FocusNode is actually attached to the tree.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _keyboardKey.currentState?.firstFocusNode.requestFocus();
      });
    }
  }

  // One builder for the live results and the ones kept up while the next
  // search loads (same widget type and position, so Flutter keeps the
  // carousel's element and its cards instead of rebuilding them).
  Widget _buildResults(DiscoveryLoaded state, double h) => _SearchCarousel(
        pluginId: widget.pluginId,
        items: state.items.cast<CatalogItem>(),
        hasMore: state.hasMore,
        isLoadingMore: state.isLoadingMore,
        loadMoreFailed: state.loadMoreFailed,
        screenH: h,
        onFirstCardFocus: (fn) => _firstResultFocus.set(fn),
        onItemOpened: () => _recent.submit(widget.pluginId, _controller.text),
        onNavigateUp: () {
          // Back up out of the results → land on the keyboard (re-shown),
          // the natural place to keep refining the query.
          _focusKeyboard();
        },
      );

  @override
  void dispose() {
    RemoteReceiver.instance.detachText(_remoteText);
    _recentSub?.cancel();
    _recent.dispose();
    _filtersLoader.dispose();
    _debounceTimer?.cancel();
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _backBtnFn.dispose();
    _errorRetryFn.dispose();
    _filterBtnFn.dispose();
    _voiceBtnFn.dispose();
    _filterPanelFirstFn.dispose();
    for (final n in _chipFns.values) {
      n.dispose();
    }
    super.dispose();
  }

  String _lastControllerText = '';

  // TextEditingController notifies on every change, including a bare
  // selection/cursor move with no text change — guard against re-running
  // the debounce for those (there's no real caret here, but cheap safety
  // regardless of what else ever calls notifyListeners on this controller).
  void _onControllerChanged() {
    final text = _controller.text;
    if (text == _lastControllerText) return;
    _lastControllerText = text;
    _onQueryChanged(text);
  }

  // Live search — fires ~350ms after the last keystroke (hardware or the
  // on-screen keyboard, both just mutate _controller) instead of waiting
  // for Invio/tap. onSubmitted below still exists for an immediate search.
  void _onQueryChanged(String value) {
    _debounceTimer?.cancel();
    _recent.typing();
    // Don't show the pending spinner for a query that's too short to
    // actually dispatch (and won't, unless a filter is active) — same
    // rationale as quick search.
    final willSearch =
        value.trim().length >= _kMinSearchLength || _activeFilters.isNotEmpty;
    if (willSearch && !_pendingSearch) {
      setState(() => _pendingSearch = true);
    } else if (!willSearch && _pendingSearch) {
      setState(() => _pendingSearch = false);
    }
    _debounceTimer =
        Timer(const Duration(milliseconds: 350), () => _submit(value));
  }

  void _submit(String query) {
    _debounceTimer?.cancel();
    if (_pendingSearch) setState(() => _pendingSearch = false);
    final q = query.trim();
    if (q.length < _kMinSearchLength && _activeFilters.isEmpty) {
      // Too short to search and no filter carrying it — backspaced the query
      // down to (near) nothing. Fall back to the same empty-query request
      // the screen opened with (plugin default = popularity) so the results
      // never go blank once they've been shown.
      if (_lastQuery.isNotEmpty) {
        _lastQuery = '';
        context.read<DiscoveryBloc>().add(SearchRequestEvent(
              pluginId: widget.pluginId,
              query: '',
              filters: const {},
            ));
      }
      return;
    }
    final currentFilters = context.read<DiscoveryBloc>().state
            is DiscoveryLoaded
        ? (context.read<DiscoveryBloc>().state as DiscoveryLoaded).activeFilters
        : const <String, String>{};
    if (q == _lastQuery &&
        _activeFilters.toString() == currentFilters.toString()) {
      return;
    }
    _lastQuery = q;
    context.read<DiscoveryBloc>().add(SearchRequestEvent(
        pluginId: widget.pluginId,
        query: q,
        filters: Map.from(_activeFilters)));
  }

  // A phone's remote typing: replaces the query as the on-screen keyboard
  // does (the controller's listener runs the live search).
  late final _remoteText = RemoteTextSink((text) {
    if (!mounted) return;
    _controller.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
  });

  // The system recognizer's words: searched at once, kept as a recent search.
  Future<void> _listen() async {
    final text = await voiceSearch(context);
    if (!mounted || text == null) return;
    _controller.text = text;
    _recent.submit(widget.pluginId, text);
    _submit(text);
  }

  void _applyFilter(String id, String value) {
    setState(() {
      if (value.isEmpty) {
        _activeFilters.remove(id);
      } else {
        _activeFilters[id] = value;
      }
    });
    // Always dispatch. The opening empty-query request (initState) never goes
    // through _submit, so _lastQuery stays '' there: gating on
    // `_lastQuery.isNotEmpty || _activeFilters.isNotEmpty` would swallow the
    // request that removes the LAST filter on an empty query, leaving the
    // previous (filtered) results on screen under a 0-filter funnel button.
    context.read<DiscoveryBloc>().add(SearchRequestEvent(
        pluginId: widget.pluginId,
        query: _lastQuery,
        filters: Map.from(_activeFilters)));
  }

  Future<void> _onFilterBtn() async {
    // Filters not there yet (loading, or the last attempt failed): OK
    // retries right away and opens the panel if they arrive, instead of the
    // button being a dead control.
    if (!_filtersLoader.hasFilters) {
      await _filtersLoader.retryNow();
      if (!mounted || !_filtersLoader.hasFilters) return;
    }
    _toggleFilterPanel();
  }

  void _toggleFilterPanel() {
    setState(() => _filterPanelOpen = !_filterPanelOpen);
    if (_filterPanelOpen) {
      // The panel mounts fresh this frame — its first focusable node isn't
      // attached yet, so this needs a frame delay (same idiom as the
      // on-screen keyboard hand-off above).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _filterPanelFirstFn.requestFocus();
      });
    } else {
      _filterBtnFn.requestFocus();
    }
  }

  void _closeFilterPanel() {
    setState(() => _filterPanelOpen = false);
    _filterBtnFn.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack)) {
            if (consumeBackEvent()) context.pop();
            return KeyEventResult.handled;
          }
          // The toolbar row (back button + filter button) and the on-screen
          // keyboard now own their own D-pad wiring — the search field is no
          // longer a focus stop, so there's nothing to hand off from here.
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF0D0D1A),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final h = constraints.maxHeight;
              final hPad = w * _rSrHPad;
              final barH = h * _rSrBarH;
              final vPad = h * _rSrHeaderVPad;

              return Stack(
                children: [
                  Column(
                    children: [
                      // ── Toolbar ──────────────────────────────────────────────
                      Container(
                        color: const Color(0xFF12121A),
                        padding:
                            EdgeInsets.fromLTRB(hPad, vPad, hPad, vPad * 0.4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _IconBtn(
                                  icon: Icons.arrow_back_rounded,
                                  size: barH * 0.50,
                                  onTap: () => context.pop(),
                                  focusNode: _backBtnFn,
                                  onRight: () {
                                    if (_voice) {
                                      _voiceBtnFn.requestFocus();
                                    } else if (_availableFilters.isNotEmpty) {
                                      _filterBtnFn.requestFocus();
                                    } else {
                                      _focusKeyboard();
                                    }
                                  },
                                  onDown: _focusKeyboard,
                                ),
                                SizedBox(width: w * 0.006),
                                Expanded(
                                  child: Container(
                                    height: barH,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1E1E2E),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.12)),
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(width: barH * 0.22),
                                        Icon(Icons.search_rounded,
                                            size: barH * 0.40,
                                            color: Colors.white
                                                .withValues(alpha: 0.4)),
                                        SizedBox(width: barH * 0.18),
                                        Expanded(
                                          // Display-only: it can't take focus,
                                          // so Left from the toolbar row now
                                          // reaches the manual back button
                                          // instead of being swallowed by the
                                          // field's own caret handling. Input
                                          // comes solely from the on-screen
                                          // keyboard, which mutates
                                          // _controller directly — live
                                          // search is driven by
                                          // _onControllerChanged listening to
                                          // it (see initState), not by a real
                                          // TextField's onChanged (which
                                          // never fires for a
                                          // controller-only mutation with no
                                          // real IME involved — this used to
                                          // be a real TextField/EditableText,
                                          // which also meant a DOM input a
                                          // browser could attach an unwanted
                                          // IME to on web; a plain reactive
                                          // Text has nothing for one to
                                          // attach to).
                                          child: ExcludeFocus(
                                            child: ListenableBuilder(
                                              listenable: _controller,
                                              builder: (context, _) {
                                                final text = _controller.text;
                                                return Text(
                                                  text.isEmpty
                                                      ? 'Cerca in ${widget.pluginName}...'
                                                      : text,
                                                  style: TextStyle(
                                                    color: text.isEmpty
                                                        ? Colors.white
                                                            .withValues(
                                                                alpha: 0.35)
                                                        : Colors.white,
                                                    fontSize: barH * 0.30,
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                        SizedBox(width: barH * 0.22),
                                      ],
                                    ),
                                  ),
                                ),
                                if (_voice) ...[
                                  SizedBox(width: w * 0.006),
                                  _IconBtn(
                                    icon: Icons.mic_rounded,
                                    size: barH * 0.50,
                                    onTap: _listen,
                                    focusNode: _voiceBtnFn,
                                    onLeft: () => _backBtnFn.requestFocus(),
                                    onRight: () => _filterBtnFn.requestFocus(),
                                    onDown: _focusKeyboard,
                                  ),
                                ],
                                SizedBox(width: w * 0.006),
                                _FilterBtn(
                                  barH: barH,
                                  // Only a plugin that answered "no filters"
                                  // dims it; loading/failed stays usable.
                                  enabled: _filtersLoader.status !=
                                      FiltersStatus.none,
                                  loading: _filtersLoader.isLoading,
                                  activeCount: _activeFilters.length,
                                  onTap: _onFilterBtn,
                                  focusNode: _filterBtnFn,
                                  onNavigateLeft: () =>
                                      (_voice ? _voiceBtnFn : _backBtnFn)
                                          .requestFocus(),
                                  onNavigateDown: () => _activeFilters.isEmpty
                                      ? _focusKeyboard()
                                      : _chipFn(_activeFilters.keys.first)
                                          .requestFocus(),
                                ),
                              ],
                            ),
                            // ── Active filter chips ─────────────────────────
                            if (_activeFilters.isNotEmpty)
                              Padding(
                                padding: EdgeInsets.only(top: vPad * 0.3),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: () {
                                      final entries =
                                          _activeFilters.entries.toList();
                                      return [
                                        for (var i = 0; i < entries.length; i++)
                                          Builder(builder: (context) {
                                            final e = entries[i];
                                            final filter = _availableFilters
                                                .where((f) => f.id == e.key)
                                                .firstOrNull;
                                            final label = filter != null
                                                ? '${filter.label}: ${_optionLabel(filter, e.value)}'
                                                : '${e.key}: ${e.value}';
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                  right: 8),
                                              child: _ActiveFilterChip(
                                                label: label,
                                                focusNode: _chipFn(e.key),
                                                // Park focus on the filter
                                                // button BEFORE _applyFilter's
                                                // setState — removing the
                                                // last (or only) chip tears
                                                // this chip's own FocusNode
                                                // out of the tree, and
                                                // nothing else here claims
                                                // focus afterward, which is
                                                // exactly the "focus lands
                                                // nowhere, D-pad goes dead"
                                                // bug this app has hit
                                                // before elsewhere (see
                                                // quick_search_area's
                                                // _onGlobalFocusChange doc).
                                                onRemove: () {
                                                  _filterBtnFn.requestFocus();
                                                  _applyFilter(e.key, '');
                                                },
                                                onNavigateLeft: i > 0
                                                    ? () => _chipFn(
                                                            entries[i - 1].key)
                                                        .requestFocus()
                                                    : null,
                                                onNavigateRight: i <
                                                        entries.length - 1
                                                    ? () => _chipFn(
                                                            entries[i + 1].key)
                                                        .requestFocus()
                                                    : null,
                                                onNavigateUp: () =>
                                                    _filterBtnFn.requestFocus(),
                                                onNavigateDown: _focusKeyboard,
                                              ),
                                            );
                                          }),
                                      ];
                                    }(),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),

                      // ── On-screen keyboard ──────────────────────────────────
                      // Visible while typing, recedes once the user moves down
                      // into the results — otherwise it permanently eats the
                      // vertical space the carousel and the focused-item info
                      // panel below it need to stay readable.
                      AnimatedSize(
                        duration:
                            AppScale.motion(const Duration(milliseconds: 220)),
                        curve: Curves.easeOutCubic,
                        child: !_keyboardVisible
                            ? const SizedBox(
                                width: double.infinity,
                                key: ValueKey('kb-hidden'))
                            : Container(
                                key: const ValueKey('kb-visible'),
                                color: const Color(0xFF12121A),
                                padding: EdgeInsets.fromLTRB(
                                    hPad, 0, hPad, vPad * 0.6),
                                child: OnScreenKeyboard(
                                  key: _keyboardKey,
                                  controller: _controller,
                                  // No Invio key — the debounced live search
                                  // dispatches on its own past _kMinSearchLength.
                                  showEnter: false,
                                  // Search is case-insensitive everywhere in
                                  // this app — see _lettersRows's own doc for
                                  // why this reads better on TV than case
                                  // toggling would.
                                  forceUppercase: true,
                                  onNavigateUp: () => _backBtnFn.requestFocus(),
                                  onNavigateDown: () {
                                    // _firstResultFocus is cleared (isSet
                                    // false) whenever results are empty/
                                    // loading/erroring — requestFocus()
                                    // returning false there used to still
                                    // hide the keyboard anyway (the
                                    // unconditional setState below used to
                                    // run first), leaving nothing focused at
                                    // all: not just Down, but Escape/Back
                                    // too, per SafeFocusRef's own doc on why
                                    // that matters. Only recede the keyboard
                                    // once there's actually something to
                                    // reveal.
                                    if (_firstResultFocus.requestFocus()) {
                                      setState(() => _keyboardVisible = false);
                                      return;
                                    }
                                    // A failed search leaves «Riprova» as the
                                    // only thing below: it takes the focus the
                                    // keyboard would otherwise swallow, and
                                    // recedes with it so the error has room.
                                    // SafeFocusRef reports false for it too
                                    // whenever the error branch isn't the one
                                    // on screen, so this stays a no-op then.
                                    if (_errorRetryFocus.requestFocus()) {
                                      setState(() => _keyboardVisible = false);
                                    }
                                  },
                                ),
                              ),
                      ),

                      // ── Results ───────────────────────────────────────────
                      Expanded(
                        child: BlocBuilder<DiscoveryBloc, DiscoveryState>(
                          builder: (context, state) {
                            if (state is DiscoveryInitial) {
                              // _SearchCarousel isn't rendered here, so any
                              // FocusNode it previously handed up is about to be
                              // disposed with it — see this field's doc comment.
                              _firstResultFocus.clear();
                              return _EmptyPrompt(
                                  pluginName: widget.pluginName);
                            }
                            if (state is DiscoveryLoading) {
                              final prev = _lastResults;
                              if (prev != null) {
                                return Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    _buildResults(prev, h),
                                    Positioned(
                                      top: AppScale.space(context, 8),
                                      right: AppScale.screenHPad(context),
                                      child: PileusSpinner(
                                          size: AppScale.spinnerS(context),
                                          color: Colors.white54),
                                    ),
                                  ],
                                );
                              }
                              _firstResultFocus.clear();
                              return Center(
                                  child: PileusSpinner(
                                      size: AppScale.spinnerL(context),
                                      color: Colors.white54));
                            }
                            if (state is DiscoveryError) {
                              _lastResults = null;
                              _firstResultFocus.clear();
                              return ErrorRetryView(
                                message: 'Ricerca non riuscita.',
                                detail: state.errorCode,
                                autofocus: false,
                                retryFocusNode: _errorRetryFn,
                                // Always offered, empty query included: the
                                // screen opened with an empty-query request,
                                // which is as valid as any other — leaving it
                                // null stranded a failed first search with no
                                // way to retry short of typing a new query.
                                onRetry: () => context
                                    .read<DiscoveryBloc>()
                                    .add(SearchRequestEvent(
                                      pluginId: widget.pluginId,
                                      query: _lastQuery,
                                      filters: Map.from(_activeFilters),
                                    )),
                              );
                            }
                            if (state is DiscoveryLoaded) {
                              if (state.items.isEmpty) {
                                _lastResults = null;
                                _firstResultFocus.clear();
                                return ErrorRetryView(
                                  title: 'Nessun risultato',
                                  message: _lastQuery.isEmpty
                                      ? 'Prova con un altro termine o filtro.'
                                      : 'Niente per "$_lastQuery".',
                                  icon: Icons.search_off_rounded,
                                  autofocus: false,
                                );
                              }
                              _lastResults = state;
                              // Same Stack shape as the loading branch above
                              // — the carousel must sit at the same tree
                              // position in both, or it's rebuilt anyway.
                              return Stack(
                                  fit: StackFit.expand,
                                  children: [_buildResults(state, h)]);
                            }
                            return const SizedBox.shrink();
                          },
                        ),
                      ),
                    ],
                  ),

                  // ── Filter panel overlay ───────────────────────────────────
                  if (_filterPanelOpen && _availableFilters.isNotEmpty)
                    Positioned.fill(
                      child: GestureDetector(
                        onTap: _closeFilterPanel,
                        behavior: HitTestBehavior.opaque,
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: 0.45),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              GestureDetector(
                                onTap: () {}, // consume tap to prevent closing
                                child: _FilterPanel(
                                  filters: _availableFilters,
                                  activeFilters: _activeFilters,
                                  onApply: _applyFilter,
                                  onClose: _closeFilterPanel,
                                  firstFocusNode: _filterPanelFirstFn,
                                  width: (w * 0.32).clamp(360.0, 560.0),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        )); // Scaffold + Focus
  }

  String _optionLabel(SearchFilter filter, String value) {
    if (filter.type == 'bool') return value == 'true' ? 'Sì' : 'No';
    if (filter.type == 'range') {
      final p = value.split('..');
      if (p.length == 2) return p[0] == p[1] ? p[0] : '${p[0]}–${p[1]}';
      return value;
    }
    if (filter.type == 'multiselect') {
      final labels = value
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .map((id) {
        for (final o in filter.options) {
          if (o.id == id) return o.label;
        }
        return id;
      });
      return labels.join(', ');
    }
    for (final opt in filter.options) {
      if (opt.id == value) return opt.label;
    }
    return value;
  }
}
