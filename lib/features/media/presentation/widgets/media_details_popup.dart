// The "Dettagli" popup of the TV versions: a card's long-press menu on the
// home, and the related / similar cards of a details page. Poster, title,
// meta chips and genres on top, then TRAMA and CAST; at the bottom the way on
// ("Episodi" / "Vai ai dettagli", when given) and "Chiudi", which hold focus:
// ↑/↓ scroll the text, Back closes it. Same as Vega's MediaInfoPopup.
import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/motion.dart';
import '../../../../core/di/injection.dart';
import '../../../../core/grpc/clients/media_client.dart';
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/image_sizing.dart';
import '../../../../shared/utils/back_dispatch.dart';
import '../../../../shared/widgets/pileus_spinner.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../../auth/friendly_error.dart';
import '../../data/media_repository.dart';
import 'details_common.dart';

class MediaDetailsPopup extends StatefulWidget {
  final String pluginId;
  final CatalogItem item;

  /// The page beyond the popup, beside "Chiudi" and focused first: a
  /// series' episodes ("Episodi") or a film's details ("Vai ai dettagli").
  final VoidCallback? onOpen;

  /// A related card's relation ("Sequel", "Prequel"…), a chip under the title.
  final String tag;

  const MediaDetailsPopup({
    super.key,
    required this.pluginId,
    required this.item,
    this.onOpen,
    this.tag = '',
  });

  @override
  State<MediaDetailsPopup> createState() => MediaDetailsPopupState();
}

class MediaDetailsPopupState extends State<MediaDetailsPopup> {
  final _scrollCtrl = ScrollController();
  final _closeFn = FocusNode();
  DetailsResponse? _details;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _closeFn.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repo = getIt<MediaRepository>();
      final res = await repo.getDetails(widget.pluginId, widget.item.id);
      if (mounted) {
        setState(() {
          _details = res;
          _loading = false;
        });
        _requestCloseFocus();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          // Was the raw e.toString() — this popup has no friendly headline
          // of its own (unlike ErrorRetryView elsewhere), so the raw text
          // was the *entire* message shown. Same class of bug
          // friendly_error.dart was written to fix for pairing/profile
          // management.
          _error = friendlyOperationErrorMessage(e.toString());
          _loading = false;
        });
        _requestCloseFocus();
      }
    }
  }

  // Both the loaded and error branches only mount _TvCloseBar on the same
  // frame _loading flips false — the same declarative-autofocus-vs-async
  // race already fixed elsewhere (watch_button.dart, error_retry_view.dart
  // etc.), made worse here by showDialog's own fade/scale route transition
  // racing it too. An explicit post-frame request, fired exactly once from
  // the real data-arrival point, is the established fix.
  void _requestCloseFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _closeFn.requestFocus();
    });
  }

  // A related card doesn't say what it is: GetDetails does.
  _BarAction? get _open {
    final go = widget.onOpen;
    if (go == null) return null;
    final series =
        widget.item.mediaType == 'series' || (_details?.hasSeries() ?? false);
    return series
        ? (icon: Icons.playlist_play_rounded, label: 'Episodi', onPress: go)
        : (
            icon: Icons.info_outline_rounded,
            label: 'Vai ai dettagli',
            onPress: go
          );
  }

  void _scrollBy(double delta) {
    if (!_scrollCtrl.hasClients) return;
    motionScrollTo(
      _scrollCtrl.position,
      (_scrollCtrl.offset + delta)
          .clamp(0.0, _scrollCtrl.position.maxScrollExtent),
      duration: motionDuration(const Duration(milliseconds: 180)),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    final sw = MediaQuery.sizeOf(context).width;
    return Dialog(
      backgroundColor: Colors.transparent,
      // 62% of the screen with the dialogs' thin outline: edge to edge and
      // borderless it outweighed every other popup of the app.
      insetPadding: EdgeInsets.symmetric(
          horizontal: sw * 0.19, vertical: sh * (40.0 / 1080.0)),
      child: TvFocusable(
        canRequestFocus: false,
        onEsc: () => Navigator.of(context).pop(),
        builder: (context, _) => ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0E0E1A),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppTheme.border),
            ),
            child: _loading
                ? SizedBox(
                    height: 200,
                    child: Center(
                        child: PileusSpinner(
                            size: AppScale.spinnerL(context),
                            color: AppTheme.primary)),
                  )
                : _error != null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            height: 200,
                            child: Center(
                              child: Text(_error!,
                                  style: TextStyle(color: Colors.red[300])),
                            ),
                          ),
                          // Without this, an error here was a genuine focus
                          // dead-end: nothing in the whole dialog could ever
                          // hold focus, so the D-pad (including Back) did
                          // nothing and the only way out was killing the app.
                          _TvCloseBar(
                            focusNode: _closeFn,
                            onClose: () => Navigator.of(context).pop(),
                            onScrollUp: () {},
                            onScrollDown: () {},
                          ),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            // Fades the scrolled content's top/bottom edges
                            // instead of hard-clipping mid-line against this
                            // popup's own ClipRRect boundary — only on
                            // whichever edge still has more content past it
                            // (see ScrollEdgeFade's doc).
                            child: ScrollEdgeFade(
                              controller: _scrollCtrl,
                              fadeColor: const Color(0xFF0E0E1A),
                              child: SingleChildScrollView(
                                controller: _scrollCtrl,
                                padding: EdgeInsets.zero,
                                child: _buildContent(),
                              ),
                            ),
                          ),
                          _TvCloseBar(
                            focusNode: _closeFn,
                            open: _open,
                            onClose: () => Navigator.of(context).pop(),
                            onScrollUp: () => _scrollBy(-140),
                            onScrollDown: () => _scrollBy(140),
                          ),
                        ],
                      ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent() {
    final sh = MediaQuery.sizeOf(context).height;
    final item = _details?.item ?? widget.item;
    final d = _details;

    String plot = '';
    int year = item.year;
    double rating = item.rating;
    List<String> genres = [];
    String contentRating = '';
    String runtime = '';
    String status = '';
    String network = '';
    List<String> cast = [];

    if (d != null) {
      if (d.hasMovie()) {
        final m = d.movie;
        plot = m.plot;
        if (m.year > 0) year = m.year;
        genres = m.genres;
        contentRating = m.contentRating;
        runtime = m.runtime;
        cast = m.cast;
      } else if (d.hasSeries()) {
        final s = d.series;
        plot = s.plot;
        if (s.year > 0) year = s.year;
        genres = s.genres;
        contentRating = s.contentRating;
        status = s.status;
        network = s.network;
        cast = s.cast;
      }
    }
    if (plot.isEmpty) plot = item.extra['plot'] ?? '';

    final posterUrl = item.posterUrl.isNotEmpty ? item.posterUrl : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header: poster + title + quick meta
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (posterUrl.isNotEmpty)
                SizedBox(
                  width: (sh * (140.0 / 1080.0)).clamp(100.0, 360.0),
                  child: CachedNetworkImage(
                    // Web-only, no-op on every other platform — see image_sizing.dart's
                    // "ImageRenderMethodForWeb.HttpGet" section for why every
                    // CachedNetworkImage call site in the app sets this.
                    imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                    imageUrl: posterSrc(
                        posterUrl,
                        cacheWidthFor(context,
                            (sh * (140.0 / 1080.0)).clamp(100.0, 360.0))),
                    fit: BoxFit.cover,
                    memCacheWidth: cacheWidthFor(
                        context, (sh * (140.0 / 1080.0)).clamp(100.0, 360.0)),
                    errorWidget: (_, __, ___) =>
                        const ColoredBox(color: Color(0xFF1A1A2A)),
                  ),
                ),
              Expanded(
                child: Container(
                  padding: EdgeInsets.fromLTRB(
                      sh * (24.0 / 1080.0),
                      sh * (24.0 / 1080.0),
                      sh * (24.0 / 1080.0),
                      sh * (20.0 / 1080.0)),
                  color: const Color(0xFF13131E),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        style: TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: (sh * (22.0 / 1080.0)).clamp(14.0, 52.0),
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      if (widget.tag.isNotEmpty) ...[
                        SizedBox(height: sh * (8.0 / 1080.0)),
                        Container(
                          padding: EdgeInsets.symmetric(
                              horizontal: sh * (10.0 / 1080.0),
                              vertical: sh * (3.0 / 1080.0)),
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: AppTheme.primary.withValues(alpha: 0.4)),
                          ),
                          child: Text(widget.tag,
                              style: TextStyle(
                                color: const Color(0xFFB8A9FF),
                                fontSize:
                                    (sh * (12.0 / 1080.0)).clamp(9.0, 30.0),
                                fontWeight: FontWeight.w700,
                              )),
                        ),
                      ],
                      SizedBox(height: sh * (10.0 / 1080.0)),
                      Wrap(
                        spacing: sh * (12.0 / 1080.0),
                        runSpacing: sh * (6.0 / 1080.0),
                        children: [
                          if (year > 0)
                            _PopupMetaChip(
                                Icons.calendar_today_rounded, year.toString()),
                          if (rating > 0)
                            _PopupMetaChip(
                                Icons.star_rounded, rating.toStringAsFixed(1),
                                iconColor: const Color(0xFFFFD700)),
                          if (contentRating.isNotEmpty)
                            _PopupMetaChip(
                                Icons.shield_outlined, contentRating),
                          if (runtime.isNotEmpty)
                            _PopupMetaChip(Icons.timer_outlined, runtime),
                          if (status.isNotEmpty)
                            _PopupMetaChip(Icons.info_outline_rounded, status),
                          if (network.isNotEmpty)
                            _PopupMetaChip(Icons.tv_rounded, network),
                        ],
                      ),
                      if (genres.isNotEmpty) ...[
                        SizedBox(height: sh * (10.0 / 1080.0)),
                        Wrap(
                          spacing: sh * (6.0 / 1080.0),
                          runSpacing: sh * (6.0 / 1080.0),
                          children: genres
                              .map((g) => Container(
                                    padding: EdgeInsets.symmetric(
                                        horizontal: sh * (10.0 / 1080.0),
                                        vertical: sh * (3.0 / 1080.0)),
                                    decoration: BoxDecoration(
                                      color: AppTheme.primary
                                          .withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: AppTheme.primary
                                            .withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Text(g,
                                        style: TextStyle(
                                          color: const Color(0xFFB8A9FF),
                                          fontSize: (sh * (12.0 / 1080.0))
                                              .clamp(9.0, 30.0),
                                          fontWeight: FontWeight.w500,
                                        )),
                                  ))
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // Plot
        if (plot.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
                sh * (24.0 / 1080.0),
                sh * (20.0 / 1080.0),
                sh * (24.0 / 1080.0),
                sh * (4.0 / 1080.0)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'TRAMA',
                  style: TextStyle(
                    color: AppTheme.textLow,
                    fontSize: (sh * (11.0 / 1080.0)).clamp(8.0, 28.0),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
                SizedBox(height: sh * (10.0 / 1080.0)),
                Text(
                  plot,
                  style: TextStyle(
                    color: const Color(0xCCFFFFFF),
                    fontSize: (sh * (15.0 / 1080.0)).clamp(11.0, 36.0),
                    height: 1.65,
                  ),
                ),
              ],
            ),
          ),

        // Cast
        if (cast.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
                sh * (24.0 / 1080.0),
                sh * (20.0 / 1080.0),
                sh * (24.0 / 1080.0),
                sh * (4.0 / 1080.0)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CAST',
                  style: TextStyle(
                    color: AppTheme.textLow,
                    fontSize: (sh * (11.0 / 1080.0)).clamp(8.0, 28.0),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
                SizedBox(height: sh * (8.0 / 1080.0)),
                Text(
                  cast.take(10).join(', '),
                  style: TextStyle(
                    color: const Color(0xB3FFFFFF),
                    fontSize: (sh * (14.0 / 1080.0)).clamp(10.0, 34.0),
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),

        SizedBox(height: sh * (24.0 / 1080.0)),
      ],
    );
  }
}

typedef _BarAction = ({IconData icon, String label, VoidCallback onPress});

class _TvCloseBar extends StatefulWidget {
  final VoidCallback onClose;
  final VoidCallback onScrollUp;
  final VoidCallback onScrollDown;

  /// When set, the bar splits in two: this action (holding [focusNode], so
  /// OK goes there at once) and "Chiudi"; ←/→ between them, ↑/↓ still scroll.
  final _BarAction? open;

  /// Lets the caller drive focus explicitly (see MediaDetailsPopupState's
  /// _requestCloseFocus) instead of relying on this widget's own declarative
  /// autofocus, which races the loading/error branch it only mounts on.
  /// Falls back to an owned node + autofocus when omitted.
  final FocusNode? focusNode;

  const _TvCloseBar({
    required this.onClose,
    required this.onScrollUp,
    required this.onScrollDown,
    this.open,
    this.focusNode,
  });

  @override
  State<_TvCloseBar> createState() => _TvCloseBarState();
}

class _TvCloseBarState extends State<_TvCloseBar> {
  FocusNode? _ownFn;
  final _closeHalfFn = FocusNode();

  FocusNode get _fn => widget.focusNode ?? (_ownFn ??= FocusNode());

  @override
  void dispose() {
    _ownFn?.dispose();
    _closeHalfFn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = widget.open;
    final top = BoxDecoration(
      border: Border(
        top: BorderSide(color: AppTheme.textHigh.withValues(alpha: 0.08)),
      ),
    );
    if (open == null) {
      return DecoratedBox(
        decoration: top,
        child: _TvBarButton(
          focusNode: _fn,
          autofocus: widget.focusNode == null,
          icon: Icons.close_rounded,
          label: 'CHIUDI',
          // No "ESC" hint: a remote has no such key (Back closes).
          trailing: const _TvKey('↑↓ scorri'),
          onPress: widget.onClose,
          onBack: widget.onClose,
          onScrollUp: widget.onScrollUp,
          onScrollDown: widget.onScrollDown,
        ),
      );
    }
    return DecoratedBox(
      decoration: top,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _TvBarButton(
                focusNode: _fn,
                autofocus: widget.focusNode == null,
                icon: open.icon,
                label: open.label.toUpperCase(),
                onPress: open.onPress,
                onBack: widget.onClose,
                onRight: _closeHalfFn.requestFocus,
                onScrollUp: widget.onScrollUp,
                onScrollDown: widget.onScrollDown,
              ),
            ),
            VerticalDivider(
                width: 1,
                thickness: 1,
                color: AppTheme.textHigh.withValues(alpha: 0.08)),
            Expanded(
              child: _TvBarButton(
                focusNode: _closeHalfFn,
                icon: Icons.close_rounded,
                label: 'CHIUDI',
                onPress: widget.onClose,
                onBack: widget.onClose,
                onLeft: _fn.requestFocus,
                onScrollUp: widget.onScrollUp,
                onScrollDown: widget.onScrollDown,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One focusable cell of [_TvCloseBar]: OK presses, Back closes, ↑/↓ scroll
/// the popup, ←/→ (when given) move to the other half.
class _TvBarButton extends StatefulWidget {
  final FocusNode focusNode;
  final bool autofocus;
  final IconData icon;
  final String label;
  final Widget? trailing;
  final VoidCallback onPress;
  final VoidCallback onBack;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback onScrollUp;
  final VoidCallback onScrollDown;

  const _TvBarButton({
    required this.focusNode,
    required this.icon,
    required this.label,
    required this.onPress,
    required this.onBack,
    required this.onScrollUp,
    required this.onScrollDown,
    this.autofocus = false,
    this.trailing,
    this.onLeft,
    this.onRight,
  });

  @override
  State<_TvBarButton> createState() => _TvBarButtonState();
}

class _TvBarButtonState extends State<_TvBarButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final color = _focused ? const Color(0xFFB8A9FF) : AppTheme.textLow;
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (v) => setState(() => _focused = v),
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final k = event.logicalKey;
        if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
          // This raw Focus sits under the popup's TvFocusable and answers
          // before it, so it has to spend the press on the gate itself: the
          // same Android TV Back also arrives on the platform popRoute path,
          // and without this the route under the popup gets popped too. A held
          // Back must not close it twice either. See back_dispatch.dart.
          if (event is KeyRepeatEvent || !consumeBackEvent()) {
            return KeyEventResult.handled;
          }
          widget.onBack();
        } else if (k == LogicalKeyboardKey.select ||
            k == LogicalKeyboardKey.enter) {
          if (event is KeyDownEvent) widget.onPress();
        } else if (k == LogicalKeyboardKey.arrowDown) {
          widget.onScrollDown();
        } else if (k == LogicalKeyboardKey.arrowUp) {
          widget.onScrollUp();
        } else if (k == LogicalKeyboardKey.arrowLeft) {
          widget.onLeft?.call();
        } else if (k == LogicalKeyboardKey.arrowRight) {
          widget.onRight?.call();
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: GestureDetector(
        onTap: widget.onPress,
        child: AnimatedContainer(
          duration: AppScale.motion(const Duration(milliseconds: 160)),
          color: _focused
              ? AppTheme.primary.withValues(alpha: 0.15)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon,
                    size: AppScale.space(context, 16), color: color),
                const SizedBox(width: 10),
                Text(
                  widget.label,
                  style: TextStyle(
                    color: color,
                    fontSize: AppScale.space(context, 13),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.5,
                  ),
                ),
                if (widget.trailing != null) ...[
                  const SizedBox(width: 24),
                  widget.trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TvKey extends StatelessWidget {
  final String label;
  const _TvKey(this.label);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(color: AppTheme.textHigh.withValues(alpha: 0.18)),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: TextStyle(
            color: AppTheme.textLow,
            fontSize: AppScale.space(context, 11),
            fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _PopupMetaChip extends StatelessWidget {
  final IconData icon;
  final String label;
  // Only the icon: a rating's star is yellow, its number like the rest.
  final Color? iconColor;
  static const color = Color(0xFF9E9EA8);

  const _PopupMetaChip(this.icon, this.label, {this.iconColor});

  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    final fs = (sh * (13.0 / 1080.0)).clamp(10.0, 32.0);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: fs * 1.08, color: iconColor ?? color),
        SizedBox(width: fs * 0.31),
        Text(label,
            style: TextStyle(
                color: color, fontSize: fs, fontWeight: FontWeight.w500)),
      ],
    );
  }
}
