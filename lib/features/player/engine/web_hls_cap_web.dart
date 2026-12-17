import 'dart:js_interop';

@JS('__pileusHls')
external _Hls? get _latestHls;

extension type _Hls._(JSObject _) implements JSObject {
  external JSArray<_Level>? get levels;
  external set autoLevelCapping(int index);
}

extension type _Level._(JSObject _) implements JSObject {
  external int? get height;
}

_Hls? _capped;
int _cappedAt = -1;

/// Caps the automatic quality of the hls.js instance media_kit opened last
/// (web/index.html remembers it) to the tallest level within [maxHeight]
/// (the shortest when none fits; 0 = no cap). hls.js keeps its own ABR
/// under the cap. True when it changed something; false when it was
/// already so, or there is no instance or no levels yet (the manifest isn't
/// parsed: the next poll tries again). Per instance: a new stream's hls.js
/// gets the cap even when the number didn't change.
bool capWebHls(int maxHeight) {
  try {
    final h = _latestHls;
    final levels = h?.levels?.toDart;
    if (h == null || levels == null || levels.isEmpty) return false;
    final same = _capped != null && h.strictEquals(_capped).toDart;
    if (same && maxHeight == _cappedAt) return false;
    var idx = -1;
    if (maxHeight > 0) {
      var best = -1, bestH = -1, lowest = -1, lowestH = 1 << 30;
      for (var i = 0; i < levels.length; i++) {
        final lh = levels[i].height ?? 0;
        if (lh <= 0) continue;
        if (lh <= maxHeight && lh >= bestH) {
          best = i;
          bestH = lh;
        }
        if (lh < lowestH) {
          lowest = i;
          lowestH = lh;
        }
      }
      idx = best >= 0 ? best : lowest;
    }
    h.autoLevelCapping = idx;
    _capped = h;
    _cappedAt = maxHeight;
    return true;
  } catch (_) {
    // An hls.js without these fields: no cap, as before.
    return false;
  }
}
