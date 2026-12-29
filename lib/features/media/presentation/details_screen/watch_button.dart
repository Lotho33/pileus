// Part of details_screen.dart — split out for readability (plan 2e). The
// library file holds the shared imports, the layout-ratio comment, the
// DetailsScreen / _DetailsView / _DetailsContent entry chain; private
// identifiers are shared across all parts.
part of '../details_screen.dart';

// _WatchButton: per audio/clip → push diretto. Per anime film → carica streams
// e se ci sono più sorgenti mostra selezione lingua inline.
class _WatchButton extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  final bool isAudio;
  final String posterUrl;
  final String fanartUrl;
  // Horizontal `extra['cover_url']` (a plugin-provided field) — see
  // posterForMovie() and episode_poster.dart's doc comment: the CW poster
  // for a movie must prefer this over fanartUrl/posterUrl, not the plain
  // backdrop.
  final String coverUrl;
  final String itemTitle;
  // Music only.
  final String artist;
  // Continue-watching metadata — see MediaRepository.updateProgress. Only
  // ever populated by _MovieLayout/_AnimeMovieLayout (already have a
  // MovieDetails/genres list in scope); audio/clip callers leave these at
  // their defaults, same as before this metadata existed.
  final String plot;
  final List<String> genres;
  final double rating;
  final int year;
  // The card "La mia lista" saves — null: no chip (clips, music: nothing to
  // come back to).
  final MyListItem? myListItem;
  // MovieDetails.trailer_url — empty: no "Trailer" chip.
  final String trailerUrl;
  // "Trama" / "Trama e cast" (details_info_dialog.dart): nothing to show →
  // no chip.
  final List<InfoFact> infoFacts;
  const _WatchButton({
    required this.pluginId,
    required this.mediaId,
    this.isAudio = false,
    this.posterUrl = '',
    this.fanartUrl = '',
    this.coverUrl = '',
    this.itemTitle = '',
    this.artist = '',
    this.plot = '',
    this.genres = const [],
    this.rating = 0.0,
    this.year = 0,
    this.myListItem,
    this.trailerUrl = '',
    this.infoFacts = const [],
  });

  @override
  State<_WatchButton> createState() => _WatchButtonState();
}

class _WatchButtonState extends State<_WatchButton> {
  List<StreamSource> _sources = [];
  bool _sourcesLoaded = false;
  bool _sourcesError = false;

  // Resume-awareness: checked in parallel with _loadSources (below) so
  // there's no flicker between "Guarda" and "Riprendi «title»" once both
  // settle — see _resumeChecked in the loading gate in build().
  ContinueWatchingItem? _resume;
  bool _resumeChecked = false;

  // Explicit FocusNodes for every branch build() can land on, instead of
  // letting each TvFocusable manage its own internal one — needed so the
  // one-shot focus request below (see _maybeRequestInitialFocus) has a
  // stable target to call .requestFocus() on. autofocus: true alone isn't
  // reliable here: every one of these branches first mounts on a REBUILD
  // triggered by _checkResume/_loadSources finishing (the spinner was a
  // completely different widget), and autofocus racing that rebuild's own
  // frame has repeatedly proven unreliable elsewhere in this app (see
  // home_view.dart's identical note on _notReadyFocusNodes) — confirmed
  // broken in practice on the webOS build, this screen specifically.
  final _resumeFn = FocusNode();
  final _watchFn = FocusNode();
  final _retryFn = FocusNode();
  final _downloadFn = FocusNode();
  final _myListFn = FocusNode();
  final _trailerFn = FocusNode();
  final _infoFn = FocusNode();
  // One node per language/source button beyond the first (index 0 always
  // reuses _watchFn above — _maybeRequestInitialFocus's target and this
  // map's index-0 entry must stay the same node). Row count is fixed once
  // _sourcesLoaded flips true (toggling/playing doesn't change _sources),
  // same assumption tv_download_options_screen.dart's nodeFor makes.
  final Map<int, FocusNode> _sourceFns = {};
  FocusNode _sourceFn(int i) =>
      i == 0 ? _watchFn : _sourceFns.putIfAbsent(i, () => FocusNode());
  bool _initialFocusRequested = false;
  WarmTicket? _warm;

  @override
  void initState() {
    super.initState();
    if (!widget.isAudio) {
      final ready = Future.wait([_checkResume(), _loadSources()]);
      // Resolve ahead of Play what this button will play: the resume row's
      // stream, else the auto-focused first language (preferredFirst).
      _warm = getIt<StreamWarmer>().schedule(widget.pluginId, () async {
        await ready;
        final resume = _resume;
        if (resume != null) return resume.playableID;
        if (_sourcesError) return null;
        return pickSourceByLabel(_sources, '')?.id;
      });
    }
  }

  @override
  void dispose() {
    _warm?.cancel();
    _resumeFn.dispose();
    _watchFn.dispose();
    _retryFn.dispose();
    _downloadFn.dispose();
    _myListFn.dispose();
    _trailerFn.dispose();
    _infoFn.dispose();
    for (final n in _sourceFns.values) {
      n.dispose();
    }
    super.dispose();
  }

  // Mirrors build()'s own branch order so the right node gets the request —
  // called once both async checks have actually settled (not on every
  // rebuild after: a source reload via "Riprova", for instance, must not
  // yank focus back here if the user has since moved on).
  void _maybeRequestInitialFocus() {
    if (_initialFocusRequested || !_sourcesLoaded || !_resumeChecked) return;
    _initialFocusRequested = true;
    final FocusNode target;
    if (_resume != null) {
      target = _resumeFn;
    } else if (_sourcesError) {
      target = _retryFn;
    } else {
      // Covers both the single-button case and the first popup button in
      // the multi-source case — same node, see its wiring in build() below.
      target = _watchFn;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) target.requestFocus();
    });
  }

  Future<void> _checkResume() async {
    try {
      // Matches on the movie id *and* its sources' ids — Continue Watching
      // stores the stream id that was playing (see resume_lookup.dart); the
      // old movie-id-only match never found a row written by a source pick.
      final match = await findResumeEntry(getIt<MediaRepository>(),
          pluginId: widget.pluginId, itemId: widget.mediaId, isSeries: false);
      if (!mounted) return;
      if (match != null) setState(() => _resume = match);
    } catch (_) {
      // best-effort — falls back to "Guarda"
    } finally {
      if (mounted) {
        setState(() => _resumeChecked = true);
        _maybeRequestInitialFocus();
      }
    }
  }

  void _playResume(BuildContext context, ContinueWatchingItem resume) {
    // Same minimal push as the home Continue Watching card's resume — see
    // mobile_home_screen.dart's _CwCard._resume() for the identical pattern.
    PlayerLaunchGuard.push(
      GoRouter.of(context),
      '/player/${widget.pluginId}/${Uri.encodeComponent(resume.playableID)}',
      extra: {
        ...continueWatchingPlayerExtra(
          resume,
          posterFallback: posterForMovie(
            coverUrl: widget.coverUrl,
            fanartUrl: widget.fanartUrl,
            posterUrl: widget.posterUrl,
          ),
        ),
        // This screen's own fresher metadata wins over the stored row's.
        'plot': widget.plot,
        'genres': widget.genres,
        'rating': widget.rating,
        'year': widget.year,
      },
    );
  }

  Future<void> _loadSources() async {
    if (mounted) {
      setState(() {
        _sourcesLoaded = false;
        _sourcesError = false;
      });
    }
    try {
      final repo = getIt<MediaRepository>();
      final res = await repo.getStreams(widget.pluginId, widget.mediaId);
      if (mounted) {
        setState(() {
          // The rule's pick first: it's the auto-focused button.
          _sources = preferredFirst(res.sources, pluginId: widget.pluginId);
          _sourcesLoaded = true;
        });
        _maybeRequestInitialFocus();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _sourcesLoaded = true;
          _sourcesError = true;
        });
        _maybeRequestInitialFocus();
      }
    }
  }

  void _play(BuildContext context, StreamSource src) {
    final cwPoster = posterForMovie(
      coverUrl: widget.coverUrl,
      fanartUrl: widget.fanartUrl,
      posterUrl: widget.posterUrl,
    );
    context.push(
      '/player/${widget.pluginId}/${Uri.encodeComponent(src.id)}',
      extra: {
        'streamId': src.id,
        'title': widget.itemTitle.isNotEmpty ? widget.itemTitle : null,
        'sourceLabel': src.label,
        'poster': cwPoster,
        if (widget.fanartUrl.isNotEmpty) 'backdrop': widget.fanartUrl,
        'parentId': '',
        'plot': widget.plot,
        'genres': widget.genres,
        'rating': widget.rating,
        'year': widget.year,
      },
    );
  }

  void _playDirect(BuildContext context) {
    context.push(
      '/player/${widget.pluginId}/${Uri.encodeComponent(widget.mediaId)}',
      extra: widget.isAudio
          ? {
              'mediaType': 'music',
              'title': widget.itemTitle,
              'artist': widget.artist,
              'poster': widget.posterUrl,
            }
          : {
              'poster': posterForMovie(
                coverUrl: widget.coverUrl,
                fanartUrl: widget.fanartUrl,
                posterUrl: widget.posterUrl,
              ),
              'plot': widget.plot,
              'genres': widget.genres,
              'rating': widget.rating,
              'year': widget.year,
            },
    );
  }

  // The secondary chips right of the play button(s), in order. Any of them
  // may be missing ("Scarica" only once its chip has confirmed the plugin
  // supports it), so D-pad moves skip to the next one actually on screen.
  List<FocusNode> get _chipOrder =>
      [_downloadFn, _myListFn, _trailerFn, _infoFn];

  bool get _hasInfo =>
      widget.plot.trim().isNotEmpty || widget.infoFacts.isNotEmpty;

  void _moveChip(FocusNode? from, int dir, VoidCallback toPlay) {
    final order = _chipOrder;
    var i = from == null ? -1 : order.indexOf(from);
    for (i += dir; i >= 0 && i < order.length; i += dir) {
      if (order[i].context != null) {
        order[i].requestFocus();
        return;
      }
    }
    if (dir < 0) toPlay();
  }

  void _focusAfterPlay() => _moveChip(null, 1, () {});

  bool get _hasExtraChips =>
      widget.myListItem != null || widget.trailerUrl.isNotEmpty || _hasInfo;

  /// "La mia lista" and "Trailer", whichever apply. [toPlay] focuses the
  /// play button a Left from the first chip goes back to.
  List<Widget> _extraChips(VoidCallback toPlay) => [
        if (widget.myListItem != null)
          TvMyListChip(
            item: widget.myListItem!,
            focusNode: _myListFn,
            onLeft: () => _moveChip(_myListFn, -1, toPlay),
            onRight: () => _moveChip(_myListFn, 1, toPlay),
          ),
        if (widget.trailerUrl.isNotEmpty)
          TvTrailerChip(
            url: widget.trailerUrl,
            focusNode: _trailerFn,
            onLeft: () => _moveChip(_trailerFn, -1, toPlay),
            onRight: () => _moveChip(_trailerFn, 1, toPlay),
          ),
        if (_hasInfo)
          TvInfoChip(
            title: widget.itemTitle,
            plot: widget.plot,
            facts: widget.infoFacts,
            focusNode: _infoFn,
            onLeft: () => _moveChip(_infoFn, -1, toPlay),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    // Audio: bottone singolo diretto
    if (widget.isAudio) {
      return TvFocusable(
        autofocus: true,
        onActivate: () => _playDirect(context),
        builder: (context, focused) =>
            _buildSingleButton(focused, 'Ascolta', Icons.play_arrow_rounded),
      );
    }

    // Streams (e resume-check) non ancora caricati
    if (!_sourcesLoaded || !_resumeChecked) {
      return SizedBox(
        height: 56,
        child: Center(
            child: PileusSpinner(
                size: AppScale.spinnerS(context), color: AppTheme.textLow)),
      );
    }

    // Continue Watching ha un progresso reale per questo contenuto →
    // riprendi direttamente invece di proporre sempre "Guarda" da zero.
    final resume = _resume;
    if (resume != null) {
      final button = TvFocusable(
        focusNode: _resumeFn,
        autofocus: true,
        onActivate: () => _playResume(context, resume),
        onRight: _hasExtraChips ? _focusAfterPlay : null,
        builder: (context, focused) => _buildSingleButton(
            focused, 'Riprendi «${resume.title}»', Icons.play_arrow_rounded),
      );
      if (!_hasExtraChips) return button;
      return Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [button, ..._extraChips(_resumeFn.requestFocus)],
      );
    }

    // Errore nel caricamento sorgenti → bottone di retry, non tentare il
    // direct-play "alla cieca" (mediaId non è detto sia risolvibile come
    // stream) mascherando il vero problema (rete/sessione scaduta).
    if (_sourcesError) {
      return TvFocusable(
        focusNode: _retryFn,
        autofocus: true,
        onActivate: _loadSources,
        builder: (context, focused) =>
            _buildSingleButton(focused, 'Riprova', Icons.refresh_rounded),
      );
    }

    // Nessuna sorgente, o una sola senza etichetta → bottone singolo. Una
    // sola sorgente CON etichetta (es. film solo in inglese) mostra la
    // lingua invece di un "Guarda" generico.
    if (_sources.isEmpty ||
        (_sources.length == 1 && _sources.first.label.isEmpty)) {
      void onActivate() => _sources.isEmpty
          ? _playDirect(context)
          : _play(context, _sources.first);
      return Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TvFocusable(
            focusNode: _watchFn,
            autofocus: true,
            onActivate: onActivate,
            onRight: _focusAfterPlay,
            builder: (context, focused) =>
                _buildSingleButton(focused, 'Guarda', Icons.play_arrow_rounded),
          ),
          _DownloadChip(
            pluginId: widget.pluginId,
            mediaId: widget.mediaId,
            preferredSourceLabel:
                _sources.isNotEmpty ? _sources.first.label : '',
            itemTitle: widget.itemTitle,
            posterUrl: posterForMovie(
              coverUrl: widget.coverUrl,
              fanartUrl: widget.fanartUrl,
              posterUrl: widget.posterUrl,
            ),
            focusNode: _downloadFn,
            onLeft: () => _watchFn.requestFocus(),
            onRight: () => _moveChip(_downloadFn, 1, _watchFn.requestFocus),
          ),
          ..._extraChips(_watchFn.requestFocus),
        ],
      );
    }

    // Più sorgenti → selezione lingua (una sola → lingua disponibile)
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _sources.length == 1 ? 'LINGUA DISPONIBILE' : 'SELEZIONA LINGUA',
          style: TextStyle(
            color: AppTheme.textLow,
            fontSize: MediaQuery.sizeOf(context).height * (11.0 / 1080.0),
            fontWeight: FontWeight.w700,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (int i = 0; i < _sources.length; i++)
              PopupPlayButton(
                label:
                    _sources[i].label.isNotEmpty ? _sources[i].label : 'Guarda',
                focusNode: _sourceFn(i),
                autofocus: i == 0,
                // Preferred language first (preferredFirst).
                primary: i == 0,
                onTap: () => _play(context, _sources[i]),
                onLeft: i > 0 ? () => _sourceFn(i - 1).requestFocus() : null,
                onRight: i < _sources.length - 1
                    ? () => _sourceFn(i + 1).requestFocus()
                    : _focusAfterPlay,
              ),
            _DownloadChip(
              pluginId: widget.pluginId,
              mediaId: widget.mediaId,
              preferredSourceLabel: _sources.first.label,
              itemTitle: widget.itemTitle,
              posterUrl: posterForMovie(
                coverUrl: widget.coverUrl,
                fanartUrl: widget.fanartUrl,
                posterUrl: widget.posterUrl,
              ),
              focusNode: _downloadFn,
              onLeft: () => _sourceFn(_sources.length - 1).requestFocus(),
              onRight: () => _moveChip(_downloadFn, 1,
                  () => _sourceFn(_sources.length - 1).requestFocus()),
            ),
            ..._extraChips(() => _sourceFn(_sources.length - 1).requestFocus()),
          ],
        ),
      ],
    );
  }

  Widget _buildSingleButton(bool focused, String label, IconData icon) {
    final sh = MediaQuery.sizeOf(context).height;
    return AnimatedContainer(
      duration: AppScale.motion(const Duration(milliseconds: 150)),
      padding: EdgeInsets.symmetric(
          horizontal: sh * (40.0 / 1080.0), vertical: sh * (18.0 / 1080.0)),
      decoration: BoxDecoration(
        color: focused ? AppTheme.primary : Colors.white24,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          // Always 1: see detailsSecondaryChip.
          color: focused ? AppTheme.primary : AppTheme.textLow,
          width: 1,
        ),
        boxShadow: focused && AppScale.effects
            ? [
                BoxShadow(
                    color: AppTheme.primary.withValues(alpha: 0.45),
                    blurRadius: 20,
                    spreadRadius: 2)
              ]
            : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          color: AppTheme.textHigh,
          fontSize: sh * (20.0 / 1080.0),
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

// Renders nothing until ListPlugins confirms the plugin actually has the
// "download" capability — same lazy self-check as download_button.dart's
// DownloadButton (mobile/desktop/web). No explicit FocusNode/onUp/onLeft
// wiring, matching this file's own play button(s): they don't either, and
// rely on Flutter's default focus traversal across this Wrap.
class _DownloadChip extends StatefulWidget {
  final String pluginId;
  final String mediaId;
  final String preferredSourceLabel;
  final String itemTitle;
  final String posterUrl;
  // Optional — lets the caller chain D-pad navigation in from the watch/
  // language button(s) to its left, since this chip's own visibility is
  // only known once _check() resolves (see _DownloadChipState), so the
  // caller can't just assume it's there to traverse past implicitly.
  final FocusNode? focusNode;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;

  const _DownloadChip({
    required this.pluginId,
    required this.mediaId,
    required this.preferredSourceLabel,
    required this.itemTitle,
    required this.posterUrl,
    this.focusNode,
    this.onLeft,
    this.onRight,
  });

  @override
  State<_DownloadChip> createState() => _DownloadChipState();
}

class _DownloadChipState extends State<_DownloadChip> {
  bool? _supported; // null = still checking
  // A failed ListPlugins is not the answer "this plugin can't download", it's
  // "I hadn't managed to ask": stay on the unverified state and ask again with
  // a bounded backoff (see download_button.dart's _DownloadButtonState).
  static const _retryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
  ];
  int _failures = 0;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    _check();
    DownloadedIndex.instance.refresh();
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    try {
      final plugins = await getIt<MediaRepository>().listPlugins();
      if (!mounted) return;
      final plugin =
          plugins.where((p) => p.pluginId == widget.pluginId).firstOrNull;
      setState(
          () => _supported = plugin != null && pluginSupportsDownload(plugin));
    } catch (_) {
      if (!mounted || _failures >= _retryDelays.length) return;
      _retry = Timer(_retryDelays[_failures++], () {
        if (mounted) _check();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_supported != true) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: DownloadedIndex.instance,
      builder: (context, _) => _chip(context,
          DownloadedIndex.instance.has(widget.pluginId, widget.mediaId)),
    );
  }

  // [done]: already downloaded (or on its way) — focusable as before, not
  // offered again.
  Widget _chip(BuildContext context, bool done) {
    return TvFocusable(
      focusNode: widget.focusNode,
      onLeft: widget.onLeft,
      onRight: widget.onRight,
      onActivate: done
          ? () {}
          : () => pushTvDownloadOptions(
                context,
                pluginId: widget.pluginId,
                preferredSourceLabel: widget.preferredSourceLabel,
                target: DownloadTarget(
                  mediaId: widget.mediaId,
                  streamId: '',
                  title: widget.itemTitle,
                  poster: widget.posterUrl,
                ),
              ),
      builder: (context, focused) => detailsSecondaryChip(
          context,
          focused,
          done ? Icons.download_done_rounded : Icons.download_rounded,
          done ? 'Scaricato' : 'Scarica'),
    );
  }
}
