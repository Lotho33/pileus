import 'dart:convert';

enum SkipType { op, ed, recap }

class SkipInterval {
  final SkipType type;
  final double start;
  final double end;

  const SkipInterval(
      {required this.type, required this.start, required this.end});

  String get label => switch (type) {
        SkipType.op => 'Salta sigla',
        SkipType.ed => 'Salta ending',
        SkipType.recap => 'Salta recap',
      };
}

/// Parses the `extra['skip_times']` JSON blob mycelium attaches to a
/// resolved stream (intro/outro/recap skip markers, as some plugins
/// provide) into typed intervals. Shared by every platform's player
/// (TV/mobile/desktop/web) — the data is platform-agnostic.
/// Malformed/unrecognized entries are silently dropped rather than
/// throwing.
List<SkipInterval> parseSkipTimes(String? skipJson) {
  if (skipJson == null || skipJson.isEmpty) return const [];
  try {
    final list = jsonDecode(skipJson) as List;
    return list
        .map((r) {
          // Per-entry guard: one malformed entry must only drop itself, not
          // every marker in the blob.
          try {
            final interval = r['interval'] as Map<String, dynamic>;
            final typeStr = (r['skipType'] as String?) ?? '';
            final type = switch (typeStr) {
              'op' => SkipType.op,
              'ed' => SkipType.ed,
              'recap' => SkipType.recap,
              _ => null,
            };
            if (type == null) return null;
            // Some plugins send the bounds as strings ("1300"); parse them
            // instead of casting so those markers stay usable.
            final start = num.tryParse('${interval['startTime']}');
            final end = num.tryParse('${interval['endTime']}');
            if (start == null || end == null) return null;
            return SkipInterval(
              type: type,
              start: start.toDouble(),
              end: end.toDouble(),
            );
          } catch (_) {
            return null;
          }
        })
        .whereType<SkipInterval>()
        .toList();
  } catch (_) {
    return const [];
  }
}

/// Which (if any) of [intervals] covers [pos] right now — same "half-open,
/// 1s-early-exit" window as the TV player so a skip button doesn't flash on
/// for the last second of an interval only to immediately reappear for the
/// next tick.
SkipInterval? activeSkipInterval(List<SkipInterval> intervals, Duration pos) {
  final posF = pos.inMilliseconds / 1000.0;
  for (final interval in intervals) {
    if (posF >= interval.start && posF < interval.end - 1) return interval;
  }
  return null;
}
