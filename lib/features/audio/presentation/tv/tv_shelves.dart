// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import '../../../../core/motion.dart';
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/utils/edge_scroll.dart';
import '../../../../shared/utils/held_glide.dart';
import '../../../../shared/utils/row_hold_pacer.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../audio_track.dart';
import '../audio_widgets.dart' show ListCover;

/// One row of covers of the TV audio pages.
class TvShelf {
  final String id;
  final String title;
  final List<CatalogItem> items;

  /// Its content is on the way: a row of grey tiles, skipped by the D-pad.
  final bool loading;

  /// How far each item was listened to, by id (0..1).
  final Map<String, double> progress;
  final void Function(CatalogItem item, List<CatalogItem> among) onOpen;

  /// OK held down (or the menu key) on a card: what opens its menu, null
  /// where there is nothing to do with it.
  final VoidCallback? Function(CatalogItem item)? menuOf;

  /// Each card says what it is ([audioKindLabel]); null: when they differ.
  final bool? kinds;
  const TvShelf(
      {required this.id,
      required this.title,
      required this.items,
      required this.onOpen,
      this.menuOf,
      this.kinds,
      this.loading = false,
      this.progress = const {}});
}

/// Arrows, held down too: a remote's repeats arrive as either kind of event.
bool isTvArrow(KeyEvent e) => e is KeyDownEvent || e is KeyRepeatEvent;

/// A held arrow steps at an even pace the glide keeps up with, as in the
/// film rows (RowHoldPacer); the remote's own repeat races ahead of it. A
/// press of its own always steps at once.
class HoldPace {
  HoldPace(this.step, {Duration Function()? clock})
      : _now = clock ?? (() => _watch.elapsed);
  final Duration step;
  final Duration Function() _now;
  static final _watch = Stopwatch()..start();
  // Some boxes report a held key as presses one after the other.
  static const _cascade = Duration(milliseconds: 220);
  LogicalKeyboardKey? _key;
  Duration _event = Duration.zero, _stepped = Duration.zero;
  bool _held = false;

  /// The arrow last asked about is being held down.
  bool get held => _held;

  Duration? _interval;

  /// The time between the last two steps of the hold.
  Duration get interval => _interval ?? step;

  /// Every key event of the list goes through here, releases too. [step]:
  /// for this one, instead of the list's.
  bool allow(KeyEvent e, {Duration? step}) {
    final pace = step ?? this.step;
    final k = e.logicalKey;
    if (e is KeyUpEvent) {
      if (_key == k) _key = null;
      return false;
    }
    final t = _now();
    _held = e is KeyRepeatEvent || (_key == k && t - _event < _cascade);
    _key = k;
    _event = t;
    final since = t - _stepped;
    if (_held && since < pace) return false;
    // The first repeat comes after the remote's own delay.
    _interval = !_held
        ? null
        : since > pace * 2
            ? pace
            : since;
    _stepped = t;
    return true;
  }
}

/// Glides to [to], or goes there at once when it is more than [far] away
/// (nothing in between is built). Kept with Hardware modesto, like the film
/// rows' glide: it only moves what is drawn already. [held]: how often an
/// arrow held down steps, [stride] px each; it goes on at that speed.
void glideTo(ScrollController s, double to,
    {required double far, int ms = 260, double stride = 0, Duration? held}) {
  final d = motionDuration(Duration(milliseconds: ms));
  final by = (to - s.offset).abs();
  if (d == Duration.zero || by > far) {
    s.jumpTo(to);
  } else if (by > .5 && held != null) {
    holdScrollTo(s, to, stride: stride, interval: held);
  } else if (by > .5) {
    s.animateTo(to, duration: d, curve: Curves.easeOutCubic);
  }
}

/// Rows of covers for the D-pad. Each row remembers where it was left; the
/// focused one stays near the top, its cards slide under the focus.
class TvShelves extends StatefulWidget {
  final List<TvShelf> shelves;

  /// Taking focus, it hands it to the card left last (or keeps it while
  /// nothing is there yet). Owned by the caller.
  final FocusNode entry;
  final bool autofocus;

  /// Past the first row, and past the first card of a row.
  final VoidCallback? onTop;
  final VoidCallback? onLeftEdge;
  const TvShelves(
      {super.key,
      required this.shelves,
      required this.entry,
      this.autofocus = true,
      this.onTop,
      this.onLeftEdge});

  @override
  State<TvShelves> createState() => _TvShelvesState();
}

class _TvShelvesState extends State<TvShelves> {
  final _scroll = ScrollController();
  final _rows = <String, GlobalKey<_ShelfRowState>>{};
  final _pace = HoldPace(RowHoldPacer.step);
  String _at = '';

  static double rowHeight(BuildContext context) =>
      AppScale.space(context, 372) +
      (MediaQuery.textScalerOf(context).scale(1) - 1).clamp(0, 1) *
          AppScale.space(context, 90);

  List<TvShelf> get _shelves => widget.shelves;
  bool _usable(TvShelf s) => !s.loading && s.items.isNotEmpty;
  GlobalKey<_ShelfRowState> _key(String id) =>
      _rows[id] ??= GlobalKey<_ShelfRowState>();

  @override
  void initState() {
    super.initState();
    widget.entry.addListener(_onEntry);
  }

  @override
  void didUpdateWidget(TvShelves old) {
    super.didUpdateWidget(old);
    if (old.entry != widget.entry) {
      old.entry.removeListener(_onEntry);
      widget.entry.addListener(_onEntry);
    }
    _follow(old.shelves);
    // The rows arrived, or the one with the focus is gone.
    _onEntry();
  }

  @override
  void dispose() {
    widget.entry.removeListener(_onEntry);
    _scroll.dispose();
    super.dispose();
  }

  double _top(int i) =>
      (i * rowHeight(context)).clamp(0.0, _scroll.position.maxScrollExtent);

  /// Rows come and go above the current one as they load (an empty one is
  /// dropped): the view stays on it.
  void _follow(List<TvShelf> before) {
    final was = before.indexWhere((s) => s.id == _at);
    final now = _shelves.indexWhere((s) => s.id == _at);
    if (was < 0 || now < 0 || was == now || !_scroll.hasClients) return;
    _scroll.position.correctBy((now - was) * rowHeight(context));
    final at = _at;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _at != at || !_scroll.hasClients) return;
      final i = _shelves.indexWhere((s) => s.id == at);
      if (i >= 0) _scroll.jumpTo(_top(i));
    });
  }

  void _onEntry() {
    if (!widget.entry.hasPrimaryFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.entry.hasPrimaryFocus) return;
      var i = _shelves.indexWhere((s) => s.id == _at && _usable(s));
      if (i < 0) i = _shelves.indexWhere(_usable);
      if (i >= 0) _go(i);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _go(int i) {
    _at = _shelves[i].id;
    final row = _key(_at).currentState;
    if (_scroll.hasClients) {
      // Past several rows still loading there is no row to glide to yet: go
      // there at once, so it is built in the next frame and takes the focus.
      glideTo(_scroll, _top(i),
          far: row == null ? 0 : double.infinity,
          stride: rowHeight(context),
          held: _pace.held ? _pace.interval : null);
    }
    if (row != null) {
      row.focus();
      return;
    }
    // Not laid out yet (a jump over several rows still loading).
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _rows[_at]?.currentState?.focus());
    WidgetsBinding.instance.scheduleFrame();
  }

  Duration? get _hold => _pace.held ? _pace.interval : null;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final down = e.logicalKey == LogicalKeyboardKey.arrowDown ||
        e.logicalKey == LogicalKeyboardKey.arrowUp;
    // Rows are taller than covers are wide: the same speed both ways.
    final step = _pace.allow(e,
        step: RowHoldPacer.paceFor(
            down
                ? rowHeight(context)
                : _ShelfRowState.cover(context) + _ShelfRowState.gap(context),
            MediaQuery.sizeOf(context).width));
    if (!isTvArrow(e)) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (!step &&
        (k == LogicalKeyboardKey.arrowDown ||
            k == LogicalKeyboardKey.arrowUp ||
            k == LogicalKeyboardKey.arrowRight ||
            k == LogicalKeyboardKey.arrowLeft)) {
      return KeyEventResult.handled;
    }
    final fresh = !_pace.held;
    final i = _shelves.indexWhere((s) => s.id == _at);
    final row = _rows[_at]?.currentState;
    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      final step = k == LogicalKeyboardKey.arrowDown ? 1 : -1;
      var to = i + step;
      while (to >= 0 && to < _shelves.length && !_usable(_shelves[to])) {
        to += step;
      }
      if (to >= 0 && to < _shelves.length && i >= 0) {
        _go(to);
      } else if (step < 0 && fresh) {
        widget.onTop?.call();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight) {
      row?.move(1, held: _hold);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      // Only a press of its own leaves the row: held, it stops there.
      final moved = row?.move(-1, held: _hold) ?? false;
      if (!moved && fresh) widget.onLeftEdge?.call();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu && e is KeyDownEvent) {
      row?.menu();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final h = rowHeight(context);
    return Focus(
      focusNode: widget.entry,
      autofocus: widget.autofocus,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: ListView.builder(
        controller: _scroll,
        physics: const NeverScrollableScrollPhysics(),
        itemExtent: h,
        // The rows next to the one on screen are there before the focus is.
        scrollCacheExtent: ScrollCacheExtent.pixels(h),
        padding: EdgeInsets.only(bottom: AppScale.space(context, 60)),
        itemCount: _shelves.length,
        itemBuilder: (_, i) => _ShelfRow(
          key: _key(_shelves[i].id),
          shelf: _shelves[i],
          onFocused: () => _at = _shelves[i].id,
        ),
      ),
    );
  }
}

class _ShelfRow extends StatefulWidget {
  final TvShelf shelf;
  final VoidCallback onFocused;
  const _ShelfRow({super.key, required this.shelf, required this.onFocused});

  @override
  State<_ShelfRow> createState() => _ShelfRowState();
}

class _ShelfRowState extends State<_ShelfRow>
    with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  final _nodes = <int, FocusNode>{};
  int _col = 0;
  // First card in view (see edgeScrollFirst).
  int _first = 0;

  // Where it was left is worth more than the few widgets it holds.
  @override
  bool get wantKeepAlive => true;

  FocusNode _node(int i) => _nodes[i] ??= FocusNode();
  int get _last => widget.shelf.items.length - 1;

  static double cover(BuildContext context) => AppScale.space(context, 224);
  static double gap(BuildContext context) => AppScale.space(context, 26);

  @override
  void didUpdateWidget(_ShelfRow old) {
    super.didUpdateWidget(old);
    if (_col > _last) {
      final had = _nodes[_col]?.hasFocus ?? false;
      _col = _last < 0 ? 0 : _last;
      if (had && _last >= 0) focus();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void menu() {
    if (_last >= 0) widget.shelf.menuOf?.call(widget.shelf.items[_col])?.call();
  }

  /// false: there is no card on that side.
  bool move(int by, {Duration? held}) {
    final to = _col + by;
    if (to < 0 || to > _last) return false;
    _col = to;
    focus(held: held);
    return true;
  }

  void focus({Duration? held}) {
    if (_scroll.hasClients) {
      final step = cover(context) + gap(context);
      final p = _scroll.position;
      // The row stays still while the focus crosses the cards in view.
      _first = edgeScrollFirst(
          first: _first,
          focused: _col,
          visible: ((p.viewportDimension -
                      AppScale.space(context, 112) +
                      gap(context)) /
                  step)
              .floor(),
          count: _last + 1);
      // Far behind: catch up, or the card isn't built.
      glideTo(_scroll, (_first * step).clamp(0.0, p.maxScrollExtent),
          far: step * 2.5, stride: step, held: held);
    }
    final n = _node(_col);
    if (n.context != null) {
      n.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _node(_col).requestFocus();
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = widget.shelf;
    final size = cover(context), pad = AppScale.space(context, 56);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.fromLTRB(pad, AppScale.space(context, 8), pad, 0),
        child: Text(s.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: AppTheme.textHigh,
                fontSize: AppScale.space(context, 28),
                fontWeight: FontWeight.w800)),
      ),
      Expanded(
        // The grey tiles give way to the covers, not all in one frame.
        child: AnimatedSwitcher(
            duration: AppScale.motion(const Duration(milliseconds: 220)),
            switchInCurve: AppScale.fadeCurve,
            child: s.loading
                ? ListView.separated(
                    key: const ValueKey('loading'),
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.symmetric(
                        horizontal: pad, vertical: AppScale.space(context, 14)),
                    itemCount: 7,
                    separatorBuilder: (_, __) => SizedBox(width: gap(context)),
                    itemBuilder: (_, __) => Align(
                      alignment: Alignment.topCenter,
                      child: Container(
                          width: size,
                          height: size,
                          decoration: BoxDecoration(
                              color: AppTheme.surface,
                              borderRadius: BorderRadius.circular(8))),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    itemExtent: size + gap(context),
                    scrollCacheExtent:
                        ScrollCacheExtent.pixels((size + gap(context)) * 2),
                    padding: EdgeInsets.symmetric(
                        horizontal: pad, vertical: AppScale.space(context, 14)),
                    itemCount: s.items.length,
                    itemBuilder: (_, i) => _card(context, s, i, size),
                  )),
      ),
    ]);
  }

  Widget _card(BuildContext context, TvShelf s, int i, double size) {
    final item = s.items[i];
    final artist = isArtistItem(item);
    final sub = audioCaption(item, kind: s.kinds ?? mixedAudioKinds(s.items));
    return Align(
      alignment: Alignment.topLeft,
      child: TvFocusable(
        focusNode: _node(i),
        semanticLabel: sub.isEmpty ? item.title : '${item.title}, $sub',
        onActivate: () => s.onOpen(item, s.items),
        onHold: s.menuOf?.call(item),
        onFocusChange: (on) {
          if (!on) return;
          _col = i;
          widget.onFocused();
        },
        builder: (context, focused) => SizedBox(
          width: size,
          child: Column(
              crossAxisAlignment:
                  artist ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                AnimatedScale(
                  scale: focused ? AppScale.zoom(1.05) : 1,
                  duration: AppScale.focusDuration,
                  curve: AppScale.focusCurve,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      borderRadius:
                          BorderRadius.circular(artist ? size / 2 : 8),
                      border: Border.all(
                          color:
                              focused ? AppTheme.textHigh : Colors.transparent,
                          width: AppScale.space(context, 5)),
                    ),
                    child: ListCover(item, size: size),
                  ),
                ),
                if (s.progress[item.id] case final p?)
                  Padding(
                    padding: EdgeInsets.only(top: AppScale.space(context, 6)),
                    child: LinearProgressIndicator(
                        value: p,
                        minHeight: AppScale.space(context, 5),
                        backgroundColor: AppTheme.surface2,
                        color: AppTheme.primary),
                  ),
                SizedBox(height: AppScale.space(context, 12)),
                Text(item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: focused ? AppTheme.textHigh : AppTheme.textMid,
                        fontSize: AppScale.space(context, 22),
                        height: 1.2,
                        fontWeight: FontWeight.w700)),
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: AppTheme.textLow,
                        height: 1.2,
                        fontSize: AppScale.space(context, 19))),
              ]),
        ),
      ),
    );
  }
}

/// A labelled or round button of the TV audio pages.
class TvAudioButton extends StatelessWidget {
  final IconData icon;
  final String label;

  /// Only the icon is drawn; [label] is read out.
  final bool round;
  final bool on;
  final bool enabled;
  final bool autofocus;
  final double size;
  final FocusNode? focusNode;
  final VoidCallback onTap;
  const TvAudioButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap,
      this.round = false,
      this.on = false,
      this.enabled = true,
      this.autofocus = false,
      this.size = 34,
      this.focusNode});

  @override
  Widget build(BuildContext context) {
    double u(double px) => AppScale.space(context, px);
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      semanticLabel: label,
      onActivate: enabled ? onTap : () {},
      builder: (context, focused) {
        final fg = focused
            ? AppTheme.bg
            : !enabled
                ? AppTheme.textLow
                : on
                    ? AppTheme.primary
                    : AppTheme.textHigh;
        return AnimatedContainer(
          duration: AppScale.focusDuration,
          curve: AppScale.focusCurve,
          padding: round
              ? EdgeInsets.all(u(14))
              : EdgeInsets.symmetric(horizontal: u(26), vertical: u(13)),
          decoration: BoxDecoration(
            color: focused
                ? AppTheme.textHigh
                : Colors.white.withValues(alpha: round ? 0 : .1),
            borderRadius: BorderRadius.circular(u(60)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: u(size), color: fg),
            if (!round) ...[
              SizedBox(width: u(10)),
              Text(label,
                  style: TextStyle(
                      color: fg, fontSize: u(23), fontWeight: FontWeight.w700)),
            ],
          ]),
        );
      },
    );
  }
}
