import 'dart:collection';

import 'package:flutter/scheduler.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// A card of a home row that waits its turn. A row coming into the page
/// mounts all the cards it shows (11 on an iPad) in one frame, and the
/// scroll stumbles on it: here only [perFrame] are built in each frame,
/// whichever row they belong to, and the others show the poster's own flat
/// placeholder. The home builds its rows well before they are on screen, so
/// the turn has normally come by then.
class StaggeredCard extends StatefulWidget {
  static const perFrame = 2;

  /// While the page is still at its top nothing is moving: a whole row at a
  /// time, so the first one doesn't fill in card by card.
  static const perFrameAtTop = 12;

  /// The whole slot, and the picture in it: at the top right, where a
  /// ranked card has it beside its number.
  final double width;
  final double imageWidth;
  final double imageHeight;
  final Widget child;

  const StaggeredCard({
    super.key,
    required this.width,
    required this.imageWidth,
    required this.imageHeight,
    required this.child,
  });

  @override
  State<StaggeredCard> createState() => _StaggeredCardState();
}

class _StaggeredCardState extends State<StaggeredCard> {
  static final _waiting = Queue<_StaggeredCardState>();
  static int _built = 0; // in this frame
  static bool _scheduled = false;

  static void _nextFrame() {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _scheduled = false;
      _built = 0;
      while (_waiting.isNotEmpty && _waiting.first._hasTurn) {
        _built++;
        _waiting.removeFirst()._show();
      }
      if (_built > 0) _nextFrame();
    });
  }

  bool _ready = false;

  // The page is the scrollable around the row's own.
  ScrollPosition? _page;

  bool get _hasTurn =>
      _built <
      ((_page?.pixels ?? 0) > 0
          ? StaggeredCard.perFrame
          : StaggeredCard.perFrameAtTop);

  @override
  void initState() {
    super.initState();
    _page = context
        .findAncestorStateOfType<ScrollableState>()
        ?.context
        .findAncestorStateOfType<ScrollableState>()
        ?.position;
    if (_waiting.isEmpty && _hasTurn) {
      _ready = true;
      _built++;
    } else {
      _waiting.add(this);
    }
    _nextFrame();
  }

  void _show() => setState(() => _ready = true);

  @override
  void dispose() {
    if (!_ready) _waiting.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    return SizedBox(
      width: widget.width,
      child: Align(
        alignment: Alignment.topRight,
        child: SizedBox(
          width: widget.imageWidth,
          height: widget.imageHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppTheme.surface2,
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ),
    );
  }
}
