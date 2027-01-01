// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../shared/widgets/hover_pager.dart';

/// A titled horizontal carousel for the desktop home. Hover reveals paging
/// chevrons on either edge; the mouse wheel / trackpad scrolls it.
class MediaRow extends StatelessWidget {
  final String title;
  final double rowHeight;
  final double pageStep; // ~one card width, for chevron paging math
  final int itemCount;
  final double gutter;
  final double titleSize;
  final IndexedWidgetBuilder itemBuilder;

  /// The cards right under the title, not in the middle of [rowHeight].
  final bool tight;

  const MediaRow({
    super.key,
    required this.title,
    required this.rowHeight,
    required this.pageStep,
    required this.itemCount,
    required this.gutter,
    required this.itemBuilder,
    this.titleSize = 18,
    this.tight = false,
  });

  @override
  Widget build(BuildContext context) {
    return HoverPager(
      height: rowHeight,
      pageStep: pageStep,
      header: Padding(
        padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 10),
        child: Text(
          title,
          style: TextStyle(
            color: AppTheme.textHigh,
            fontSize: titleSize,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      builder: (c) => ListView.separated(
        controller: c,
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.symmetric(horizontal: gutter),
        itemCount: itemCount,
        physics: const ClampingScrollPhysics(),
        separatorBuilder: (_, __) => const SizedBox(width: 14),
        // Centre each card in the row so the hover scale has
        // slack above and below instead of overflowing the top.
        itemBuilder: (ctx, i) => Align(
            alignment: tight ? Alignment.topCenter : Alignment.center,
            child: itemBuilder(ctx, i)),
      ),
    );
  }
}
