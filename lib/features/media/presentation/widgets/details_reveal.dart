// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../../core/perf_profile.dart';
import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/pileus_spinner.dart';

/// The details page appears whole: its layout is built at once (so its
/// first focus lands as usual) under a cover with the loading spinner, which
/// fades away once the backdrop is drawn — not the text first and the
/// picture after. The layout's backdrop calls [DetailsReveal.ready]; past
/// [cap] the page shows anyway. Episodes may still come in later.
/// (Same as pileus-vega's details/Reveal.tsx.)
class DetailsReveal extends StatefulWidget {
  final Widget child;
  final Duration cap;
  const DetailsReveal({
    super.key,
    required this.child,
    this.cap = const Duration(milliseconds: 1500),
  });

  /// The backdrop is on screen (or can't be). Safe to call from a build.
  static void ready(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_RevealScope>()?.onReady();

  /// The loading look on its own, for before the data arrives: the same
  /// background and spinner as the cover, so the hand-over doesn't show.
  static Widget loading(BuildContext context) => ColoredBox(
        color: AppTheme.bg,
        child: Center(
          child: PileusSpinner(
              size: AppScale.spinnerL(context), color: AppTheme.textHigh),
        ),
      );

  @override
  State<DetailsReveal> createState() => _DetailsRevealState();
}

class _DetailsRevealState extends State<DetailsReveal> {
  bool _covered = true;
  bool _fading = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(widget.cap, _ready);
  }

  void _ready() {
    if (_done || !mounted) return;
    _done = true;
    // From a build (an image's builder): change state on the next frame,
    // and ask for that frame — nothing else may be scheduling one.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        if (lowPowerUi) {
          _covered = false;
        } else {
          _fading = true;
        }
      });
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    return _RevealScope(
      onReady: _ready,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_covered)
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: _fading ? 0 : 1,
                duration: const Duration(milliseconds: 240),
                curve: AppScale.fadeCurve,
                onEnd: () {
                  if (mounted && _fading) setState(() => _covered = false);
                },
                child: DetailsReveal.loading(context),
              ),
            ),
        ],
      ),
    );
  }
}

class _RevealScope extends InheritedWidget {
  final VoidCallback onReady;
  const _RevealScope({required this.onReady, required super.child});

  @override
  bool updateShouldNotify(_RevealScope old) => false;
}
