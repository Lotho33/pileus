// Part of home_screen.dart — split out for readability (plan 2e). The library
// file holds the shared imports plus the _HomeFsm enum and the HomeScreen
// entry point; private identifiers are shared across all parts.
part of '../home_screen.dart';

// ── Context menu shown on long-press of a catalog card ────────────────────────

class _CardContextMenu extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  // True when the catalog this item came from backs a live_refresh task
  // (proto: CatalogDef.live_refreshable) — e.g. sport's "Live Ora". Adds an
  // "Aggiorna ora" entry that calls PluginService.TriggerRefresh instead of
  // waiting for the plugin's own cron schedule.
  final bool liveRefreshable;

  const _CardContextMenu({
    required this.pluginId,
    required this.item,
    this.liveRefreshable = false,
  });

  @override
  State<_CardContextMenu> createState() => _CardContextMenuState();
}

class _CardContextMenuState extends State<_CardContextMenu> {
  late final List<({IconData icon, String label, VoidCallback action})> _items;
  late final List<FocusNode> _fns;

  bool get _isSeries => widget.item.mediaType == 'series';
  // Dettagli/Riproduci/Episodi assume a catalog/details item shape this
  // dialog was originally built for (series/movie/episode) — a live item
  // reached only via the liveRefreshable bypass below skips them rather
  // than risk those flows on a media type they were never verified against.
  bool get _isCatalogable => widget.item.mediaType != 'live';
  // What "La mia lista" holds: titles with a details page to come back to.
  bool get _savable =>
      widget.item.mediaType == 'series' || widget.item.mediaType == 'movie';

  @override
  void initState() {
    super.initState();
    _items = [
      if (_isCatalogable) ...[
        (
          icon: Icons.info_outline_rounded,
          label: 'Dettagli',
          action: _openDetailsPopup,
        ),
        // A series' episodes are one press away in Dettagli ("Episodi" in
        // its bottom bar), so the menu doesn't repeat it.
        if (!_isSeries)
          (
            icon: Icons.play_arrow_rounded,
            label: 'Riproduci',
            action: _openPlay,
          ),
        if (MyList.instance.supported && _savable)
          MyList.instance.contains(widget.pluginId, widget.item.id)
              ? (
                  icon: Icons.check_rounded,
                  label: 'Rimuovi da La mia lista',
                  action: _toggleMyList,
                )
              : (
                  icon: Icons.add_rounded,
                  label: 'Aggiungi a La mia lista',
                  action: _toggleMyList,
                ),
      ],
      if (widget.liveRefreshable)
        (
          icon: Icons.refresh_rounded,
          label: 'Aggiorna ora',
          action: _triggerRefresh,
        ),
      // A plain way out besides Back, as in every other popup.
      (
        icon: Icons.close_rounded,
        label: 'Annulla',
        action: () => Navigator.of(context).pop(),
      ),
    ];
    _fns = List.generate(_items.length, (_) => FocusNode());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fns[0].requestFocus();
    });
  }

  @override
  void dispose() {
    for (final f in _fns) {
      f.dispose();
    }
    super.dispose();
  }

  void _openDetailsPopup() {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    showDialog<void>(
      animationStyle: AppScale.dialogAnimation,
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.70),
      builder: (dialogCtx) => MediaDetailsPopup(
        pluginId: widget.pluginId,
        item: widget.item,
        // Straight on from the popup, as on Vega: no close-then-reopen.
        onOpen: () {
          Navigator.of(dialogCtx).pop();
          final audioList =
              widget.item.isDir && isAudioMediaType(widget.item.mediaType);
          audioList
              ? router.push(
                  '/browse/${widget.pluginId}/${Uri.encodeComponent(widget.item.id)}',
                  extra: widget.item.title)
              : router.push(
                  '/details/${widget.pluginId}/${Uri.encodeComponent(widget.item.id)}',
                  extra: widget.item);
        },
      ),
    );
  }

  void _openPlay() {
    final router = GoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    _fetchAndPlay(router, messenger);
  }

  void _toggleMyList() {
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    toggleMyListWithFeedback(
        messenger, MyList.itemFrom(widget.pluginId, widget.item));
  }

  void _triggerRefresh() {
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    _requestRefresh(messenger);
  }

  // Non-blocking on the core side (see TriggerRefreshResponse's doc) — this
  // just reports whether the refresh actually started, it doesn't wait for
  // it to finish. ok=false (e.g. a task already in flight) is an expected,
  // routine outcome here, not an error path.
  Future<void> _requestRefresh(ScaffoldMessengerState messenger) async {
    try {
      final res =
          await getIt<MediaRepository>().triggerRefresh(widget.pluginId);
      messenger.showSnackBar(SnackBar(
        content: Text(res.message.isNotEmpty
            ? res.message
            : (res.ok
                ? 'Aggiornamento avviato.'
                : 'Impossibile avviare l\'aggiornamento.')),
      ));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
            content: Text('Impossibile avviare l\'aggiornamento: '
                '${friendlyOperationErrorMessage(e)}')),
      );
    }
  }

  Future<void> _fetchAndPlay(
      GoRouter router, ScaffoldMessengerState messenger) async {
    try {
      final repo = getIt<MediaRepository>();
      final res = await repo.getStreams(widget.pluginId, widget.item.id);
      if (res.sources.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Nessuna sorgente disponibile.')),
        );
        return;
      }
      // La stessa regola di ogni altro Play (source_preference.dart): con
      // più versioni linguistiche il menu qui prendeva la prima listata dal
      // plugin e ignorava la lingua preferita del profilo, senza neppure
      // l'avviso del player. Stessa cosa per il guard: un doppio tap su
      // «Riproduci» pushava un route player per tap.
      final source = choosePlaySource(res.sources, pluginId: widget.pluginId)!;
      final notice = languageNotice(res.sources, source);
      PlayerLaunchGuard.push(
        router,
        '/player/${widget.pluginId}/${Uri.encodeComponent(source.id)}',
        extra: {
          'streamId': source.id,
          'title': widget.item.title,
          // La serie (una puntata) e il poster: senza questi la riga
          // Continue Watching che il player scrive resta senza serie né
          // poster, come ogni altro lancio dell'app.
          'parentId': widget.item.parentId,
          'poster': widget.item.posterUrl,
          'episodeList': <String>[],
          'episodeTitles': <String>[],
          'episodeIndex': -1,
          'allSeasonIds': <String>[],
          'allSeasonLabels': <String>[],
          'seasonIndex': 0,
          'pluginId': widget.pluginId,
          'sourceLabel': source.label,
          if (notice.isNotEmpty) 'languageNotice': notice,
        },
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
            content: Text('Impossibile avviare la riproduzione: '
                '${friendlyOperationErrorMessage(e)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      child: TvFocusable(
        canRequestFocus: false,
        onEsc: () => Navigator.of(context).pop(),
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                color: const Color(0xFF14141F),
                padding:
                    const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.item.title,
                      style: const TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 20),
                    for (var i = 0; i < _items.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      CwMenuButton(
                        focusNode: _fns[i],
                        icon: _items[i].icon,
                        label: _items[i].label,
                        color: AppTheme.textHigh,
                        onTap: _items[i].action,
                        onUp: i > 0 ? () => _fns[i - 1].requestFocus() : null,
                        onDown: i < _fns.length - 1
                            ? () => _fns[i + 1].requestFocus()
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Full metadata popup (loaded via gRPC) ─────────────────────────────────────
