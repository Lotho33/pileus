import 'dart:math' as math;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/motion.dart';
import '../../../core/perf_profile.dart' show lowPowerUi;
import '../../../core/theme/app_theme.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import 'audio_actions.dart';

bool _still(BuildContext context) =>
    !uiAnimations || MediaQuery.disableAnimationsOf(context);

/// A song or episode dragged to the right goes to the queue, then springs
/// back. To the left nothing moves.
class SwipeToQueue extends StatefulWidget {
  final AudioTrack track;
  final Widget child;
  const SwipeToQueue({super.key, required this.track, required this.child});

  @override
  State<SwipeToQueue> createState() => _SwipeToQueueState();
}

class _SwipeToQueueState extends State<SwipeToQueue>
    with SingleTickerProviderStateMixin {
  static const _enough = 72.0, _most = 120.0;
  late final _x = AnimationController.unbounded(vsync: this, value: 0);
  // How far the finger went: past [_enough] the row follows it less.
  double _finger = 0;
  bool _armed = false;

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  void _drag(DragUpdateDetails d) {
    _finger += d.delta.dx;
    final far = _finger < 0 ? 0.0 : _finger;
    final by = far <= _enough ? far : _enough + (far - _enough) * .3;
    _x.value = by > _most ? _most : by;
    final armed = far >= _enough;
    if (armed != _armed) {
      setState(() => _armed = armed);
      if (armed) HapticFeedback.mediumImpact();
    }
  }

  void _release() {
    final add = _armed;
    _finger = 0;
    if (add) {
      setState(() => _armed = false);
      queueTracks(ScaffoldMessenger.of(context), [widget.track]);
    }
    if (_x.value == 0) return;
    if (_still(context)) {
      _x.value = 0;
    } else {
      _x.animateTo(0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onHorizontalDragUpdate: _drag,
        onHorizontalDragEnd: (_) => _release(),
        onHorizontalDragCancel: _release,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: _x,
            // Material: the row's ripples move with it.
            child: Material(color: AppTheme.bg, child: widget.child),
            builder: (context, child) {
              final x = _x.value;
              return Stack(children: [
                if (x != 0)
                  Positioned.fill(
                    child: ColoredBox(
                      color: _armed ? AppTheme.primary : AppTheme.surface2,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 22),
                          child: AnimatedScale(
                            scale: _armed ? 1.15 : .9,
                            duration: motionDuration(
                                const Duration(milliseconds: 140)),
                            child: const Icon(Icons.playlist_add_rounded,
                                color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ),
                Transform.translate(
                    key: const ValueKey('row'),
                    offset: Offset(x, 0),
                    child: child),
              ]);
            },
          ),
        ),
      );
}

/// The three bars that say "this one is playing"; still while paused.
class PlayingBars extends StatefulWidget {
  final double size;
  final Color color;
  const PlayingBars({super.key, this.size = 18, this.color = AppTheme.primary});

  @override
  State<PlayingBars> createState() => _PlayingBarsState();
}

class _PlayingBarsState extends State<PlayingBars>
    with SingleTickerProviderStateMixin {
  final _c = AudioController.instance;
  late final _t = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100), value: .15);

  @override
  void initState() {
    super.initState();
    _c.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  void _sync() {
    if (!mounted) return;
    final go = _c.playing && !_c.loading && !lowPowerUi && !_still(context);
    if (go == _t.isAnimating) return;
    go ? _t.repeat() : _t.stop();
  }

  @override
  void dispose() {
    _c.removeListener(_sync);
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
            size: Size.square(widget.size), painter: _Bars(_t, widget.color)),
      );
}

class _Bars extends CustomPainter {
  final Animation<double> t;
  final Color color;
  _Bars(this.t, this.color) : super(repaint: t);

  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()..color = color;
    final w = s.width / 5;
    for (var i = 0; i < 3; i++) {
      // Each bar goes up and down once a round, out of step with the others.
      final x = (t.value + i * .37) % 1;
      final h = s.height *
          (.25 + .75 * Curves.easeInOut.transform(x < .5 ? x * 2 : 2 - x * 2));
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(i * w * 2, s.height - h, w, h),
              Radius.circular(w / 2)),
          p);
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.color != color || old.t != t;
}

/// AnimatedSwitcher's own fade, which breaks when the child it is fading out
/// comes back meanwhile (next and previous, a panel opened and closed): its
/// transitions are keyed by the child, and two have the same key.
Widget fadeSwitch(Widget child, Animation<double> a) =>
    FadeTransition(opacity: a, child: child);

/// An icon that swells into place when it changes (a heart, play and pause).
class PopIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const PopIcon(this.icon,
      {super.key, required this.color, required this.size});

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration:
            _still(context) ? Duration.zero : const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutBack,
        // The old one is gone at once: only the new one moves.
        layoutBuilder: (now, _) => now!,
        transitionBuilder: (child, a) => ScaleTransition(
            scale: Tween(begin: .6, end: 1.0).animate(a), child: child),
        child: Icon(icon, key: ValueKey(icon), color: color, size: size),
      );
}

/// The player's list: at its top the finger takes the whole page down, and up
/// again before the list scrolls, always as far as it moves. (The scroll
/// notifications this went by before told of both at once on the way back:
/// the page went up twice as fast as the finger.)
class PullToClosePhysics extends ClampingScrollPhysics {
  const PullToClosePhysics(
      {required this.route, required this.height, super.parent});
  final NowPlayingRoute route;
  final double height;

  @override
  PullToClosePhysics applyTo(ScrollPhysics? ancestor) => PullToClosePhysics(
      route: route, height: height, parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => true;

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (offset < 0) {
      final back = math.min(-offset, route.pulled(height));
      if (back > 0) route.drag(-back, height);
      return offset + back;
    }
    final room = math.max(0.0, position.pixels - position.minScrollExtent);
    if (offset <= room) return offset;
    route.drag(offset - room, height);
    return room;
  }

  @override
  Simulation? createBallisticSimulation(
      ScrollMetrics position, double velocity) {
    if (!route.dragged) {
      return super.createBallisticSimulation(position, velocity);
    }
    // The page was what the finger held: the list stays where it is.
    route.release(-velocity, height);
    return null;
  }
}

/// Up from the mini player and back down into it, by itself or under the
/// finger ([drag], [release]).
class NowPlayingRoute extends PageRoute<void> {
  NowPlayingRoute(this.page)
      : super(
            fullscreenDialog: true,
            settings: const RouteSettings(name: '/now-playing'));
  final Widget page;
  // Under the finger the page moves as much as it does: no easing.
  bool _held = false;

  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration =>
      motionDuration(const Duration(milliseconds: 300));

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation) =>
      page;

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (animation.isCompleted) _held = false;
    final v = MediaQuery.disableAnimationsOf(context) && !_held
        ? 1.0
        : _held
            ? animation.value
            : Curves.easeOutCubic.transform(animation.value);
    return FractionalTranslation(translation: Offset(0, 1 - v), child: child);
  }

  void drag(double by, double height) {
    if (!isCurrent || height <= 0) return;
    _held = true;
    controller!.value -= by / height;
  }

  /// How far down the page is, in px.
  double pulled(double height) =>
      dragged ? (1 - controller!.value) * height : 0;

  bool get dragged => _held && controller!.value < 1;

  /// The finger is gone, moving down at [velocity] px/s on a page [height]
  /// tall.
  void release(double velocity, double height) {
    if (!dragged) return;
    final c = controller!;
    final close = velocity > 600 || velocity > -300 && c.value < .78;
    if (close && !isCurrent) return;
    if (!uiAnimations) {
      close ? navigator?.pop() : c.value = 1;
      return;
    }
    // On at the speed the finger left it, slowing down to a stop: decelerate
    // starts at twice its average.
    final left = (close ? c.value : 1 - c.value) * height;
    final speed = math.max(close ? velocity : -velocity, 1.0);
    final d =
        Duration(milliseconds: (2000 * left / speed).clamp(120, 280).round());
    if (close) {
      navigator?.pop();
      // Over the route's own way out, which knows nothing of the finger.
      c.animateBack(0, duration: d, curve: Curves.decelerate);
    } else {
      c.animateTo(1, duration: d, curve: Curves.decelerate);
    }
  }
}
