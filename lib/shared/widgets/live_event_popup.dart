import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/theme/app_scale.dart';
import '../../core/utils/image_sizing.dart';
import '../../features/auth/friendly_error.dart';
import '../../features/media/data/media_repository.dart';
import '../sdui/sport_theme.dart'
    show
        sportIcon,
        readableOn,
        sportAccentColor,
        isLiveNow,
        liveStartAt,
        liveWhenLabel,
        livePlotWithoutStatus;
import 'pileus_spinner.dart';
import 'tv_focusable.dart';
import '../../features/player/source_tree.dart';
import '../../core/motion.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

const _popupBg = Color(0xFF0E0E0E);

// ── Entry point ───────────────────────────────────────────────────────────────

void showLiveEventPopup(
    BuildContext context, String pluginId, CatalogItem item) {
  showDialog<void>(animationStyle: AppScale.dialogAnimation,
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.80),
    builder: (_) => _LiveEventPopup(pluginId: pluginId, item: item),
  );
}

// ── Popup widget ──────────────────────────────────────────────────────────────

class _LiveEventPopup extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;
  const _LiveEventPopup({required this.pluginId, required this.item});

  @override
  State<_LiveEventPopup> createState() => _LiveEventPopupState();
}

class _LiveEventPopupState extends State<_LiveEventPopup> {
  List<StreamSource> _sources = [];
  bool _loaded = false;
  String? _error;
  final FocusNode _closeFocus = FocusNode();
  final FocusNode _firstSourceFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _closeFocus.dispose();
    _firstSourceFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repo = getIt<MediaRepository>();
      final res = await repo.getStreams(widget.pluginId, widget.item.id);
      if (mounted) {
        setState(() {
          _sources = res.sources;
          _loaded = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            (_sources.isNotEmpty ? _firstSourceFocus : _closeFocus)
                .requestFocus();
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          // Was the raw e.toString() (e.g. "GrpcError: 14, UNAVAILABLE:
          // ...") — the same class of bug friendly_error.dart was written
          // to fix for pairing/profile management, just never ported here.
          // The network-unreachable case this rewrites is also the single
          // most common way getStreams fails.
          _error = friendlyOperationErrorMessage(e);
          _loaded = true;
        });
        // Same reasoning as the success path above: without this, a failed
        // getStreams (unstable network, backend plugin down) left the
        // popup's "Riprova" link with no focus anywhere in its tree —
        // D-pad dead until the physical Back key, since nothing here has
        // autofocus and _EpisodePopup's equivalent error path already
        // exists for exactly this reason.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _closeFocus.requestFocus();
        });
      }
    }
  }

  void _close() => Navigator.of(context).pop();

  void _play(StreamSource src) {
    final item = widget.item;
    final allIds = _sources.map((s) => s.id).toList();
    final allLabels = _sources.map((s) => s.label).toList();
    Navigator.of(context).pop();
    context.push(
      '/player/${widget.pluginId}/${Uri.encodeComponent(src.id)}',
      extra: {
        'streamId': src.id,
        'title': item.title,
        'sourceLabel': src.label,
        'isLive': true,
        'liveSources': allIds,
        'liveSourceLabels': allLabels,
        'liveSourcePaths': _sources.map((s) => s.path.toList()).toList(),
        'livePluginId': widget.pluginId,
        'liveMediaId': item.id,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final isLive = isLiveNow(item.extra);
    final startAt = isLiveNow(item.extra) ? null : liveStartAt(item.extra);
    final startTime = startAt == null ? null : liveWhenLabel(startAt);
    final sportCat = item.extra['sport_cat'] ?? '';
    final plot = livePlotWithoutStatus(item.extra['plot'] ?? '',
        startShown: startTime != null);
    final poster = item.posterUrl;
    final homeBadge = item.extra['home_badge_url'] ?? '';
    final awayBadge = item.extra['away_badge_url'] ?? '';
    final hasBadges = homeBadge.isNotEmpty && awayBadge.isNotEmpty;
    final hasPoster = poster.isNotEmpty;
    final accent = sportAccentColor(sportCat);
    // The sport's name on its own chip.
    final accentText = readableOn(
        accent, Color.alphaBlend(accent.withValues(alpha: 0.18), _popupBg));

    // Was a flat maxWidth: 620 + fixed 80/48 inset — pixel literals, unlike
    // the rest of the app's AppScale-relative (screen-height-anchored)
    // sizing. On a device whose logical screen size differs from the
    // 1080p-ish baseline these numbers were picked against, a fixed-pixel
    // dialog reads as comically oversized against everything else that
    // *does* scale with the screen — exactly this popup, reported as
    // enormous and squeezing the rest of the layout.
    // 620 → 760 with the type ~1.4× larger (12/2026): its 9–14 px labels
    // were the smallest text in the app (same in Vega's LivePopup.tsx).
    final popupMaxW = AppScale.space(context, 760);
    final insetH = AppScale.space(context, 80);
    final insetV = AppScale.space(context, 48);
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(horizontal: insetH, vertical: insetV),
      child: TvFocusable(
        onEsc: _close,
        builder: (context, _) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: popupMaxW),
          child: Container(
            decoration: BoxDecoration(
              color: _popupBg,
              borderRadius: const BorderRadius.all(Radius.circular(14)),
              border:
                  Border.all(color: accent.withValues(alpha: 0.30), width: 1),
            ),
            clipBehavior: Clip.hardEdge,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Hero image — full-width 16:9 ──────────────────────────────
                _HeroImage(
                  hasPoster: hasPoster,
                  poster: poster,
                  hasBadges: hasBadges,
                  homeBadge: homeBadge,
                  awayBadge: awayBadge,
                  accent: accent,
                  isLive: isLive,
                  onClose: _close,
                  closeFocus: _closeFocus,
                ),

                // ── Body ──────────────────────────────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Sport chip + title row
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (sportCat.isNotEmpty) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.18),
                                borderRadius:
                                    const BorderRadius.all(Radius.circular(6)),
                                border: Border.all(
                                    color: accent.withValues(alpha: 0.45)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(sportIcon(sportCat),
                                      size: AppScale.space(context, 12),
                                      color: accentText),
                                  const SizedBox(width: 4),
                                  Text(
                                    sportCat.toUpperCase().replaceAll('-', ' '),
                                    style: TextStyle(
                                        color: accentText,
                                        fontSize: AppScale.space(context, 14),
                                        letterSpacing: 1.0,
                                        fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          if (isLive)
                            const _LiveDot()
                          else if (startTime != null)
                            _LiveStartChip(startTime),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        item.title,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: AppScale.space(context, 28),
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (plot.isNotEmpty && !isLive) ...[
                        const SizedBox(height: 6),
                        Text(plot,
                            maxLines: 2,
                            style: TextStyle(
                                color: Colors.white54,
                                fontSize: AppScale.space(context, 18),
                                height: 1.4)),
                      ],
                      const SizedBox(height: 16),
                      // Sources
                      if (!_loaded)
                        const _LoadingRow()
                      else if (_error != null)
                        _ErrorRow(
                            error: _error!,
                            onRetry: () {
                              setState(() {
                                _loaded = false;
                                _error = null;
                              });
                              _load();
                            })
                      else
                        _SourceRows(
                          sources: _sources,
                          accent: accent,
                          onPlay: _play,
                          firstFocus: _firstSourceFocus,
                          onNavigateUp: () => _closeFocus.requestFocus(),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Hero image — full-width, covers poster or badges ─────────────────────────

class _HeroImage extends StatelessWidget {
  final bool hasPoster;
  final String poster;
  final bool hasBadges;
  final String homeBadge;
  final String awayBadge;
  final Color accent;
  final bool isLive;
  final VoidCallback onClose;
  final FocusNode closeFocus;

  const _HeroImage({
    required this.hasPoster,
    required this.poster,
    required this.hasBadges,
    required this.homeBadge,
    required this.awayBadge,
    required this.accent,
    required this.isLive,
    required this.onClose,
    required this.closeFocus,
  });

  @override
  Widget build(BuildContext context) {
    // 16:9 only with a picture to show: with neither poster nor badges it was
    // a big empty block above the sources — just the close button's strip.
    if (!hasPoster && !hasBadges) {
      return SizedBox(
        height: 56,
        child: Stack(children: [
          Positioned(
            top: 10,
            right: 10,
            child: _CloseButton(onClose: onClose, focusNode: closeFocus),
          ),
        ]),
      );
    }
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Background
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  accent.withValues(alpha: 0.35),
                  const Color(0xFF111111)
                ],
              ),
            ),
          ),
          // Content
          if (hasPoster)
            CachedNetworkImage(
              // Web-only, no-op on every other platform — see image_sizing.dart's
              // "ImageRenderMethodForWeb.HttpGet" section for why every
              // CachedNetworkImage call site in the app sets this.
              imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
              // Through backdropSrc like every other plugin image: on web
              // that means mycelium's /img (a bare third-party URL fails CORS).
              imageUrl: backdropSrc(poster, cacheWidthFor(context, 640)),
              fit: BoxFit.cover,
              memCacheWidth: cacheWidthFor(context, 640),
              fadeInDuration: Duration.zero,
              errorWidget: (_, __, ___) => hasBadges
                  ? _BadgesContent(homeBadge: homeBadge, awayBadge: awayBadge)
                  : const SizedBox.shrink(),
            )
          else if (hasBadges)
            _BadgesContent(homeBadge: homeBadge, awayBadge: awayBadge),
          // Bottom fade into body
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 80,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Color(0xFF0E0E0E)],
                ),
              ),
            ),
          ),
          // Close button — top right
          Positioned(
            top: 10,
            right: 10,
            child: _CloseButton(onClose: onClose, focusNode: closeFocus),
          ),
        ],
      ),
    );
  }
}

class _BadgesContent extends StatelessWidget {
  final String homeBadge;
  final String awayBadge;
  const _BadgesContent({required this.homeBadge, required this.awayBadge});

  @override
  Widget build(BuildContext context) => Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _BadgeLogo(url: homeBadge, size: AppScale.space(context, 90)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text('vs',
                  style: TextStyle(
                      color: Colors.white38,
                      fontSize: AppScale.space(context, 24),
                      fontWeight: FontWeight.w300)),
            ),
            _BadgeLogo(url: awayBadge, size: AppScale.space(context, 90)),
          ],
        ),
      );
}

// ── Live dot indicator ────────────────────────────────────────────────────────

class _LiveStartChip extends StatelessWidget {
  final String startTime;
  const _LiveStartChip(this.startTime);
  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.schedule_rounded,
              size: AppScale.space(context, 13), color: Colors.white54),
          const SizedBox(width: 4),
          Text(startTime,
              style: TextStyle(
                  color: Colors.white54,
                  fontSize: AppScale.space(context, 15),
                  fontWeight: FontWeight.w600)),
        ],
      );
}

class _LiveDot extends StatelessWidget {
  const _LiveDot();
  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 7,
            height: 7,
            child: DecoratedBox(
              decoration: BoxDecoration(
                  color: Color(0xFFFF3B3B), shape: BoxShape.circle),
            ),
          ),
          const SizedBox(width: 5),
          Text('IN DIRETTA',
              style: TextStyle(
                  color: const Color(0xFFFF3B3B),
                  fontSize: AppScale.space(context, 15),
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4)),
        ],
      );
}

// ── Close button ──────────────────────────────────────────────────────────────

class _CloseButton extends StatelessWidget {
  final VoidCallback onClose;
  final FocusNode focusNode;
  const _CloseButton({required this.onClose, required this.focusNode});

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      onActivate: onClose,
      builder: (context, focused) => AnimatedContainer(
        duration: AppScale.motion(const Duration(milliseconds: 120)),
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: focused
              ? Colors.white.withValues(alpha: 0.25)
              : Colors.black.withValues(alpha: 0.55),
          borderRadius: const BorderRadius.all(Radius.circular(17)),
          border: Border.all(color: focused ? Colors.white70 : Colors.white24),
        ),
        child: Icon(Icons.close_rounded,
            color: Colors.white, size: AppScale.space(context, 18)),
      ),
    );
  }
}

// ── Badge logo ────────────────────────────────────────────────────────────────

class _BadgeLogo extends StatelessWidget {
  final String url;
  final double size;
  const _BadgeLogo({required this.url, this.size = 72});

  @override
  Widget build(BuildContext context) => CachedNetworkImage(
        // Web-only, no-op on every other platform — see image_sizing.dart's
        // "ImageRenderMethodForWeb.HttpGet" section for why every
        // CachedNetworkImage call site in the app sets this.
        imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
        imageUrl: url,
        width: size,
        height: size,
        fit: BoxFit.contain,
        memCacheWidth: cacheWidthFor(context, size),
        fadeInDuration: Duration.zero,
        errorWidget: (_, __, ___) => SizedBox(width: size, height: size),
      );
}

// ── Loading / error rows ──────────────────────────────────────────────────────

class _LoadingRow extends StatelessWidget {
  const _LoadingRow();
  @override
  Widget build(BuildContext context) => Row(children: [
        PileusSpinner(size: AppScale.spinnerS(context), color: Colors.white38),
        const SizedBox(width: 10),
        Text('Caricamento sorgenti...',
            style: TextStyle(
                color: Colors.white38, fontSize: AppScale.space(context, 18))),
      ]);
}

class _ErrorRow extends StatefulWidget {
  final String error;
  final VoidCallback onRetry;
  const _ErrorRow({required this.error, required this.onRetry});

  @override
  State<_ErrorRow> createState() => _ErrorRowState();
}

class _ErrorRowState extends State<_ErrorRow> {
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Errore: ${widget.error}',
              style: TextStyle(
                  color: Colors.red, fontSize: AppScale.space(context, 16)),
              maxLines: 2),
          const SizedBox(height: 8),
          TvFocusable(
            onActivate: widget.onRetry,
            builder: (context, focused) => Text('Riprova',
                style: TextStyle(
                    color: focused ? Colors.white : Colors.white70,
                    fontSize: AppScale.space(context, 18),
                    fontWeight: focused ? FontWeight.w700 : FontWeight.normal,
                    decoration: TextDecoration.underline)),
          ),
        ],
      );
}

// ── Source rows ───────────────────────────────────────────────────────────────

class _SourceRows extends StatefulWidget {
  final List<StreamSource> sources;
  final Color accent;
  final void Function(StreamSource) onPlay;
  final FocusNode? firstFocus;
  final VoidCallback? onNavigateUp;
  const _SourceRows({
    required this.sources,
    required this.accent,
    required this.onPlay,
    this.firstFocus,
    this.onNavigateUp,
  });

  @override
  State<_SourceRows> createState() => _SourceRowsState();
}

class _SourceRowsState extends State<_SourceRows> {
  int _focused = 0;
  // source_tree.dart: the open group (the first source's to start with).
  late List<String> _open = groupOf(_paths, 0);
  List<List<String>> get _paths =>
      widget.sources.map((s) => s.path.toList()).toList();
  List<SourceRow> get _rows => sourceRows(
      _paths, widget.sources.map((s) => s.label).toList(),
      open: hasSourceGroups(_paths) ? _open : null);
  final _scroll = ScrollController();
  // One node per row beyond the first (index 0 always reuses widget.
  // firstFocus when the caller supplies one) — without this, Up/Down
  // between source rows fell through to Flutter's implicit directional
  // traversal, which this app has repeatedly found unreliable on TV (see
  // watch_button.dart's identical note on the same class of bug, just
  // horizontal there instead of vertical).
  final Map<int, FocusNode> _rowFns = {};
  FocusNode _rowFn(int i) => i == 0 && widget.firstFocus != null
      ? widget.firstFocus!
      : _rowFns.putIfAbsent(i, () => FocusNode());

  static const _kItemH = 50.0; // approximate height per row (padding + text)

  @override
  void dispose() {
    _scroll.dispose();
    for (final n in _rowFns.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _toggleGroup(SourceRow r) {
    setState(() => _open = toggleGroup(_open, r.group));
    // Opening a group moves every row around it: the header just activated
    // drops to a lower index and whatever took its old slot is a source.
    // The node below is memoized per index and never loses focus, so no
    // onFocusChange corrects `_focused` — re-anchor on the row's identity and
    // move the focus onto it, or the next OK plays that source instead.
    final rows = _rows;
    final target =
        rows.indexWhere((x) => x.isGroup && listEquals(x.group, r.group));
    _focused = (target >= 0 ? target : _focused).clamp(0, rows.length - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _rowFn(_focused).requestFocus();
    });
  }

  void _scrollToItem(int i) {
    if (!_scroll.hasClients) return;
    final target = (i * _kItemH).clamp(0.0, _scroll.position.maxScrollExtent);
    motionScrollTo(_scroll.position, target,
        duration: AppScale.motion(const Duration(milliseconds: 150)),
        curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.sources.isEmpty) {
      return Text('Nessuna sorgente disponibile',
          style: TextStyle(
              color: Colors.white38, fontSize: AppScale.space(context, 18)));
    }
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('SORGENTI',
            style: TextStyle(
                color: Colors.white38,
                fontSize: AppScale.space(context, 14),
                letterSpacing: 1.5)),
        const SizedBox(height: 8),
        ...() {
          final tree = _rows;
          return List.generate(tree.length, (i) {
          final r = tree[i];
          final focused = _focused == i;
          return Padding(
            padding: EdgeInsets.only(bottom: 7, left: 14.0 * r.depth),
            child: TvFocusable(
              focusNode: _rowFn(i),
              onFocusChange: (v) {
                if (v) {
                  setState(() => _focused = i);
                  WidgetsBinding.instance
                      .addPostFrameCallback((_) => _scrollToItem(i));
                }
              },
              onActivate: () => r.isGroup
                  ? _toggleGroup(r)
                  : widget.onPlay(widget.sources[r.index!]),
              onUp: i == 0
                  ? () => widget.onNavigateUp?.call()
                  : () => _rowFn(i - 1).requestFocus(),
              onDown: i < tree.length - 1
                  ? () => _rowFn(i + 1).requestFocus()
                  : null,
              builder: (context, _) => AnimatedContainer(
                duration: AppScale.motion(const Duration(milliseconds: 110)),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: BoxDecoration(
                  color: focused
                      ? widget.accent.withValues(alpha: 0.22)
                      : Colors.white.withValues(alpha: 0.05),
                  borderRadius: const BorderRadius.all(Radius.circular(10)),
                  border: Border.all(
                    color: focused
                        ? widget.accent.withValues(alpha: 0.65)
                        : Colors.white.withValues(alpha: 0.08),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                        r.isGroup
                            ? (groupIsOpen(_open, r.group)
                                ? Icons.expand_more_rounded
                                : Icons.chevron_right_rounded)
                            : Icons.play_arrow_rounded,
                        color: focused ? Colors.white : Colors.white54,
                        size: AppScale.space(context, 20)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(r.isGroup ? '${r.title} (${r.count})' : r.title,
                          style: TextStyle(
                            color: focused ? Colors.white : Colors.white70,
                            fontSize: AppScale.space(context, 20),
                            fontWeight:
                                focused ? FontWeight.w600 : FontWeight.normal,
                          )),
                    ),
                    if (r.index == 0)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: widget.accent.withValues(alpha: 0.25),
                          borderRadius:
                              const BorderRadius.all(Radius.circular(5)),
                        ),
                        child: Text('MIGLIORE',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: AppScale.space(context, 15),
                                letterSpacing: 1)),
                      ),
                  ],
                ),
              ),
            ),
          );
        });
        }(),
      ],
    );

    // Cap the source list at ~6 visible rows; scrolls if more.
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: AppScale.space(context, 320)),
      child: SingleChildScrollView(
        controller: _scroll,
        child: rows,
      ),
    );
  }
}
