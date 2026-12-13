import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/utils/perf_log.dart';

/// The real CDN speed, measured by mycelium (contract "Real upstream
/// speed"): the proxy's pre-buffer and warm cache answer the player from
/// the LAN, so the player's own bandwidth meter climbs to the top variant
/// and, on a slow CDN node, stalls after every seek. mycelium times its own
/// upstream fetches and tells the tallest variant they carry:
/// `GET /proxy/upstream?uid=<session>` → `{"kbps": N, "max_height": H}`.
///
/// Polled every [interval] while [active] says so (playing, automatic
/// quality), and right away on [poke] (after a seek). [onMaxHeight] gets
/// every answer; 0 = no advice (no measure yet), i.e. no cap.
///
/// A server without the endpoint (older mycelium) or that doesn't know the
/// session answers 404 (or another 4xx): polling stops for this stream and
/// playback behaves as before. Network errors are retried on the next poll.
class UpstreamSpeedMonitor {
  UpstreamSpeedMonitor._(this.endpoint, this.onMaxHeight, this.active,
      this._client, this.interval);

  final Uri endpoint;
  final void Function(int maxHeight) onMaxHeight;
  final bool Function() active;
  final http.Client _client;
  final Duration interval;

  Timer? _timer;
  bool _inFlight = false;
  bool _pokeQueued = false;
  bool _stopped = false;
  int? _last;

  /// The monitor for a stream URL, or null when it isn't a mycelium proxy
  /// URL with a playback session (`…/proxy/…?uid=…`): direct links,
  /// downloads, local files.
  static UpstreamSpeedMonitor? forStream(
    String url, {
    required void Function(int maxHeight) onMaxHeight,
    required bool Function() active,
    http.Client? client,
    Duration interval = const Duration(seconds: 5),
  }) {
    final endpoint = endpointFor(url);
    if (endpoint == null) return null;
    return UpstreamSpeedMonitor._(
        endpoint, onMaxHeight, active, client ?? http.Client(), interval);
  }

  /// `/proxy/upstream?uid=…` next to the stream's `/proxy/…` path (a path
  /// prefix in front of it — a reverse proxy — is kept).
  static Uri? endpointFor(String url) {
    final u = Uri.tryParse(url);
    if (u == null || !u.hasScheme || !u.scheme.startsWith('http')) return null;
    final uid = u.queryParameters['uid'];
    if (uid == null || uid.isEmpty) return null;
    final i = u.path.indexOf('/proxy/');
    if (i < 0) return null;
    return u
        .replace(
          path: '${u.path.substring(0, i)}/proxy/upstream',
          queryParameters: {'uid': uid},
          fragment: '',
        )
        .removeFragment();
  }

  void start() {
    if (_stopped) return;
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => _poll());
    // Right away, playing or not: the pre-buffer is metered too, so the
    // first answer can cap the player before it picks its first variant.
    _poll(force: true);
  }

  /// Poll now (after a seek): the cap must follow before the player picks
  /// the variant of the segments it fetches next.
  void poke() {
    if (_stopped) return;
    if (_inFlight) {
      _pokeQueued = true;
      return;
    }
    _poll(force: true);
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    _client.close();
  }

  Future<void> _poll({bool force = false}) async {
    if (_stopped || _inFlight) return;
    if (!force && !active()) return;
    _inFlight = true;
    try {
      final res =
          await _client.get(endpoint).timeout(const Duration(seconds: 4));
      if (_stopped) return;
      if (res.statusCode >= 400 && res.statusCode < 500) {
        // Older server, or a session it doesn't know: as before, quietly.
        perf('upstream: HTTP ${res.statusCode}, not polling this stream');
        stop();
        return;
      }
      if (res.statusCode != 200) return;
      final j = jsonDecode(res.body);
      if (j is! Map) return;
      final h = (j['max_height'] as num?)?.toInt() ?? 0;
      if (h != _last) {
        perf('upstream: ${j['kbps']} kbps -> max ${h}p');
        _last = h;
      }
      // Every poll, not only on change: mpv's ladder needs the ticks to
      // tell a raise that held from one that didn't. Engines dedupe.
      onMaxHeight(h < 0 ? 0 : h);
    } catch (_) {
      // Network hiccup or bad JSON: next poll.
    } finally {
      _inFlight = false;
      if (_pokeQueued && !_stopped) {
        _pokeQueued = false;
        unawaited(_poll(force: true));
      }
    }
  }
}

/// mpv has no ABR: the track to play under [maxHeight] (0 = no cap), with
/// hysteresis — down at once, up only after the higher cap held for
/// [upAfter]. Pure state, fed by the monitor and asked on every change.
class AutoQualityLadder {
  AutoQualityLadder({this.upAfter = const Duration(seconds: 25)});

  final Duration upAfter;
  int _cap = 0; // applied cap, 0 = none
  int? _pending; // a higher cap waiting to hold
  DateTime? _pendingSince;

  int get cap => _cap;

  /// Feeds a new measure; returns the cap to apply now.
  int update(int maxHeight, DateTime now) {
    final lower = maxHeight > 0 && (_cap == 0 || maxHeight < _cap);
    if (lower) {
      _cap = maxHeight;
      _pending = null;
      _pendingSince = null;
      return _cap;
    }
    if (maxHeight == _cap) {
      _pending = null;
      _pendingSince = null;
      return _cap;
    }
    // Higher (or no cap at all): wait until it held long enough.
    if (_pending != maxHeight) {
      _pending = maxHeight;
      _pendingSince = now;
    } else if (now.difference(_pendingSince!) >= upAfter) {
      _cap = maxHeight;
      _pending = null;
      _pendingSince = null;
    }
    return _cap;
  }

  /// Re-checks a pending raise (called on the poll ticks too).
  int tick(DateTime now) => _pending == null ? _cap : update(_pending!, now);

  void reset() {
    _cap = 0;
    _pending = null;
    _pendingSince = null;
  }

  /// The tallest of [heights] within [cap] (the shortest when none fits);
  /// null when there's nothing to pick from.
  static int? pick(Iterable<int> heights, int cap) {
    final hs = heights.where((h) => h > 0).toList()..sort();
    if (hs.isEmpty) return null;
    if (cap <= 0) return hs.last;
    final fit = hs.where((h) => h <= cap);
    return fit.isEmpty ? hs.first : fit.last;
  }
}
