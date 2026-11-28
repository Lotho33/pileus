// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/grpc/clients/media_client.dart' show CatalogItem;
import '../sdui/sport_theme.dart' show isLiveNow, liveStartAt, liveWhenShort;

/// The corner cue of a live event's poster card (phone, desktop), the TV
/// live card's: "• LIVE" in red while on air, when it starts ("Oggi
/// 20:45") before; null for anything else.
Widget? liveCardPill(CatalogItem item, {double fontSize = 10}) {
  if (item.mediaType != 'live') return null;
  if (isLiveNow(item.extra)) return LiveNowPill(fontSize: fontSize);
  final at = liveStartAt(item.extra);
  return at == null
      ? null
      : LiveStartPill(label: liveWhenShort(at), fontSize: fontSize);
}

class LiveNowPill extends StatelessWidget {
  final double fontSize;
  const LiveNowPill({super.key, this.fontSize = 10});

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(
            horizontal: fontSize * 0.6, vertical: fontSize * 0.2),
        decoration: BoxDecoration(
          color: const Color(0xFFFF3B3B).withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text('• LIVE',
            style: TextStyle(
                color: Colors.white,
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8)),
      );
}

class LiveStartPill extends StatelessWidget {
  final String label;
  final double fontSize;
  const LiveStartPill({super.key, required this.label, this.fontSize = 10});

  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.symmetric(
            horizontal: fontSize * 0.6, vertical: fontSize * 0.2),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(label,
            style: TextStyle(
                color: Colors.white,
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3)),
      );
}
