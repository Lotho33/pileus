// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/motion.dart';
import '../../core/theme/app_scale.dart';
import '../../core/theme/app_theme.dart';

/// A sideways list for the mouse: paging chevrons on either edge while the
/// pointer is over it (or over its [header]).
class HoverPager extends StatefulWidget {
  final double height;
  final double pageStep; // ~one card width, for chevron paging math
  final Widget? header;
  final Widget Function(ScrollController) builder;
  const HoverPager(
      {super.key,
      required this.height,
      required this.pageStep,
      required this.builder,
      this.header});

  @override
  State<HoverPager> createState() => _HoverPagerState();
}

class _HoverPagerState extends State<HoverPager> {
  final _c = ScrollController();
  // (canLeft, canRight) — updated on scroll WITHOUT setState so a wheel
  // scroll doesn't rebuild the whole row 60x/s; only the two chevrons
  // listen.
  final _edges = ValueNotifier<(bool, bool)>((false, false));
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onScroll);
    // Seed the edge flags once the list is laid out so the right chevron is
    // available on hover before the first scroll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScroll();
    });
  }

  @override
  void dispose() {
    _c.removeListener(_onScroll);
    _c.dispose();
    _edges.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_c.hasClients || !_c.position.hasContentDimensions) return;
    _edges.value = (
      _c.offset > 4,
      _c.offset < _c.position.maxScrollExtent - 4,
    );
  }

  void _page(int dir) {
    if (!_c.hasClients || !_c.position.hasContentDimensions) return;
    final vp = _c.position.viewportDimension;
    final step = ((vp * 0.9) / widget.pageStep).floor() * widget.pageStep;
    final delta = (step <= 0 ? vp : step).toDouble();
    final target =
        (_c.offset + dir * delta).clamp(0.0, _c.position.maxScrollExtent);
    motionScrollTo(_c.position, target,
        duration: motionDuration(const Duration(milliseconds: 280)),
        curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) {
        _onScroll(); // more cards may have come since
        setState(() => _hover = true);
      },
      onExit: (_) => setState(() => _hover = false),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.header != null) widget.header!,
          SizedBox(
            height: widget.height,
            child: Stack(
              // Clip.none: the cards scale up ~5% on hover; a hard clip cuts
              // the top of the scaled card (and its drop shadow) off.
              clipBehavior: Clip.none,
              children: [
                ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context)
                      .copyWith(scrollbars: false),
                  child: widget.builder(_c),
                ),
                ValueListenableBuilder<(bool, bool)>(
                  valueListenable: _edges,
                  builder: (_, e, __) => Stack(
                    children: [
                      _Chevron(
                          left: true,
                          visible: _hover && e.$1,
                          onTap: () => _page(-1)),
                      _Chevron(
                          left: false,
                          visible: _hover && e.$2,
                          onTap: () => _page(1)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Chevron extends StatelessWidget {
  final bool left;
  final bool visible;
  final VoidCallback onTap;
  const _Chevron(
      {required this.left, required this.visible, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: left ? 0 : null,
      right: left ? null : 0,
      top: 0,
      bottom: 0,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: AppScale.motion(const Duration(milliseconds: 120)),
        child: IgnorePointer(
          ignoring: !visible,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: onTap,
              child: Container(
                width: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: left ? Alignment.centerLeft : Alignment.centerRight,
                    end: left ? Alignment.centerRight : Alignment.centerLeft,
                    colors: [
                      AppTheme.bg.withValues(alpha: 0.88),
                      AppTheme.bg.withValues(alpha: 0.0),
                    ],
                  ),
                ),
                child: Icon(
                  left
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                  color: AppTheme.textHigh,
                  size: 34,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
