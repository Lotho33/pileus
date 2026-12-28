// Part of quick_search_area.dart — split out for readability (plan 2e). The
// library file holds the shared imports, the two consts and the
// QuickSearchArea widget; private identifiers are shared across all parts.
part of '../quick_search_area.dart';

// ── "Ricerca non riuscita" (DiscoveryError) ───────────────────────────────
// Where the results go when a search fails. This used to render nothing at
// all — plain empty space under the keyboard — so the query looked like it
// had done nothing and there was no way to try again short of retyping.
// Now it names the reason (same friendly wording as the home/desktop
// catalog rows) and offers a «Riprova» chip that re-runs the current query.
// Down from the keyboard lands on the chip (the onNavigateDown chain in
// area_state.dart), Up goes back to the keyboard; the chip is a plain
// TvFocusable so Select/Enter activates it like every other control here.

class _QuickSearchErrorRow extends StatefulWidget {
  final String message;
  final SafeFocusRef retryFocus;
  final VoidCallback onRetry;
  final VoidCallback onNavigateUp;

  const _QuickSearchErrorRow({
    required this.message,
    required this.retryFocus,
    required this.onRetry,
    required this.onNavigateUp,
  });

  @override
  State<_QuickSearchErrorRow> createState() => _QuickSearchErrorRowState();
}

class _QuickSearchErrorRowState extends State<_QuickSearchErrorRow> {
  final FocusNode _retryNode = FocusNode(debugLabel: 'quick_search_retry');

  @override
  void initState() {
    super.initState();
    widget.retryFocus.set(_retryNode);
  }

  @override
  void dispose() {
    // Same contract as _RecentSearchesRow: drop the shared reference with
    // the widget, so a later requestFocus() never retries a disposed node.
    widget.retryFocus.clear();
    _retryNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: AppScale.space(context, 21.6)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: AppScale.iconS(context),
                color: Colors.red.withValues(alpha: 0.6),
              ),
              SizedBox(width: AppScale.space(context, 8)),
              Flexible(
                child: Text(
                  widget.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.red.withValues(alpha: 0.75),
                    fontSize: AppScale.space(context, 15),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: AppScale.space(context, 12)),
          TvFocusable(
            focusNode: _retryNode,
            onActivate: widget.onRetry,
            onUp: widget.onNavigateUp,
            semanticLabel: 'Riprova la ricerca',
            builder: (context, focused) => AnimatedContainer(
              duration: AppScale.motion(const Duration(milliseconds: 120)),
              padding: EdgeInsets.symmetric(
                  horizontal: AppScale.space(context, 16),
                  vertical: AppScale.space(context, 8)),
              decoration: BoxDecoration(
                color: focused
                    ? AppTheme.primary.withValues(alpha: 0.18)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                    color: focused ? AppTheme.primary : Colors.transparent,
                    width: 2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.refresh_rounded,
                    size: AppScale.iconS(context),
                    color: focused ? AppTheme.textHigh : Colors.white54,
                  ),
                  SizedBox(width: AppScale.space(context, 6)),
                  Text(
                    'Riprova',
                    style: TextStyle(
                      color: focused
                          ? AppTheme.textHigh
                          : AppTheme.textHigh.withValues(alpha: 0.8),
                      fontSize: AppScale.space(context, 15),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
