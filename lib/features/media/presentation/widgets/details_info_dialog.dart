// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_scale.dart';
import '../../../../core/motion.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import 'details_actions.dart' show detailsSecondaryChip;

// "Trama" on a TV details page: the whole plot and everything else known
// about the title (cast, direction, genres…) in a scrolling dialog — on the
// page they're cut to a line or two. ↑/↓ scroll, OK or Back close. Same as
// the Vega OS app's PlotDialog.tsx.

class InfoFact {
  final String label;
  final String value;
  const InfoFact(this.label, this.value);
}

/// A series' status as the details pages write it (TMDB and AniList values).
String infoStatus(String s) => switch (s.trim()) {
      'Returning Series' || 'RELEASING' || 'Continuing' => 'In corso',
      'Ended' || 'FINISHED' => 'Conclusa',
      'Canceled' || 'CANCELLED' => 'Cancellata',
      'In Production' => 'In produzione',
      'NOT_YET_RELEASED' => 'Non ancora uscita',
      'HIATUS' => 'In pausa',
      final other => other,
    };

/// The facts listed under the plot, empty ones left out.
List<InfoFact> infoFacts({
  List<String> cast = const [],
  List<String> directors = const [],
  List<String> creators = const [],
  List<String> genres = const [],
  String network = '',
  String status = '',
  String runtime = '',
  String contentRating = '',
  int year = 0,
}) {
  String join(List<String> l) =>
      l.map((x) => x.trim()).where((x) => x.isNotEmpty).join(', ');
  return [
    InfoFact('Cast', join(cast)),
    InfoFact('Regia', join(directors)),
    InfoFact('Ideata da', join(creators)),
    InfoFact('Generi', join(genres)),
    InfoFact('Rete', network.trim()),
    InfoFact('Stato', infoStatus(status)),
    InfoFact('Durata', runtime.trim()),
    InfoFact('Classificazione', contentRating.trim()),
    InfoFact('Anno', year > 0 ? '$year' : ''),
  ].where((f) => f.value.isNotEmpty).toList();
}

/// The chip next to "Trailer": "Trama e cast" when there's a cast to read.
class TvInfoChip extends StatelessWidget {
  final String title;
  final String plot;
  final List<InfoFact> facts;
  final FocusNode? focusNode;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  const TvInfoChip({
    super.key,
    required this.title,
    required this.plot,
    required this.facts,
    this.focusNode,
    this.onLeft,
    this.onRight,
  });

  bool get hasContent => plot.trim().isNotEmpty || facts.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final withCast = facts.any((f) => f.label == 'Cast');
    return TvFocusable(
      focusNode: focusNode,
      onLeft: onLeft,
      onRight: onRight,
      onActivate: () => showDialog<void>(animationStyle: AppScale.dialogAnimation,
        context: context,
        barrierColor: const Color(0x99000000),
        builder: (_) =>
            DetailsInfoDialog(title: title, plot: plot, facts: facts),
      ),
      builder: (context, focused) => detailsSecondaryChip(context, focused,
          Icons.notes_rounded, withCast ? 'Trama e cast' : 'Trama'),
    );
  }
}

class DetailsInfoDialog extends StatefulWidget {
  final String title;
  final String plot;
  final List<InfoFact> facts;
  const DetailsInfoDialog(
      {super.key,
      required this.title,
      required this.plot,
      this.facts = const []});

  @override
  State<DetailsInfoDialog> createState() => _DetailsInfoDialogState();
}

class _DetailsInfoDialogState extends State<DetailsInfoDialog> {
  // Owned by the State, never disposed right after `await showDialog`
  // (the route is still animating out then).
  final _scroll = ScrollController();
  final _close = FocusNode();
  bool _scrollable = false;

  @override
  void initState() {
    super.initState();
    // The hint only when the text overflows: known after the first layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final s = _scroll.position.maxScrollExtent > 1;
      if (s != _scrollable) setState(() => _scrollable = s);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _close.dispose();
    super.dispose();
  }

  void _step(double by) {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    motionScrollTo(
        _scroll.position, (p.pixels + by).clamp(0.0, p.maxScrollExtent),
        duration: motionDuration(const Duration(milliseconds: 180)),
        curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final sh = size.height;
    final u = sh / 1080;
    final fs = 24 * u;
    final label = TextStyle(
        color: AppTheme.textLow,
        fontSize: 16 * u,
        fontWeight: FontWeight.w700,
        letterSpacing: 2);
    final plot = widget.plot.trim();
    return Dialog(
      backgroundColor: const Color(0xFF0E0E1A),
      insetPadding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18 * u),
        side: const BorderSide(color: AppTheme.border),
      ),
      child: Focus(
        // ↑/↓ scroll the text; the only focusable is "Chiudi".
        onKeyEvent: (_, e) {
          if (e is KeyUpEvent) return KeyEventResult.ignored;
          if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
            _step(sh * 0.12);
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
            _step(-sh * 0.12);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxWidth: size.width * 0.62,
              minWidth: size.width * 0.62,
              maxHeight: sh * 0.78),
          child: Padding(
            padding: EdgeInsets.all(40 * u),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(plot.isNotEmpty ? 'TRAMA' : 'INFORMAZIONI', style: label),
                SizedBox(height: 8 * u),
                Text(widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 34 * u,
                        fontWeight: FontWeight.w700)),
                SizedBox(height: 20 * u),
                Flexible(
                  child: SingleChildScrollView(
                    controller: _scroll,
                    physics: const NeverScrollableScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (plot.isNotEmpty)
                          Text(plot,
                              style: TextStyle(
                                  color: AppTheme.textMid,
                                  fontSize: fs,
                                  height: 1.55)),
                        for (var i = 0; i < widget.facts.length; i++) ...[
                          SizedBox(height: i == 0 && plot.isEmpty ? 0 : 22 * u),
                          Text(widget.facts[i].label.toUpperCase(),
                              style: label),
                          SizedBox(height: 6 * u),
                          Text(widget.facts[i].value,
                              style: TextStyle(
                                  color: AppTheme.textMid,
                                  fontSize: fs * 0.92,
                                  height: 1.45)),
                        ],
                      ],
                    ),
                  ),
                ),
                SizedBox(height: 24 * u),
                Row(
                  children: [
                    TvFocusable(
                      focusNode: _close,
                      autofocus: true,
                      onActivate: () => Navigator.of(context).pop(),
                      builder: (context, focused) => AnimatedContainer(
                        duration: AppScale.motion(const Duration(milliseconds: 150)),
                        padding: EdgeInsets.symmetric(
                            horizontal: 26 * u, vertical: 14 * u),
                        decoration: BoxDecoration(
                          color: AppTheme.primary,
                          borderRadius: BorderRadius.circular(16 * u),
                          border: Border.all(
                              color: focused
                                  ? AppTheme.textHigh
                                  : AppTheme.primary,
                              width: 2),
                        ),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.close_rounded,
                              size: 26 * u, color: AppTheme.textHigh),
                          SizedBox(width: 10 * u),
                          Text('Chiudi',
                              style: TextStyle(
                                  color: AppTheme.textHigh,
                                  fontSize: 20 * u,
                                  fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    ),
                    const Spacer(),
                    // Only once there's something to scroll.
                    if (_scrollable)
                      Text('↑ ↓ per scorrere',
                          style: TextStyle(
                              color: AppTheme.textLow, fontSize: 16 * u)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
