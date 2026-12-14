// Part of series_page_layout.dart — split out for readability (plan 2e). The
// library file holds the shared imports, the _dmax helper and the public
// AnimeLayout / SeriesLayout entry points; private identifiers are shared
// across all parts.
part of '../series_page_layout.dart';

// ── Small pieces shared by the series page ─────────────────────────────────

class _SeasonRatingRow extends StatelessWidget {
  final CatalogItem item;
  final String contentRating;
  final String seasonAirDate;
  const _SeasonRatingRow(
      {required this.item, this.contentRating = '', this.seasonAirDate = ''});

  static const _months = [
    '',
    'Gen',
    'Feb',
    'Mar',
    'Apr',
    'Mag',
    'Giu',
    'Lug',
    'Ago',
    'Set',
    'Ott',
    'Nov',
    'Dic'
  ];

  String _fmtAirDate(String d) {
    if (d.isEmpty) return '';
    final parts = d.split('-');
    if (parts.length < 2) return parts[0];
    final year = parts[0];
    final month = int.tryParse(parts[1]) ?? 0;
    final mon = (month >= 1 && month <= 12) ? _months[month] : '';
    return mon.isNotEmpty ? '$mon $year' : year;
  }

  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    final extraRating = item.extra['content_rating'] ?? contentRating;
    final airDateLabel = _fmtAirDate(seasonAirDate);
    return Wrap(
      spacing: 12,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (item.rating > 0)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.star_rounded,
                size: sh * (20.0 / 1080.0), color: const Color(0xFFFFD700)),
            SizedBox(width: sh * (4.0 / 1080.0)),
            Text(item.rating.toStringAsFixed(1),
                style: TextStyle(
                    color: AppTheme.textMid,
                    fontSize: sh * (19.0 / 1080.0),
                    fontWeight: FontWeight.w600)),
          ]),
        if (airDateLabel.isNotEmpty)
          Text(airDateLabel,
              style: TextStyle(
                  color: Colors.white54, fontSize: sh * (19.0 / 1080.0))),
        if (extraRating.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              border: Border.all(color: AppTheme.textLow),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(extraRating,
                style: TextStyle(
                    color: Colors.white54,
                    fontSize: sh * (15.0 / 1080.0),
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5)),
          ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String text;
  const _InfoChip({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final sh = MediaQuery.sizeOf(context).height;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: sh * (18.0 / 1080.0), color: Colors.white54),
        SizedBox(width: sh * (5.0 / 1080.0)),
        Text(text,
            style: TextStyle(
                color: Colors.white54, fontSize: sh * (16.0 / 1080.0))),
      ],
    );
  }
}
