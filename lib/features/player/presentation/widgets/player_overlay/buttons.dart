// Part of player_overlay.dart — split out for readability (plan 2e). The
// library file holds the shared imports and the PlayerOverlay widget;
// private identifiers are shared across all parts.
part of '../player_overlay.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Control buttons — all D-pad focusable: a FocusNode, select/enter activates,
// arrow keys delegate to the caller's onKey (row/chain navigation, see
// PlayerOverlayState/PlayerLiveOverlayState).
// ─────────────────────────────────────────────────────────────────────────────

/// A round control in the bottom row — the Vega OS player's ControlButton
/// (pileus-vega PlayerScreen): 72/1080 of the screen tall, a light 12% disc;
/// focused, a solid off-white disc with a dark glyph and a 1.08 scale. An
/// icon, a short label ("−10"), or both. Disabled (no previous/next episode):
/// dimmed and skipped by focus.
class _ShakaButton extends StatelessWidget {
  final IconData? icon;
  final String? label;
  final String semanticLabel;

  /// Drawn as disabled though it can hold the focus.
  final bool dim;
  final VoidCallback? onPressed;
  final FocusNode focusNode;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onUp;
  final VoidCallback? onDown;

  const _ShakaButton({
    this.icon,
    this.label,
    required this.semanticLabel,
    this.dim = false,
    required this.onPressed,
    required this.focusNode,
    this.onLeft,
    this.onRight,
    this.onUp,
    this.onDown,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final sh = MediaQuery.sizeOf(context).height;
    final d = sh * (72 / 1080);
    return TvFocusable(
      semanticLabel: semanticLabel,
      focusNode: focusNode,
      canRequestFocus: enabled,
      onActivate: onPressed,
      onLeft: onLeft,
      onRight: onRight,
      onUp: onUp,
      onDown: onDown,
      builder: (context, focused) {
        final fg = focused ? AppTheme.bg : AppTheme.textHigh;
        return AnimatedScale(
          scale: focused ? AppScale.zoom(1.08) : 1.0,
          duration: AppScale.focusDuration,
          curve: AppScale.focusCurve,
          child: AnimatedOpacity(
            opacity: enabled && !dim ? 1 : 0.35,
            duration: AppScale.focusDuration,
            child: AnimatedContainer(
              duration: AppScale.focusDuration,
              curve: AppScale.focusCurve,
              height: d,
              constraints: BoxConstraints(minWidth: d),
              padding: label != null
                  ? EdgeInsets.symmetric(horizontal: sh * (28 / 1080))
                  : null,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: focused
                    ? AppTheme.textHigh
                    // Dark glass, as on Vega: a 12% white tint vanished on
                    // a bright live picture.
                    : const Color(0x9E101018),
                borderRadius: BorderRadius.circular(d / 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null)
                    Icon(icon, size: sh * (36 / 1080), color: fg),
                  if (icon != null && label != null)
                    SizedBox(width: sh * (10 / 1080)),
                  if (label != null)
                    Text(label!,
                        style: TextStyle(
                          color: fg,
                          fontSize: sh * (22 / 1080),
                          fontWeight: FontWeight.w600,
                        )),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
