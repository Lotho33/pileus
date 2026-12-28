// Part of card_carousel_block_view.dart — split out for readability (plan
// 2e). The library file holds the shared imports, the baseline ratio consts
// and the public API (CardCarouselInteraction, CarouselLoadMore,
// CardCarouselBlockView); private identifiers are shared across all parts.
part of '../card_carousel_block_view.dart';

// ── poster carousel — exactly _kVisibleCards slots, translate-scroll ───────
//
// Layout: LayoutBuilder gives availableWidth.
//   cardW = (avail - hPad*2 - cardGap*(_kVisibleCards-1)) / _kVisibleCards
//   cardH = cardW / (2/3)  [poster aspect]
// All _kVisibleCards cards are always laid out in a Row; scrolling is done by
// translating the Row left by (first card in view) * (cardW+spacing). Focus
// moves across the cards on screen and the row only slides near an edge
// (edgeScrollFirst — the same rule as pileus-vega's CarouselRow).
// No ListView → no clipping, no scroll controller, perfect geometry at all times.

/// Back on the home (home_view.dart): with focus on a carousel card past the
/// first, focus goes back to the first one and this returns true — a long
/// row otherwise took a long run of ← to get back to the start (and the
/// menu). False when focus isn't in a carousel or already on its first card.
bool carouselBackToStart() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  final state = ctx?.findAncestorStateOfType<_FixedCarouselViewState>();
  if (state == null || !state.mounted || state._focusedIndex == 0) {
    return false;
  }
  state._backToStart();
  return true;
}

class _FixedCarouselView extends StatefulWidget {
  final CardCarouselBlock block;
  final CardCarouselInteraction interaction;
  final int? visibleCardsOverride;
  final double? availableWidthOverride;
  final double? hPadOverride;
  final CarouselLoadMore? loadMore;

  const _FixedCarouselView({
    required this.block,
    required this.interaction,
    this.visibleCardsOverride,
    this.availableWidthOverride,
    this.hPadOverride,
    this.loadMore,
  });

  @override
  State<_FixedCarouselView> createState() => _FixedCarouselViewState();
}

const _kRevealCap = Duration(milliseconds: 1000);

class _FixedCarouselViewState extends State<_FixedCarouselView> {
  int _focusedIndex = 0;
  // A new row comes in whole, as in pileus-vega's CarouselRow: hidden until
  // the covers in view are decoded, then shown at once (faded in, outside
  // Hardware modesto) — not dark tiles filling in one by one. Never longer
  // than _kRevealCap. Laid out and focusable while hidden.
  bool _revealed = true;
  // First card in view (see edgeScrollFirst).
  int _first = 0;
  // Lazy, not List.generate(items.length) — items.length can be in the
  // hundreds (a full catalog row or search result set) while only ~13 cards
  // (visible + a small buffer) are ever actually rendered at once (see the
  // windowed build() below). Eagerly allocating one FocusNode per item, and
  // fully disposing+recreating all of them on every page-append, was pure
  // waste on the app's hottest widget (backs every home carousel and every
  // search result row).
  final Map<int, FocusNode> _fns = {};
  FocusNode _fnAt(int i) => _fns.putIfAbsent(i, () => FocusNode());

  final _cards = BuiltCards();

  double _cardW = 0;
  double _cardH = 0;
  double _cardGap = 0;
  double _hPad = 0;
  double _scaleOvf = 0;

  @override
  void initState() {
    super.initState();
    // Every new row waits, rows going by under a held ↑/↓ too (unlike
    // pileus-vega, which doesn't build them at all while skimming): shown
    // as they came, their covers popped in here and there.
    if (widget.block.items.isNotEmpty) {
      _revealed = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _waitForCovers());
    }
    // No addListener needed: Focus.onFocusChange in _PosterCardView already
    // calls onFocused for every focus change, including programmatic.
    //
    // Two distinct behaviors, deliberately not tied together: capturing the
    // first card's FocusNode (so a caller like search_screen.dart can move
    // focus there later, on an explicit down-arrow from the search bar)
    // always happens — it's cheap and harmless. Actually STEALING focus on
    // mount only happens when isFirstSection is true (home screen's single
    // active row). Search always passes isFirstSection: false for exactly
    // this reason: reloading results must never yank focus off the search
    // bar the user is still typing in.
    if (widget.block.items.isNotEmpty) {
      widget.interaction.onFirstCardFocus?.call(_fnAt(0));
      widget.interaction.onLastCardFocus
          ?.call(_fnAt(widget.block.items.length - 1));
    }
    if (widget.block.isFirstSection && widget.block.items.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fnAt(0).requestFocus();
      });
    }
  }

  // Real item slots + the trailing load-more card, if any.
  int get _slotCount =>
      widget.block.items.length + (widget.loadMore != null ? 1 : 0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cards.clear();
  }

  @override
  void didUpdateWidget(_FixedCarouselView old) {
    super.didUpdateWidget(old);
    _cards.clear();
    // The item list can change size after the carousel is already built (e.g.
    // a background catalog refresh, or search results replaced after a new
    // query). Nodes for indices that no longer exist must go; nodes for
    // indices still valid are kept as-is (no need to touch or recreate them —
    // that's the whole point of keying by index instead of a positional List).
    if (old.block.items.length != widget.block.items.length) {
      final prevFocused = _focusedIndex;
      // Only restore focus into the carousel if it already had focus
      // somewhere inside it — otherwise this steals focus from wherever
      // the user actually is (e.g. still typing in search_screen.dart's
      // search bar while a new, differently-sized result set replaces the
      // old one).
      final hadFocus = anyHasFocus(_fns.values);
      // Was focus on the trailing load-more card (its node lives at the old
      // items.length index) when the list grew? Then this was a load-more
      // append — keep focus on that same slot, which now holds the first
      // freshly-loaded item, so the user just scrolls right into the new
      // batch instead of being yanked back to the start of the row.
      final wasOnTrailing = old.loadMore != null &&
          widget.block.items.length > old.block.items.length &&
          (_fns[old.block.items.length]?.hasFocus ?? false);
      final newLen = widget.block.items.length;
      final keepUpTo = _slotCount; // valid indices are 0 .. keepUpTo-1
      _fns.removeWhere((i, n) {
        if (i >= keepUpTo) {
          n.dispose();
          return true;
        }
        return false;
      });
      if (newLen > 0) {
        final target = wasOnTrailing
            ? old.block.items.length.clamp(0, newLen - 1)
            : prevFocused.clamp(0, newLen - 1);
        _focusedIndex = target;
        if (hadFocus) _requestFocusReliable(target);
        widget.interaction.onLastCardFocus?.call(_fnAt(newLen - 1));
      } else {
        _focusedIndex = 0;
      }
    }
  }

  // A load-more append swaps the trailing card's own widget *type* at that
  // slot (the load-more card → a real poster card, see the keyed Row in
  // build() below) even though the same FocusNode is reused there — Flutter
  // has to fully unmount the old Focus element and mount a new one around
  // it, and the FocusManager's own end-of-frame housekeeping for that
  // detach can occasionally still be settling when a single
  // requestFocus() fired from the very next post-frame callback runs,
  // leaving the highlight stuck on nothing instead of landing on the first
  // newly-loaded card. One retry a frame later, only if the first attempt
  // didn't actually stick, clears that race without adding any visible
  // delay in the normal case.
  void _requestFocusReliable(int target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node = _fnAt(target);
      node.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!node.hasFocus) node.requestFocus();
      });
    });
  }

  // The covers in view (and one past), at the size the cards ask for, so
  // they're in the image cache when the row shows.
  Future<void> _waitForCovers() async {
    if (!mounted) return;
    final cw = cacheWidthFor(context, _cardW);
    final items = widget.block.items;
    final n = (_visibleSlots + 1).clamp(0, items.length);
    final loads = <Future<void>>[
      for (var i = 0; i < n; i++)
        if (items[i].imageUrl.isNotEmpty)
          precacheImage(
            ResizeImage.resizeIfNeeded(
                cw,
                null,
                CachedNetworkImageProvider(
                    posterSrc(items[i].imageUrl, cw, proxy: true),
                    imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet)),
            context,
            onError: (_, __) {},
          ),
    ];
    try {
      await Future.wait(loads).timeout(_kRevealCap);
    } catch (_) {}
    if (mounted && !_revealed) setState(() => _revealed = true);
  }

  int get _visibleCards =>
      widget.visibleCardsOverride ??
      (widget.block.featured && kFeaturedCarouselResizeEnabled
          ? _kVisibleCardsFeatured
          : _kVisibleCards);

  // A Top 10: the cards keep the size of the other rows' and each slot also
  // holds the number, so fewer slots fit; [_slotW] is the slot's width.
  bool get _ranked => widget.block.ranked;
  double _slotW = 0;
  int _visibleSlots = 0;

  // Recomputed every build (cheap arithmetic, no side effects) rather than
  // cached via didChangeDependencies — a host that hands in
  // availableWidthOverride (e.g. the home screen's quick-search panel,
  // whose width comes from its own LayoutBuilder) can rebuild this widget
  // with a different width without MediaQuery itself ever changing, which
  // didChangeDependencies would miss entirely. That used to freeze card
  // size at whatever the container's width happened to be on first mount
  // (sometimes a mid-animation transient), visibly out of sync with the
  // container's true size from then on.
  void _computeDims() {
    final screenW =
        widget.availableWidthOverride ?? MediaQuery.sizeOf(context).width;
    var hPad = widget.hPadOverride ?? AppScale.catalogHPadRatio(screenW);
    _cardGap = AppScale.catalogGapRatio(screenW);
    final avail = screenW - hPad * 2;
    // _visibleCards full cards + _kPeekFraction of one more, so the
    // trailing off-window card shows a sliver instead of landing exactly
    // on the clip edge (see _kPeekFraction's doc comment).
    //
    // Floor only, same reasoning as _LiveRowViewState._computeDims: on a
    // narrow window the badges/focus border/title text inside a poster
    // card need a minimum width to render sanely — without it cardW (and
    // the cardH derived from it) can shrink toward zero or go negative.
    _cardW =
        ((avail - _cardGap * _visibleCards) / (_visibleCards + _kPeekFraction))
            .clamp(90.0, double.infinity);
    // See _LiveRowViewState._computeDims — the floor above can need more
    // total width than `avail` allows; reclaim the difference from hPad
    // (safe to shrink) instead of letting the last card clip past this
    // row's own bound.
    final neededWidth =
        _cardW * (_visibleCards + _kPeekFraction) + _cardGap * _visibleCards;
    final overflow = neededWidth - avail;
    if (overflow > 0) {
      hPad = (hPad - overflow / 2).clamp(0.0, hPad);
    }
    _hPad = hPad;
    _cardH = _cardW * 3 / 2;
    _scaleOvf = _cardH * 0.10;
    _slotW = _ranked ? rankedSlotWidth(_cardW) : _cardW;
    _visibleSlots = _ranked
        ? ((avail + _cardGap) / (_slotW + _cardGap)).floor().clamp(1, 99)
        : _visibleCards;
  }

  @override
  void dispose() {
    for (final n in _fns.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _onCardFocused(int i) {
    // build() reads _focusedIndex for nothing but edgeScrollFirst, and every
    // card draws its own focus ring from its own FocusNode — so most presses
    // (see edge_scroll.dart) move the highlight only, and rebuilding the
    // whole window plus restarting the translate tween for them was most of
    // what a ←/→ step cost. Only a step that really moves the first card in
    // view rebuilds.
    final next = edgeScrollFirst(
        first: _first, focused: i, visible: _visibleSlots, count: _slotCount);
    if (next != _first) {
      setState(() => _focusedIndex = i);
    } else {
      _focusedIndex = i;
    }
    if (i < widget.block.items.length) {
      widget.interaction.onItemFocused?.call(widget.block.items[i].id);
    }
    // Close to the end: ask for the next page now (the host ignores a
    // request while one is in flight). Not after a failure — "Riprova".
    final more = widget.loadMore;
    if (more != null &&
        !more.isLoading &&
        !more.failed &&
        i >= widget.block.items.length - more.loadAhead) {
      more.onLoad();
    }
  }

  // Back on the home (carouselBackToStart): to the first card.
  void _backToStart() {
    setState(() => _focusedIndex = 0);
    _requestFocusReliable(0);
  }

  bool get _mayStep => RowHoldPacer.mayStep(RowHoldPacer.paceFor(
      _slotW + _cardGap, MediaQuery.sizeOf(context).width));

  // From a fresh Left press: step to the previous card, or open the side nav
  // if already on the first one. The card only routes a *fresh* press here
  // (repeats go to _navigateLeftRepeat), so no timer / heuristic is needed.
  void _navigateLeft(int i) {
    if (!_mayStep) return;
    if (i > 0) {
      _fnAt(i - 1).requestFocus();
    } else {
      widget.interaction.onOpenNav?.call();
    }
  }

  // From a held Left (repeat): step to the previous card and stop dead at
  // the first one — a hold never opens the side nav.
  void _navigateLeftRepeat(int i) {
    if (!_mayStep) return;
    if (i > 0) _fnAt(i - 1).requestFocus();
  }

  void _navigateRight(int i) {
    if (!_mayStep) return;
    if (i < _slotCount - 1) {
      _fnAt(i + 1).requestFocus();
    } else {
      widget.interaction.onNavigateRightAtEnd?.call();
    }
  }

  // The card as is, or beside its number in a Top 10.
  Widget _rankedOr(SduiCardItem item, Widget card) => _ranked
      ? RankedCardSlot(
          rank: item.rank,
          cardWidth: _cardW,
          cardHeight: _cardH,
          slotHeight: _cardH,
          card: card)
      : card;

  @override
  Widget build(BuildContext context) {
    _computeDims();
    final items = widget.block.items;
    final slots = _slotCount;
    _first = edgeScrollFirst(
        first: _first,
        focused: _focusedIndex,
        visible: _visibleSlots,
        count: slots);
    final scrollIdx = _first;
    final translateX = scrollIdx * (_slotW + _cardGap);

    // Windowed rendering: build only visible cards + a small buffer on each side.
    // Single-step navigation always targets an index inside this window, so no
    // frame-delay workaround is needed.
    const kBuf = 3;
    final winStart = (scrollIdx - kBuf).clamp(0, slots);
    final winEnd = (scrollIdx + _visibleSlots + kBuf).clamp(0, slots);
    final winOffX = winStart * (_slotW + _cardGap);
    _cards.keep(winStart, winEnd, size: (_cardW, _cardH, _slotW));

    final row = Padding(
      padding: EdgeInsets.only(left: _hPad + winOffX),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        // Not boxes between the cards: without a key they were made anew,
        // and the row laid out again around them, at every step.
        spacing: _cardGap,
        children: [
          for (var i = winStart; i < winEnd; i++)
            if (i < items.length)
              _cards.at(
                  i,
                  () => RepaintBoundary(
                        key: ValueKey(
                            '${widget.block.pluginId}_${items[i].id}_$i'),
                        child: _rankedOr(
                            items[i],
                            _PosterCardView(
                              focusNode: _fnAt(i),
                              item: items[i],
                              width: _cardW,
                              height: _cardH,
                              onTap: () => widget.interaction.onItemTap
                                  ?.call(items[i].id),
                              onLongPress: () => widget
                                  .interaction.onItemLongPress
                                  ?.call(items[i].id),
                              onFocused: () => _onCardFocused(i),
                              onLeft: () => _navigateLeft(i),
                              onLeftRepeat: () => _navigateLeftRepeat(i),
                              onRight: () => _navigateRight(i),
                              onUp: widget.interaction.onNavigateUp,
                              onDown: widget.interaction.onNavigateDown,
                              onHoldChanged:
                                  widget.interaction.onNavigateHoldChanged,
                              onEsc: widget.interaction.onEsc ??
                                  widget.interaction.onBack,
                            )),
                      ))
            else
              RepaintBoundary(
                key: ValueKey('${widget.block.pluginId}_loadmore'),
                child: _LoadMoreCardView(
                  focusNode: _fnAt(i),
                  width: _cardW,
                  height: _cardH,
                  isLoading: widget.loadMore!.isLoading,
                  failed: widget.loadMore!.failed,
                  onActivate: widget.loadMore!.onLoad,
                  onFocused: () => _onCardFocused(i),
                  onLeft: () => _navigateLeft(i),
                  onRight: () => _navigateRight(i),
                  onUp: widget.interaction.onNavigateUp,
                  onDown: widget.interaction.onNavigateDown,
                  onHoldChanged: widget.interaction.onNavigateHoldChanged,
                  onEsc: widget.interaction.onEsc ?? widget.interaction.onBack,
                ),
              ),
        ],
      ),
    );

    return RowHoldPaced(
      child: SizedBox(
        height: _cardH + _scaleOvf * 2,
        child: AnimatedOpacity(
          opacity: _revealed ? 1 : 0,
          duration: AppScale.motion(const Duration(milliseconds: 220)),
          curve: Curves.easeOutCubic,
          child: ClipRect(
            child: OverflowBox(
              maxWidth: double.infinity,
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: _scaleOvf),
                child: RowGlide(
                    offset: translateX, stride: _slotW + _cardGap, child: row),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
