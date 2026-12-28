// Part of home_screen.dart — split out for readability (plan 2e). The library
// file holds the shared imports plus the _HomeFsm enum and the HomeScreen
// entry point; private identifiers are shared across all parts.
part of '../home_screen.dart';

// ── Continue watching strip ────────────────────────────────────────────────────

class _ContinueWatchingStrip extends StatefulWidget {
  final List<ContinueWatchingItem> items;
  final void Function(FocusNode) onFirstCardFocus;
  final void Function(ContinueWatchingItem)? onItemFocused;
  final VoidCallback onOpenNav;
  final VoidCallback? onNavigateUp;
  final VoidCallback? onNavigateDown;
  final void Function(LogicalKeyboardKey key, bool isDown)?
      onNavigateHoldChanged;

  const _ContinueWatchingStrip({
    super.key,
    required this.items,
    required this.onFirstCardFocus,
    required this.onOpenNav,
    this.onItemFocused,
    this.onNavigateUp,
    this.onNavigateDown,
    this.onNavigateHoldChanged,
  });

  @override
  State<_ContinueWatchingStrip> createState() => _ContinueWatchingStripState();
}

class _ContinueWatchingStripState extends State<_ContinueWatchingStrip> {
  int _focusedIndex = 0;
  // First card in view (see edgeScrollFirst).
  int _first = 0;
  late List<FocusNode> _fns;
  final _cards = BuiltCards();

  double _cardW = 0;
  double _cardH = 0;
  double _cardGap = 0;
  double _hPad = 0;
  double _scaleOvf = 0;
  double _avail = 0;

  // How many landscape cards actually fit in the strip's own width at the
  // card size computed below — replaces a fixed slot count now that the
  // card's width is derived from a target height (see didChangeDependencies)
  // rather than the other way around, so it isn't fixed either.
  int get _visibleCards =>
      ((_avail + _cardGap) / (_cardW + _cardGap)).floor().clamp(1, 999);

  @override
  void initState() {
    super.initState();
    _buildFocusNodes(initialFocus: true);
  }

  // Called by _StandardHomeShellState (via GlobalKey) whenever this strip
  // becomes the shown row — the strip stays mounted across plugin re-visits,
  // so its own initState self-focus only runs the first time. Returns
  // whether the node is real (attached + focusable), i.e. the request will
  // actually take.
  bool focusFirstCard() {
    if (_fns.isEmpty) return false;
    final n = _fns[0];
    if (n.context == null || !n.canRequestFocus) return false;
    n.requestFocus();
    widget.onFirstCardFocus(n);
    widget.onItemFocused?.call(widget.items[0]);
    return true;
  }

  @override
  void didUpdateWidget(_ContinueWatchingStrip old) {
    super.didUpdateWidget(old);
    _cards.clear();
    if (old.items.length != widget.items.length) {
      final prevFocused = _focusedIndex;
      // Only restore focus into the strip if it already had focus somewhere
      // inside it — otherwise a background reload (e.g. LoadContinueWatchingEvent
      // firing while the user has since moved into the side nav or elsewhere)
      // yanks focus back into this strip out from under them. Same guard as
      // card_carousel_block_view.dart's _FixedCarouselView/_LiveRowView.
      // A removal started from this strip's own context menu counts as
      // "had focus" even if the dialog's focus hand-back hasn't landed yet
      // when the shorter list arrives.
      final hadFocus = anyHasFocus(_fns) || _removalPending;
      _removalPending = false;
      for (final n in _fns) {
        n.dispose();
      }
      _buildFocusNodes(initialFocus: false);
      // Move focus to nearest valid index after deletion.
      // Guard against empty list: clamp(0, -1) throws ArgumentError.
      if (widget.items.isNotEmpty && hadFocus) {
        final target = prevFocused.clamp(0, widget.items.length - 1);
        if (target < _fns.length) {
          _focusedIndex = target;
          final item = widget.items[target];
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _fns[target].requestFocus();
            // Explicitly: the node listener only reports a *changed* index,
            // and after removing the focused entry the index is usually the
            // same — just holding a different item now. Without this the
            // hero kept showing the removed entry's metadata.
            widget.onItemFocused?.call(item);
          });
        }
      }
    } else if (!identical(old.items, widget.items) &&
        _focusedIndex < widget.items.length) {
      // Same count but a reload swapped in fresh instances (e.g. the just-
      // watched entry got updated metadata) — re-notify for the focused
      // card so the hero picks up the new data without a focus move.
      // Deferred: onItemFocused calls setState on an ancestor, which can't
      // run during this didUpdateWidget.
      final focusedItem = widget.items[_focusedIndex];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onItemFocused?.call(focusedItem);
      });
    }
  }

  void _buildFocusNodes({required bool initialFocus}) {
    _fns = List.generate(widget.items.length, (_) => FocusNode());
    for (var i = 0; i < _fns.length; i++) {
      final idx = i;
      _fns[idx].addListener(() {
        if (_fns[idx].hasFocus && _focusedIndex != idx) {
          // Only a step that moves the row builds it: each card draws its
          // own focus.
          final moves = edgeScrollFirst(
                  first: _first,
                  focused: idx,
                  visible: _visibleCards,
                  count: widget.items.length) !=
              _first;
          _focusedIndex = idx;
          if (moves) setState(() {});
          widget.onItemFocused?.call(widget.items[idx]);
        }
      });
    }
    if (_fns.isNotEmpty && initialFocus) {
      widget.onFirstCardFocus(_fns[0]);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _fns[0].requestFocus();
          widget.onItemFocused?.call(widget.items[0]);
        }
      });
    }
  }

  // Called every time MediaQuery changes (window resize, orientation, etc.)
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cards.clear();
    final screenW = MediaQuery.sizeOf(context).width;
    final baseHPad = AppScale.catalogHPadRatio(screenW);
    final baseGap = AppScale.catalogGapRatio(screenW);
    _avail = screenW - baseHPad * 2;
    // Height matches the poster carousels' own card height (same
    // _kVisibleCards/formula they use, see card_carousel_block_view.dart)
    // instead of being computed from a fixed CW-only visible-card count —
    // landscape (16:9) cards sized that way used to end up roughly half as
    // tall as the poster rows right below them, reading as a visibly
    // smaller, lower-priority strip on the same screen.
    final posterCardW =
        (_avail - baseGap * (_kVisibleCards - 1)) / _kVisibleCards;
    _cardH = posterCardW * 1.5;
    _cardW = _cardH * 16 / 9; // keep the landscape aspect at that height
    // A landscape card is much wider than a poster card at the same
    // height, so the same shared focus scale (AppScale.focusScaleCard)
    // overflows far more in absolute pixels here — left unaccounted for,
    // the focused card visibly overlapped its neighbour, and this strip's
    // own leading edge sat further left than the poster carousels' below
    // it once their own (much smaller) overflow is factored in. Reserve
    // exactly the extra overflow versus a poster card at the same scale,
    // so neighbouring cards never overlap and both rows' focused-card
    // edges line up.
    final overflowCW = _cardW * (AppScale.focusScaleCard - 1) / 2;
    final overflowPoster = posterCardW * (AppScale.focusScaleCard - 1) / 2;
    _hPad = baseHPad + (overflowCW - overflowPoster);
    _cardGap = baseGap + overflowCW;
    _scaleOvf = _cardH * 0.08;
  }

  bool get _mayStep => RowHoldPacer.mayStep(RowHoldPacer.paceFor(
      _cardW + _cardGap, MediaQuery.sizeOf(context).width));

  // Mirrors card_carousel_block_view.dart: a fresh Left press steps back a
  // card or opens the side nav on the first one; a held Left (routed to
  // _navigateLeftRepeat by the card via HeldKeyGate) only ever steps.
  void _navigateLeft(int i) {
    if (!_mayStep) return;
    if (i > 0) {
      _fns[i - 1].requestFocus();
    } else {
      widget.onOpenNav();
    }
  }

  void _navigateLeftRepeat(int i) {
    if (!_mayStep) return;
    if (i > 0) _fns[i - 1].requestFocus();
  }

  @override
  void dispose() {
    for (final n in _fns) {
      n.dispose();
    }
    super.dispose();
  }

  // Back leaves the home (PopScope's exit-confirm), it doesn't open the
  // side nav — same as the catalog rows.
  void _onBack() {
    if (consumeBackEvent()) Navigator.of(context).maybePop();
  }

  void _onTap(BuildContext ctx, ContinueWatchingItem item) {
    // Shared with the mobile card and the details "Riprendi" buttons — see
    // continue_watching_launch.dart for what each field is for.
    PlayerLaunchGuard.push(
      GoRouter.of(ctx),
      '/player/${item.providerID}/${Uri.encodeComponent(item.playableID)}',
      extra: continueWatchingPlayerExtra(item),
    );
  }

  bool _removalPending = false;

  void _onDelete(BuildContext ctx, ContinueWatchingItem item) {
    _removalPending = true;
    // A removal that fails never shortens the list — don't let the flag
    // linger and pull focus back here on some later background reload.
    Future.delayed(const Duration(seconds: 5), () => _removalPending = false);
    ctx.read<ContinueWatchingBloc>().add(
          RemoveContinueWatchingEvent(item.providerID, item.playableID),
        );
  }

  // parentID resolves to the *series* when this item is an episode (see
  // _onTap's own lookupId logic above for the same rule) — for a movie it's
  // empty, so playableID (the movie's own mediaId) is the right fallback.
  // The same "Dettagli" popup as every other card (plot, cast…), whose
  // "Episodi" / "Vai ai dettagli" goes on to the page this used to open.
  void _onDetails(BuildContext ctx, ContinueWatchingItem item) {
    final lookupId = item.parentID.isNotEmpty ? item.parentID : item.playableID;
    final router = GoRouter.of(ctx);
    showDialog<void>(
      animationStyle: AppScale.dialogAnimation,
      context: ctx,
      barrierColor: Colors.black.withValues(alpha: 0.70),
      builder: (dialogCtx) => MediaDetailsPopup(
        pluginId: item.providerID,
        item: CatalogItem(
            id: lookupId,
            title: item.showTitle.isNotEmpty ? item.showTitle : item.title),
        onOpen: () {
          Navigator.of(dialogCtx).pop();
          // A podcast opens on its episodes: the film page has none.
          PluginKinds.isAudio(item.providerID)
              ? router.push(
                  '/browse/${item.providerID}/${Uri.encodeComponent(lookupId)}',
                  extra: item.showTitle)
              : router.push(
                  '/details/${item.providerID}/${Uri.encodeComponent(lookupId)}');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _first = edgeScrollFirst(
        first: _first,
        focused: _focusedIndex,
        visible: _visibleCards,
        count: widget.items.length);
    final scrollIdx = _first;
    final translateX = scrollIdx * (_cardW + _cardGap);

    // Windowed rendering, same as card_carousel_block_view.dart: build only
    // the cards that fit the width plus a small buffer on each side. The row
    // is capped at the repository's 20 items and only ~5-7 of them fit here,
    // so the rest were pure cost — 20 posters fetched and a whole Row rebuilt
    // on every D-pad step. Single-step navigation always targets an index
    // inside this window, so no frame-delay workaround is needed.
    const kBuf = 3;
    final winStart = (scrollIdx - kBuf).clamp(0, widget.items.length);
    final winEnd =
        (scrollIdx + _visibleCards + kBuf).clamp(0, widget.items.length);
    final winOffX = winStart * (_cardW + _cardGap);
    _cards.keep(winStart, winEnd, size: (_cardW, _cardH));

    final row = Padding(
      padding: EdgeInsets.only(left: _hPad + winOffX),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: _cardGap,
        children: [
          for (var i = winStart; i < winEnd; i++)
            _cards.at(
                i,
                () => RepaintBoundary(
                    key: ValueKey(i),
                    child: _ContinueWatchingCard(
                      item: widget.items[i],
                      focusNode: _fns[i],
                      width: _cardW,
                      height: _cardH,
                      scaleOvf: _scaleOvf,
                      onTap: () => _onTap(context, widget.items[i]),
                      onDetails: () => _onDetails(context, widget.items[i]),
                      onDelete: () => _onDelete(context, widget.items[i]),
                      onLeft: () => _navigateLeft(i),
                      onLeftRepeat: () => _navigateLeftRepeat(i),
                      onRight: i < _fns.length - 1
                          ? () {
                              if (_mayStep) _fns[i + 1].requestFocus();
                            }
                          : null,
                      onUp: widget.onNavigateUp,
                      onDown: widget.onNavigateDown,
                      onHoldChanged: widget.onNavigateHoldChanged,
                      onEsc: _onBack,
                    ))),
        ],
      ),
    );

    return RowHoldPaced(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: _cardH + _scaleOvf * 2,
            child: ClipRect(
              child: OverflowBox(
                maxWidth: double.infinity,
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: _scaleOvf),
                  child: RowGlide(
                      offset: translateX,
                      stride: _cardW + _cardGap,
                      child: row),
                ),
              ),
            ),
          ),
          SizedBox(height: MediaQuery.sizeOf(context).height * (20.0 / 1080.0)),
          SizedBox(height: MediaQuery.sizeOf(context).height * (24.0 / 1080.0)),
        ],
      ),
    );
  }
}

// mm:ss (or h:mm:ss past an hour) — the point a continue-watching item was
// stopped at, same clock format the player's own seek bar uses.
String _fmtClock(double seconds) {
  final total = seconds.round().clamp(0, 359999);
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : m.toString();
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

// Coarser than _fmtClock on purpose — "how much is left" reads better as a
// rounded minute count than a literal countdown clock.
String _fmtRemaining(double secondsLeft) {
  final mins = (secondsLeft / 60).round();
  if (mins < 1) return 'meno di 1 min rimanente';
  if (mins < 60) return '$mins min rimanenti';
  final h = mins ~/ 60;
  final m = mins % 60;
  return m > 0 ? '${h}h ${m}min rimanenti' : '${h}h rimanenti';
}

class _ContinueWatchingCard extends StatefulWidget {
  final ContinueWatchingItem item;
  final FocusNode focusNode;
  final double width;
  final double height;
  final double scaleOvf;
  final VoidCallback onTap;
  final VoidCallback? onDetails;
  final VoidCallback? onDelete;
  final VoidCallback? onLeft;
  // See _PosterCardView.onLeftRepeat in card_carousel_block_view.dart.
  final VoidCallback? onLeftRepeat;
  final VoidCallback? onRight;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  // Distinct from onUp — see _PosterCardView.onEsc's doc in
  // card_carousel_block_view.dart for why: onUp here means "focus the
  // search bar" (this strip is the topmost row), so Back used to silently
  // open search instead of the side nav.
  final VoidCallback? onEsc;
  // See _PosterCardView.onHoldChanged's doc in card_carousel_block_view.dart.
  final void Function(LogicalKeyboardKey key, bool isDown)? onHoldChanged;

  const _ContinueWatchingCard({
    required this.item,
    required this.focusNode,
    required this.width,
    required this.height,
    required this.scaleOvf,
    required this.onTap,
    this.onDetails,
    this.onDelete,
    this.onLeft,
    this.onLeftRepeat,
    this.onRight,
    this.onUp,
    this.onDown,
    this.onEsc,
    this.onHoldChanged,
  });

  @override
  State<_ContinueWatchingCard> createState() => _ContinueWatchingCardState();
}

class _ContinueWatchingCardState extends State<_ContinueWatchingCard> {
  bool _focused = false;
  bool _selectHeld = false;
  bool _contextMenuShown = false;
  final _leftGate = HeldKeyGate();
  // Wall-clock hold detection for OK/Enter — HDMI-CEC boxes deliver a
  // KeyDown then a KeyUp with no KeyRepeatEvent in between, so a held OK on
  // CEC never tripped the repeat-only branch below and always read as a
  // tap. The timer fires the context menu independently of repeats (same
  // approach _PosterCardView already uses in card_carousel_block_view.dart).
  Timer? _holdTimer;
  // Resting on a card is the strongest "about to resume" signal the home
  // has: warm the exact stream the tap will resume (playableID, see
  // continueWatchingPlayerExtra). Passing over it cancels before the delay.
  WarmTicket? _warm;

  void _onFocusChange(bool v) {
    setState(() => _focused = v);
    if (!v) {
      // An OK still down when the focus goes: its release lands elsewhere.
      _holdTimer?.cancel();
      _selectHeld = false;
      _contextMenuShown = false;
    }
    _warm?.cancel();
    _warm = v
        ? getIt<StreamWarmer>().schedule(
            widget.item.providerID, () async => widget.item.playableID)
        : null;
  }

  @override
  void dispose() {
    _warm?.cancel();
    _holdTimer?.cancel();
    _leftGate.dispose();
    super.dispose();
  }

  void _showContextMenu(BuildContext ctx) {
    showDialog<void>(
      animationStyle: AppScale.dialogAnimation,
      context: ctx,
      barrierColor: Colors.black54,
      builder: (dialogCtx) => _CwContextMenu(
        title: widget.item.showTitle.isNotEmpty &&
                widget.item.showTitle.toLowerCase() !=
                    widget.item.title.toLowerCase()
            ? '${widget.item.showTitle} · ${widget.item.title}'
            : widget.item.title,
        onDetails: () {
          Navigator.of(dialogCtx).pop();
          widget.onDetails?.call();
        },
        onRemove: () {
          Navigator.of(dialogCtx).pop();
          widget.onDelete?.call();
        },
        onCancel: () => Navigator.of(dialogCtx).pop(),
      ),
    );
  }

  // One spoken control for screen readers: what resumes, and where.
  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final name = it.showTitle.isNotEmpty &&
            it.showTitle.toLowerCase() != it.title.toLowerCase()
        ? '${it.showTitle}, ${it.title}'
        : it.title;
    return Semantics(
      container: true,
      button: true,
      label: 'Riprendi $name',
      excludeSemantics: true,
      child: _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    // Was a magic 1.08 — shared with every other card in the app so CW
    // doesn't scale differently from the poster/live rows right below it.
    final scale = _focused ? AppScale.focusScaleCard : 1.0;
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: _onFocusChange,
      onKeyEvent: (_, event) {
        // See _PosterCardView's onKeyEvent in card_carousel_block_view.dart
        // for why arrowUp/arrowDown report onHoldChanged on both press and
        // release instead of relying on native key-repeat.
        if (event is KeyUpEvent &&
            (event.logicalKey == LogicalKeyboardKey.arrowUp ||
                event.logicalKey == LogicalKeyboardKey.arrowDown)) {
          widget.onHoldChanged?.call(event.logicalKey, false);
          return KeyEventResult.ignored;
        }
        // Swallow held-arrow repeats when the parent drives its own
        // hold-repeat timer — see the matching note in
        // card_carousel_block_view.dart's _PosterCardView: an unhandled
        // KeyRepeatEvent bubbles to Flutter's default directional traversal
        // and ping-pongs focus between this strip and the search bar,
        // flickering quick search while Up is held.
        if (event is KeyRepeatEvent &&
            widget.onHoldChanged != null &&
            (event.logicalKey == LogicalKeyboardKey.arrowUp ||
                event.logicalKey == LogicalKeyboardKey.arrowDown)) {
          return KeyEventResult.handled;
        }
        // Left key-up → feed the gate so the next Left press reads as fresh.
        if (event is KeyUpEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _leftGate.isRepeat(event);
          return KeyEventResult.ignored;
        }
        // Held Left → step card-to-card, never open the side nav.
        if (event is KeyRepeatEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _leftGate.isRepeat(event);
          (widget.onLeftRepeat ?? widget.onLeft)?.call();
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent) {
          if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
            (_leftGate.isRepeat(event)
                    ? (widget.onLeftRepeat ?? widget.onLeft)
                    : widget.onLeft)
                ?.call();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
            widget.onRight?.call();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
            widget.onUp?.call();
            widget.onHoldChanged?.call(event.logicalKey, true);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
            widget.onDown?.call();
            widget.onHoldChanged?.call(event.logicalKey, true);
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.delete ||
              event.logicalKey == LogicalKeyboardKey.backspace) {
            widget.onDelete?.call();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.escape ||
              event.logicalKey == LogicalKeyboardKey.goBack) {
            final cb = widget.onEsc ?? widget.onUp;
            cb?.call();
            return cb != null ? KeyEventResult.handled : KeyEventResult.ignored;
          }
        }
        // OK/Enter: hold = context menu, tap = play
        final isOk = event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter;
        if (isOk) {
          if (event is KeyDownEvent) {
            if (!_selectHeld) {
              _selectHeld = true;
              _contextMenuShown = false;
              _holdTimer?.cancel();
              _holdTimer = Timer(const Duration(milliseconds: 500), () {
                if (!mounted || !_selectHeld || _contextMenuShown) return;
                _contextMenuShown = true;
                _showContextMenu(context);
              });
            }
            return KeyEventResult.handled;
          }
          // OS-level repeat (physical remotes): fire the menu immediately.
          if (event is KeyRepeatEvent && _selectHeld && !_contextMenuShown) {
            _holdTimer?.cancel();
            _contextMenuShown = true;
            _showContextMenu(context);
            return KeyEventResult.handled;
          }
          if (event is KeyUpEvent && _selectHeld) {
            _holdTimer?.cancel();
            if (!_contextMenuShown) widget.onTap();
            _selectHeld = false;
            _contextMenuShown = false;
            return KeyEventResult.handled;
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedScale(
        scale: scale,
        duration: AppScale.focusDuration,
        curve: AppScale.focusCurve,
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: widget.width,
          height: widget.height,
          child: Stack(
            children: [
              // Poster / thumbnail
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: widget.item.poster.isNotEmpty
                      ? CachedNetworkImage(
                          // Web-only, no-op on every other platform — see image_sizing.dart's
                          // "ImageRenderMethodForWeb.HttpGet" section for why every
                          // CachedNetworkImage call site in the app sets this.
                          imageRenderMethodForWeb:
                              ImageRenderMethodForWeb.HttpGet,
                          imageUrl: posterSrc(widget.item.poster,
                              cacheWidthFor(context, widget.width),
                              proxy: true),
                          fit: BoxFit.cover,
                          memCacheWidth: cacheWidthFor(context, widget.width),
                          fadeInDuration: AppScale.motion(
                              const Duration(milliseconds: 200)),
                          errorWidget: (_, __, ___) =>
                              const ColoredBox(color: Color(0xFF1A1A2A)),
                        )
                      : const ColoredBox(color: Color(0xFF1A1A2A)),
                ),
              ),
              // Tap / long-press area
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  onLongPress: () => _showContextMenu(context),
                ),
              ),
              // Focus ring
              if (_focused)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.primary, width: 3),
                      ),
                    ),
                  ),
                ),
              // Title gradient + text
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: const BorderRadius.only(
                        bottomLeft: Radius.circular(10),
                        bottomRight: Radius.circular(10),
                      ),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.82),
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        8,
                        widget.item.progressFraction > 0 ? 20 : 16,
                        8,
                        widget.item.progressFraction > 0 ? 14 : 10,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Series name (overline) — only when this is an
                          // episode and it isn't just a repeat of the title.
                          // "S{x} · E{y}" rides along on the same line when
                          // known, rather than adding its own row — see
                          // episode_poster.dart's episodeBadge().
                          Builder(builder: (_) {
                            final showOverline =
                                widget.item.showTitle.isNotEmpty &&
                                    widget.item.showTitle.toLowerCase() !=
                                        widget.item.title.toLowerCase();
                            final badge = episodeBadge(widget.item.seasonNumber,
                                widget.item.episodeNumber,
                                numbering: widget.item.episodeNumbering);
                            if (!showOverline && badge.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final text = showOverline
                                ? (badge.isEmpty
                                    ? widget.item.showTitle
                                    : '${widget.item.showTitle} · $badge')
                                : badge;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  text,
                                  style: TextStyle(
                                    color: AppTheme.textMid,
                                    // 11 → 15 (1080p): the smallest text
                                    // on the home, read from the sofa.
                                    fontSize: AppScale.space(context, 15),
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 0.3,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 2),
                              ],
                            );
                          }),
                          Text(
                            widget.item.title,
                            style: TextStyle(
                              color: AppTheme.textHigh,
                              fontSize: AppScale.space(context, 20),
                              fontWeight: FontWeight.w700,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (widget.item.totalTime > 0) ...[
                            const SizedBox(height: 3),
                            Text(
                              '${_fmtClock(widget.item.progressTime)} · '
                              '${_fmtRemaining(widget.item.totalTime - widget.item.progressTime)}',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: AppScale.space(context, 15),
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // "Nuovo episodio": the bottom holds title and progress.
              ...cardBadgeOverlay(widget.item.badge,
                  top: true, fontSize: AppScale.caption(context)),
              // Progress bar — on top of gradient, well visible. Clipped
              // to the whole card's rounded shape: clipping just the 5 px
              // bar shrinks its corner radius to fit, so its ends stuck
              // out past the card's rounded corners.
              if (widget.item.progressFraction > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: SizedBox(
                          height: 5,
                          width: double.infinity,
                          child: LinearProgressIndicator(
                            value: widget.item.progressFraction,
                            backgroundColor:
                                AppTheme.textHigh.withValues(alpha: 0.22),
                            valueColor:
                                const AlwaysStoppedAnimation(AppTheme.primary),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── CW context menu ────────────────────────────────────────────────────────────

class _CwContextMenu extends StatefulWidget {
  final String title;
  final VoidCallback onDetails;
  final VoidCallback onRemove;
  final VoidCallback onCancel;

  const _CwContextMenu({
    required this.title,
    required this.onDetails,
    required this.onRemove,
    required this.onCancel,
  });

  @override
  State<_CwContextMenu> createState() => _CwContextMenuState();
}

class _CwContextMenuState extends State<_CwContextMenu> {
  final _detailsFn = FocusNode();
  final _removeFn = FocusNode();
  final _cancelFn = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _detailsFn.requestFocus();
    });
  }

  @override
  void dispose() {
    _detailsFn.dispose();
    _removeFn.dispose();
    _cancelFn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              color: const Color(0xFF14141F),
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    style: const TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 24),
                  CwMenuButton(
                    focusNode: _detailsFn,
                    icon: Icons.info_outline_rounded,
                    label: 'Dettagli',
                    color: AppTheme.textMid,
                    onTap: widget.onDetails,
                    onUp: null,
                    onDown: () => _removeFn.requestFocus(),
                  ),
                  const SizedBox(height: 8),
                  CwMenuButton(
                    focusNode: _removeFn,
                    icon: Icons.delete_outline_rounded,
                    label: 'Rimuovi dai continua a guardare',
                    color: const Color(0xFFef4444),
                    onTap: widget.onRemove,
                    onUp: () => _detailsFn.requestFocus(),
                    onDown: () => _cancelFn.requestFocus(),
                  ),
                  const SizedBox(height: 8),
                  CwMenuButton(
                    focusNode: _cancelFn,
                    icon: Icons.close_rounded,
                    label: 'Annulla',
                    color: AppTheme.textMid,
                    onTap: widget.onCancel,
                    onUp: () => _removeFn.requestFocus(),
                    onDown: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkeletonRow extends StatelessWidget {
  final bool featured;
  const _SkeletonRow({this.featured = false});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final visibleCards = featured ? _kVisibleCardsFeatured : _kVisibleCards;
        final screenW = constraints.maxWidth;
        final hPad = AppScale.catalogHPadRatio(screenW);
        final cardGap = AppScale.catalogGapRatio(screenW);
        final avail = screenW - hPad * 2;
        final cardW = (avail - cardGap * (visibleCards - 1)) / visibleCards;
        final cardH = cardW * 3 / 2;

        return SizedBox(
          height: cardH,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: visibleCards,
            itemBuilder: (_, __) => Padding(
              padding: EdgeInsets.only(right: cardGap),
              child: Container(
                width: cardW,
                height: cardH,
                decoration: const BoxDecoration(
                  color: Color(0xFF1A1A2A),
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
