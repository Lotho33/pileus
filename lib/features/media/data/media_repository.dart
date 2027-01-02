import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, visibleForTesting;
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:shared_preferences/shared_preferences.dart';

import '../plugin_kinds.dart';
import '../../../core/db/models/layout_cache.dart';
import '../../../core/di/injection.dart' show getIt;
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/utils/perf_log.dart';
import '../../auth/data/auth_repository.dart';
import '../../player/content_view_mode.dart';
import '../../settings/data/settings_repository.dart';
import '../../player/cw_advance.dart';
import '../../../core/grpc/episode_numbering.dart';
import '../episode_kind.dart';
import '../new_episodes.dart';
import 'continue_watching_item.dart';
import 'cw_offline_queue.dart';
import 'plugin_prefs.dart';

/// The server hasn't measured this item's logo yet: it does so in the
/// background the first time the URL goes out, so the first answer has no
/// logo_meta and a later one does. Without it a dark logo has no halo.
/// Non-TMDB SVGs are never measured.
bool logoMetaPending(CatalogItem i) => _logoPending(i.logoUrl, i.hasLogoMeta());

/// [logoMetaPending] for the logo a details page draws.
bool detailsLogoPending(DetailsResponse r) {
  final s = r.hasSeries() ? r.series : null;
  final m = r.hasMovie() ? r.movie : null;
  final url = s?.logoUrl ?? m?.logoUrl ?? '';
  if (url.isEmpty) return logoMetaPending(r.item);
  return _logoPending(url, s?.hasLogoMeta() ?? m?.hasLogoMeta() ?? false);
}

bool _logoPending(String logoUrl, bool measured) {
  if (logoUrl.isEmpty || measured) return false;
  final url = logoUrl.toLowerCase();
  if (url.contains('.svg') && !url.contains('image.tmdb.org')) return false;
  // The server measures a logo within seconds of first seeing it. One it
  // can't measure (fetch/decode failed, a format it doesn't read) never
  // gets logo_meta, and "pending" forever meant: that catalog read as stale
  // on every load (a network refetch each time) and those details cached
  // for 4 s instead of 5 min. Past the window it's simply a logo without
  // measurements for the rest of the session.
  final now = DateTime.now();
  if (_logoFirstSeen.length > 4000) _logoFirstSeen.clear();
  final first = _logoFirstSeen.putIfAbsent(logoUrl, () => now);
  return now.difference(first) < logoPendingWindow;
}

/// How long a logo without logo_meta is still expected to get one.
@visibleForTesting
Duration logoPendingWindow = const Duration(minutes: 2);
final Map<String, DateTime> _logoFirstSeen = {};

class MediaRepository {
  final SharedPreferences _prefs;
  final AuthInterceptor _interceptor;

  // Resolved per call, never cached. `rebuildGrpcClients()` re-registers
  // MediaGrpcClient when the server host changes; a reference captured in
  // the constructor would keep every bloc that holds this repo (PluginBloc,
  // ContinueWatchingBloc — long-lived lazy singletons) talking to the dead
  // HTTP/2 channel after a re-discovery.
  MediaGrpcClient get _client => getIt<MediaGrpcClient>();

  // Plugin order/visibility (loadPluginOrder/savePluginOrder/loadPluginPrefs/
  // savePluginPrefs below) delegate here — same getIt-per-call idiom as
  // _client above, so this stays consistent even though SettingsRepository
  // itself isn't rebuilt by rebuildGrpcClients.
  SettingsRepository get _settings => getIt<SettingsRepository>();

  static const int _cacheTtlSeconds = 86400; // 24h default for static catalogs
  // Past its TTL a cached catalog is still shown at once — and refreshed in
  // the background (see getCatalog's `stale`) — up to this age. Older than
  // that it's too far from the real thing to show even for a moment.
  static const int _staleMaxSeconds = 7 * 86400;
  // Sentinel: cacheTtlSeconds = -1 means "bypass cache entirely" (live/dynamic).
  static const int _noCache = -1;
  // Bump this when the cache schema or field names change to force a full wipe.
  // 15: catalog rows gained the profile prefix — the rows written before it
  // were keyed without one, so they'd otherwise linger as unreachable garbage.
  static const int _cacheVersion = 15;
  static const String _cacheVersionKey = '__cache_version__';

  // Every LayoutCache row lives under 'layoutcache:$screenEndpoint' — this
  // prefix is what used to be Isar's dedicated collection namespace, keeping
  // these rows distinguishable from device_session/local_profiles/settings
  // keys that share the same SharedPreferences instance (a wipe here must
  // never touch those).
  static const String _keyPrefix = 'layoutcache:';

  MediaRepository(this._prefs, this._interceptor) {
    _maintainCatalogCache();
  }

  /// Fired when a gRPC call here comes back `unauthenticated` — the in-memory
  /// JWT is dead (no refresh flow exists), so the whole session is over.
  /// Wired in `configureDependencies` / `rebuildGrpcClients` to dispatch
  /// `SessionExpiredEvent` on `AuthBloc`, same as every media bloc does. The
  /// progress/continue-watching calls below are invoked straight off
  /// `getIt<MediaRepository>()` by the four playback screens, bypassing any
  /// bloc, so without this a mid-playback expiry is swallowed: playback keeps
  /// going, progress silently stops persisting, and the user is never routed
  /// back to the auth flow.
  void Function()? onSessionExpired;

  /// Fired when a gRPC call here comes back isProfileLocked (see
  /// grpc_errors.dart) — the active profile's PIN lease/trust stopped
  /// covering this device mid-session. Same wiring/reasoning as
  /// [onSessionExpired], distinct callback because the two must never be
  /// confused (this one doesn't touch device pairing at all).
  void Function()? onProfileLocked;

  /// true when [e] is a dead session and [onSessionExpired] has been fired.
  bool _handledSessionExpiry(Object e) {
    if (isUnauthenticated(e)) {
      onSessionExpired?.call();
      return true;
    }
    return false;
  }

  /// true when [e] is a profile PIN lockout and [onProfileLocked] has been
  /// fired. Checked alongside [_handledSessionExpiry] at every call site
  /// that already checks it — the two error classes are mutually exclusive
  /// gRPC codes, so callers can check both unconditionally.
  bool _handledProfileLock(Object e) {
    if (isProfileLocked(e)) {
      onProfileLocked?.call();
      return true;
    }
    return false;
  }

  String _keyFor(String screenEndpoint) => '$_keyPrefix$screenEndpoint';

  LayoutCache? _readEntry(String screenEndpoint) {
    final raw = _prefs.getString(_keyFor(screenEndpoint));
    if (raw == null) return null;
    try {
      return LayoutCache.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeEntry(LayoutCache entry) => _prefs.setString(
        _keyFor(entry.screenEndpoint),
        jsonEncode(entry.toJson()),
      );

  // Runs once per repository (the constructor). Before 2026-11 this was an
  // `init()` nothing ever called: a `_cacheVersion` bump never wiped
  // anything, and rows were never removed — every page of every catalog the
  // user ever scrolled stayed in SharedPreferences, which Android loads whole
  // at startup and rewrites whole on every write. Synchronous on purpose:
  // SharedPreferences updates its in-memory map before the disk write, so
  // the first getCatalog right after already sees the cleaned cache.
  //
  // No marker at all = an install from before this ran: its rows were all
  // written by the current _updateCache (the marker was simply never
  // stamped), so it gets stamped now rather than wiped.
  void _maintainCatalogCache() {
    final versionEntry = _readEntry(_cacheVersionKey);
    final storedVersion = versionEntry == null
        ? _cacheVersion
        : int.tryParse(versionEntry.jsonLayoutStructure) ?? 0;
    if (versionEntry == null || storedVersion < _cacheVersion) {
      unawaited(_writeEntry(LayoutCache()
        ..screenEndpoint = _cacheVersionKey
        ..jsonLayoutStructure = '$_cacheVersion'
        ..cachedAtTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000));
    }
    _pruneCatalogCache(all: storedVersion < _cacheVersion);
  }

  // toJson() writes cachedAtTimestamp last: reading it from the tail spares
  // decoding every row (a whole catalog page each) just to learn its age.
  static final _cachedAtRe = RegExp(r'"cachedAtTimestamp":(\d+)\}$');

  /// Drops catalog rows past [_staleMaxSeconds] (getCatalog would never
  /// show them again) and pages after the first (no longer written — see
  /// _updateCache) — or, with [all] (a schema bump), every catalog row.
  /// Only catalog rows (`$pluginId/$catalogId/$page`): the `__…__` ones —
  /// version marker, plugin order/prefs, plugin-list and Continue Watching
  /// snapshots — are not catalog cache and stay.
  void _pruneCatalogCache({bool all = false}) {
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final key in _prefs.getKeys().toList()) {
      if (!key.startsWith(_keyPrefix)) continue;
      final endpoint = key.substring(_keyPrefix.length);
      if (endpoint.startsWith('__')) continue;
      if (all) {
        unawaited(_prefs.remove(key));
        continue;
      }
      final raw = _prefs.getString(key);
      final m = raw == null ? null : _cachedAtRe.firstMatch(raw);
      final at = m == null ? 0 : int.parse(m.group(1)!);
      if (nowSec - at >= _staleMaxSeconds || _catalogPage(endpoint) > 1) {
        unawaited(_prefs.remove(key));
      }
    }
  }

  /// `$pluginId/$catalogId/$page` → page (1 when it can't tell).
  static int _catalogPage(String endpoint) {
    final i = endpoint.lastIndexOf('/');
    return i < 0 ? 1 : int.tryParse(endpoint.substring(i + 1)) ?? 1;
  }

  /// User-triggered "Svuota cache" (Settings) — wipes every cached catalog
  /// response so stale/since-changed server-side catalog content stops
  /// being served from a still-live TTL window. Preserves every profile's
  /// plugin-order preference and re-seeds the version marker the same way
  /// _maintainCatalogCache's version-bump wipe does, so this doesn't get redundantly
  /// re-wiped again on next launch.
  Future<void> clearCatalogCache() async {
    final savedOrders = _savedPluginOrders();
    await _wipeAllLayoutCacheKeys();
    final versionEntry = LayoutCache()
      ..screenEndpoint = _cacheVersionKey
      ..jsonLayoutStructure = '$_cacheVersion'
      ..cachedAtTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await _writeEntry(versionEntry);
    for (final order in savedOrders) {
      await _writeEntry(order);
    }
  }

  /// User-preference rows that must survive a catalog-cache wipe — every
  /// profile's plugin-order row (`__plugin_order__[:profileId]`) and its
  /// home-customisation row (`__plugin_prefs__[:profileId]`). These live in
  /// the same 'layoutcache:' keyspace as cached catalog responses but are
  /// not cache — losing them would silently reset the user's layout.
  List<LayoutCache> _savedPluginOrders() {
    final orders = <LayoutCache>[];
    for (final key in _prefs.getKeys()) {
      if (!key.startsWith(_keyPrefix)) continue;
      final screenEndpoint = key.substring(_keyPrefix.length);
      if (!screenEndpoint.startsWith(_pluginOrderKeyPrefix) &&
          !screenEndpoint.startsWith(_pluginPrefsKeyPrefix)) {
        continue;
      }
      final entry = _readEntry(screenEndpoint);
      if (entry != null) orders.add(entry);
    }
    return orders;
  }

  /// Removes every 'layoutcache:*' key — this is the "clear" — without
  /// touching device_session/local_profiles/settings keys living in the
  /// same SharedPreferences instance.
  Future<void> _wipeAllLayoutCacheKeys() async {
    final keys =
        _prefs.getKeys().where((k) => k.startsWith(_keyPrefix)).toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }

  // Cache-first: fresh cache → skip gRPC.
  //
  // ttlSeconds:
  //   0        → use global default (86400 s / 24 h). Used when the plugin
  //              manifest does not set cache_ttl_seconds.
  //   > 0      → use this value (e.g. 120 s for live sport catalogs).
  //   _noCache → bypass cache entirely; always fetch fresh and do NOT persist.
  //
  // forceRefresh: skip TTL check and always fetch from network (still persists).
  //
  // Stale-while-revalidate: a cached response past its TTL (but younger
  // than _staleMaxSeconds) is returned at once with `stale: true` instead of
  // blocking on the network — the caller shows it and then asks again with
  // forceRefresh (DiscoveryBloc does). The home paints from disk even when
  // the server is slow or unreachable.
  Future<({CatalogResponse catalog, bool fromCache, bool stale})> getCatalog(
    String pluginId,
    String catalogId, {
    int page = 1,
    int ttlSeconds = 0,
    bool forceRefresh = false,
  }) async {
    if (isNewEpisodesCatalog(catalogId)) {
      return (
        catalog: CatalogResponse(items: [
          if (page <= 1)
            for (final e in await _newEpisodes(fresh: forceRefresh))
              if (e.pluginId == pluginId) newEpisodeCard(e)
        ], hasMore: false),
        fromCache: false,
        stale: false,
      );
    }
    // Per profile: a catalog answer depends on the active profile's own
    // plugin settings, and on web every profile shares one localStorage.
    // Unscoped, the row profile A wrote was served to profile B on the next
    // switch — and DiscoveryBloc only re-fetches a `stale` row, so B kept A's
    // home until the TTL expired. Same profile scoping as the browse/details
    // and plugin-list caches below.
    final endpoint =
        '${_interceptor.profileId ?? ''}/$pluginId/$catalogId/$page';
    final skipCache = ttlSeconds == _noCache;

    if (!skipCache && !forceRefresh) {
      final ttl = ttlSeconds > 0 ? ttlSeconds : _cacheTtlSeconds;
      final cached = _readEntry(endpoint);

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

      final age = cached == null ? 0 : nowSec - cached.cachedAtTimestamp;
      if (cached != null && age < _staleMaxSeconds) {
        final parsed = _parseCachedCatalog(cached.jsonLayoutStructure);
        // Only use cache if it has items with valid poster URLs.
        if (parsed.items.isNotEmpty &&
            parsed.items.first.posterUrl.isNotEmpty) {
          // Invalidate if none of the media cards have a logo — cached before
          // prefetch completed.
          final mediaCards = parsed.items
              .where((i) => i.mediaType == 'series' || i.mediaType == 'movie')
              .toList();
          final hasAnyLogo = mediaCards.any((i) => i.logoUrl.isNotEmpty);
          if (mediaCards.isEmpty || hasAnyLogo) {
            return (
              catalog: parsed,
              fromCache: true,
              stale: age >= ttl || parsed.items.any(logoMetaPending)
            );
          }
        }
      }
    }

    final response = await _client.getCatalog(
      CatalogRequest(pluginId: pluginId, catalogId: catalogId, page: page),
    );

    // Don't persist live/no-cache catalogs — their data is always stale
    // by the time it would be read back. Nor pages after the first: only
    // page 1 paints a cold home, the rest come from scrolling (network
    // either way) and only bloated the SharedPreferences file.
    if (!skipCache && page <= 1) await _updateCache(endpoint, response);
    return (catalog: response, fromCache: false, stale: false);
  }

  // Filters are static per plugin (the plugins themselves cache them for
  // 24h), yet the search screen asked for them at boot and again on every
  // plugin switch — three identical GetSearchFilters in one web page load,
  // each holding a browser connection and a plugin Lua state. One shared
  // in-flight call, and a short session cache. Empty answers are never
  // cached: the server returns an empty list (not an error) for a plugin
  // that isn't ready yet, and that must not stick.
  static const _filtersCacheTtl = Duration(minutes: 10);
  final Map<String, (SearchFiltersResponse, DateTime)> _filtersCache = {};
  final Map<String, Future<SearchFiltersResponse>> _filtersInFlight = {};

  Future<SearchFiltersResponse> getSearchFilters(String pluginId) {
    _checkSessionClient();
    // Keyed by profile like browse/getStreams/details: a profile switch only
    // swaps the interceptor credentials, so _checkSessionClient clears
    // nothing — an unscoped key would hand the next profile the previous
    // one's filters for the whole TTL (the in-flight future included).
    final key = '${_interceptor.profileId ?? ''}|$pluginId';
    final cached = _filtersCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < _filtersCacheTtl) {
      return Future.value(cached.$1);
    }
    return _filtersInFlight[key] ??= _fetchAndCacheFilters(pluginId, key);
  }

  // Not a `.then().whenComplete(() => _filtersInFlight.remove(id))` chain:
  // `remove` returns the removed value — that very chain's future — and
  // whenComplete waits on a Future its callback returns, so the future
  // waited on itself and never completed. Every first open of a plugin's
  // search sat on the Filtri spinner (retryNow joined the stuck call); only
  // a later screen, served from _filtersCache, saw the filters.
  //
  // `client` is captured for the server-switch guard below: the call may still
  // be on the wire when _checkSessionClient() drops the caches and the
  // single-flight maps, and its answer belongs to the server that was left —
  // caching it would hand the next reader the old server's filters for the
  // whole TTL, and the `finally` would evict the in-flight entry a fresh call
  // has taken over. Same guard in the other three _fetchAndCache* below.
  Future<SearchFiltersResponse> _fetchAndCacheFilters(
      String pluginId, String key) async {
    final client = _client;
    try {
      final resp = await client
          .getSearchFilters(SearchFiltersRequest(pluginId: pluginId));
      if (identical(client, _client) && resp.filters.isNotEmpty) {
        _filtersCache[key] = (resp, DateTime.now());
      }
      return resp;
    } finally {
      if (identical(client, _client)) _filtersInFlight.remove(key);
    }
  }

  Future<SearchResponse> search(
    String pluginId,
    String query, {
    int page = 1,
    Map<String, String> filters = const {},
  }) =>
      _client.search(SearchRequest(
        pluginId: pluginId,
        query: query,
        page: page,
        filters: filters.entries,
      ));

  // In-memory only (session lifetime, never persisted) — unlike the
  // SharedPreferences-backed catalog cache above, this one exists purely to
  // survive a widget being torn down and rebuilt with the exact same
  // pluginId/mediaId a moment later, which getDetails callers hit a lot:
  // DesktopHero/MobileHero call it from initState() every time they're
  // recreated (their own AutomaticKeepAliveClientMixin fix,
  // only covers the scroll-out-of-view case — switching plugin remounts
  // them from scratch regardless, same widget subtree, new key, and
  // reported still refetching every single time), and
  // _resolveSeriesMetaIfMissing in the player screen backfills from a
  // cold resume. A short TTL, not "forever": unlike the poster/logo/plot
  // fields those callers actually read (which don't change mid-session), a
  // stale cache could otherwise paper over a real "genuinely still doesn't
  // exist" 404 for 24h if this reused the catalog cache's TTL.
  // The session caches below (details/browse/streams) only ever replaced an
  // entry for the same key — expired ones stayed forever, a whole
  // DetailsResponse (episode lists included) per title opened, which on a
  // 1 GB TV box adds up over an evening of browsing. Oldest-first eviction
  // (a Map keeps insertion order; re-putting a key moves it last) past this.
  static const _sessionCacheMax = 48;

  static void _putCapped<V>(
      Map<String, (V, DateTime)> cache, String key, V value,
      {DateTime? at}) {
    cache.remove(key);
    cache[key] = (value, at ?? DateTime.now());
    while (cache.length > _sessionCacheMax) {
      cache.remove(cache.keys.first);
    }
  }

  static const _detailsCacheTtl = Duration(minutes: 5);

  // An answer whose logo isn't measured yet is kept only a few seconds: the
  // next read must reach the server, which has the measurement by then.
  static DateTime _detailsCachedAt(DetailsResponse r) => detailsLogoPending(r)
      ? DateTime.now().subtract(_detailsCacheTtl - const Duration(seconds: 4))
      : DateTime.now();

  // Same rule as getStreams: an answer without a details payload can be a
  // plugin that isn't ready yet — never let it stick for the whole TTL, or
  // a screen opened right after a background hero read it stays empty.
  static bool _detailsHasPayload(DetailsResponse r) =>
      r.hasMovie() ||
      r.hasSeries() ||
      r.hasEpisode() ||
      r.hasLive() ||
      r.hasVideo() ||
      r.hasMusic() ||
      r.hasPodcast();
  final Map<String, (DetailsResponse, DateTime)> _detailsCache = {};
  final Map<String, Future<DetailsResponse>> _detailsInFlight = {};

  // [urgent]: a screen the user just opened (DetailsBloc). It must not join
  // an in-flight call started by a background hero — that one may still be
  // parked in the web RequestGate queue — so it fires its own, skipping the
  // queue, and refreshes the cache for everyone else.
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) async {
    _checkSessionClient();
    // Keyed by profile like browse/getStreams: a profile switch swaps the
    // interceptor in place without rebuilding the client, so _checkSessionClient
    // never clears these — an unscoped key would hand the next profile the
    // previous one's plot/poster/vote for the whole TTL (in flight included).
    final key = '${_interceptor.profileId ?? ''}|$pluginId|$mediaId';
    final cached = _detailsCache[key];
    if (!fresh &&
        cached != null &&
        DateTime.now().difference(cached.$2) < _detailsCacheTtl) {
      return cached.$1;
    }
    if (urgent) {
      final resp = await _client.getDetails(
          DetailsRequest(pluginId: pluginId, mediaId: mediaId),
          urgent: true);
      if (_detailsHasPayload(resp)) {
        _putCapped(_detailsCache, key, resp, at: _detailsCachedAt(resp));
      }
      return resp;
    }
    // Two heroes built in the same frame used to fire the same call twice.
    //
    // Plain async/await + try/finally, not a `.then().whenComplete()` chain
    // — a live Android TV trace showed the underlying RPC
    // itself answer in 47ms (media_client.dart's own timing) while a
    // listener attached just outside this method (episode_popup.dart) never
    // saw it complete for 15-30+ seconds, though the value DID land in
    // _detailsCache in that window (confirmed by a retry moments later
    // hitting the cache with no fresh RPC) — i.e. the combinator chain
    // itself ran, just far later than any sane network latency explains,
    // specifically on that hardware. getStreams, which has no such
    // wrapping (a bare pass-through to _client.getStreams), never showed
    // the same stall in the same traces. Root cause not confirmed from
    // here, but the correlation is exact and repeated — this removes the
    // extra Future-combinator layer for every non-urgent caller (heroes
    // included, not just the popup that surfaced it) instead of only
    // working around it at one call site.
    final inFlight = _detailsInFlight[key];
    if (inFlight != null) return inFlight;
    final future = _fetchAndCacheDetails(pluginId, mediaId, key);
    _detailsInFlight[key] = future;
    return future;
  }

  Future<DetailsResponse> _fetchAndCacheDetails(
      String pluginId, String mediaId, String key) async {
    final client = _client;
    try {
      final resp = await client
          .getDetails(DetailsRequest(pluginId: pluginId, mediaId: mediaId));
      if (identical(client, _client) && _detailsHasPayload(resp)) {
        _putCapped(_detailsCache, key, resp, at: _detailsCachedAt(resp));
      }
      return resp;
    } finally {
      if (identical(client, _client)) _detailsInFlight.remove(key);
    }
  }

  // Opt-in short cache + single flight ([cache]), like getStreams below: a
  // series' details screen loads a season, and its Play button (and the
  // stream warmer working out that button's episode) asks for the very same
  // one. Opt-in because other directories are live (a sports plugin's
  // events) and must stay fresh.
  static const _browseCacheTtl = Duration(minutes: 3);
  final Map<String, (BrowseResponse, DateTime)> _browseCache = {};
  final Map<String, Future<BrowseResponse>> _browseInFlight = {};

  Future<BrowseResponse> browse(
      String pluginId, String parentId, String childId,
      {bool cache = false}) async {
    if (!cache) {
      final resp = await _client.browse(BrowseRequest(
          pluginId: pluginId, parentId: parentId, childId: childId));
      rememberEpisodeKinds(pluginId, resp);
      return resp;
    }
    _checkSessionClient();
    final key = '${_interceptor.profileId ?? ''}|$pluginId|$parentId|$childId';
    final cached = _browseCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < _browseCacheTtl) {
      return cached.$1;
    }
    final inFlight = _browseInFlight[key];
    if (inFlight != null) return inFlight;
    final future = _fetchAndCacheBrowse(pluginId, parentId, childId, key);
    _browseInFlight[key] = future;
    return future;
  }

  /// A page after the first of a long folder (a podcast's older episodes):
  /// asked for once, by whoever scrolls down to it. Its episodes feed the
  /// filler/recap lookup like every other browse answer does — they are only
  /// ever read once, so nothing would ever say the word again.
  Future<BrowseResponse> browsePage(
      String pluginId, String parentId, int page) async {
    final resp = await _client.browse(
        BrowseRequest(pluginId: pluginId, parentId: parentId, page: page));
    rememberEpisodeKinds(pluginId, resp);
    return resp;
  }

  Future<BrowseResponse> _fetchAndCacheBrowse(
      String pluginId, String parentId, String childId, String key) async {
    final client = _client;
    try {
      final resp = await client.browse(BrowseRequest(
          pluginId: pluginId, parentId: parentId, childId: childId));
      rememberEpisodeKinds(pluginId, resp);
      if (identical(client, _client) &&
          (resp.items.isNotEmpty || resp.episodes.isNotEmpty)) {
        _putCapped(_browseCache, key, resp);
      }
      return resp;
    } finally {
      if (identical(client, _client)) _browseInFlight.remove(key);
    }
  }

  // Short session cache + single flight, like getDetails. The sources of a
  // title are asked for by its details screen, then again by the Play (the
  // bloc), the episode popup, the resume lookup and the stream warmer — one
  // call now serves them all. Keyed by profile too: a plugin may order the
  // sources by the profile's last language (the last one used first), and
  // that order decides which source a Play picks. Only successes are kept.
  static const _streamsCacheTtl = Duration(minutes: 3);
  final Map<String, (StreamsResponse, DateTime)> _streamsCache = {};
  final Map<String, Future<StreamsResponse>> _streamsInFlight = {};
  // The client the session caches/flags below belong to: a server switch
  // (rebuildGrpcClients) registers a new one, and nothing learned from the
  // old server may leak onto the new one.
  MediaGrpcClient? _sessionClient;

  void _checkSessionClient() {
    final c = _client;
    if (identical(c, _sessionClient)) return;
    _sessionClient = c;
    _streamsCache.clear();
    _browseCache.clear();
    // Same reason for details and filters: they hold the old server's
    // titles/plots and image URLs, and that server's plugin's filters.
    _detailsCache.clear();
    _filtersCache.clear();
    _warmUnsupported = false;
    _warmDisabledPlugins.clear();
    // The single-flight maps too, for the same reason: a call still on the
    // wire over the old channel is reachable under the very same key, so the
    // retry a user makes while watching the spinner (Play pressed again, title
    // reopened) rejoined that future instead of asking the new server — no RPC
    // reached the new one, and the screen sat on the spinner until the dead
    // channel's deadline hit, then drew the old server's content.
    _streamsInFlight.clear();
    _browseInFlight.clear();
    _detailsInFlight.clear();
    _filtersInFlight.clear();
  }

  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    _checkSessionClient();
    final key = '${_interceptor.profileId ?? ''}|$pluginId|$mediaId';
    final cached = _streamsCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < _streamsCacheTtl) {
      return cached.$1;
    }
    final inFlight = _streamsInFlight[key];
    if (inFlight != null) return inFlight;
    final future = _fetchAndCacheStreams(pluginId, mediaId, key);
    _streamsInFlight[key] = future;
    return future;
  }

  // Plain async/await + try/finally — see _fetchAndCacheDetails.
  Future<StreamsResponse> _fetchAndCacheStreams(
      String pluginId, String mediaId, String key) async {
    final client = _client;
    try {
      final resp = await client
          .getStreams(StreamsRequest(pluginId: pluginId, mediaId: mediaId));
      // An empty list can be a plugin that isn't ready yet — never let it
      // stick (same rule as the search filters).
      if (identical(client, _client) && resp.sources.isNotEmpty) {
        _putCapped(_streamsCache, key, resp);
      }
      return resp;
    } finally {
      if (identical(client, _client)) _streamsInFlight.remove(key);
    }
  }

  // WarmStream state for this session: a server without the RPC
  // (UNIMPLEMENTED) and the plugins it said it won't warm
  // (skipped/disabled) aren't asked again until the server changes.
  bool _warmUnsupported = false;
  final Set<String> _warmDisabledPlugins = {};

  /// False once the server said it won't warm [pluginId] (or can't warm at
  /// all) — lets the caller skip working out a stream id for nothing.
  bool canWarm(String pluginId) {
    _checkSessionClient();
    return !_warmUnsupported && !_warmDisabledPlugins.contains(pluginId);
  }

  /// Asks the server to prepare [streamId] ahead of Play (WarmStream, see
  /// proto/media.proto). Fire-and-forget, never awaited and never retried:
  /// `started`/`joined`/`skipped` all need nothing more from us. [streamId]
  /// must be exactly the one the Play will send to ResolveStream — see
  /// pickSourceByLabel.
  void warmStream(String pluginId, String streamId) {
    if (pluginId.isEmpty || streamId.isEmpty || !canWarm(pluginId)) return;
    unawaited(_client
        .warmStream(WarmStreamRequest(pluginId: pluginId, streamId: streamId))
        .then((r) {
      perf('warm $pluginId $streamId → ${r.outcome}'
          '${r.reason.isEmpty ? '' : ' (${r.reason})'}');
      if (r.outcome == 'skipped' && r.reason == 'disabled') {
        _warmDisabledPlugins.add(pluginId);
      }
    }).catchError((Object e) {
      if (e is GrpcError && e.code == StatusCode.unimplemented) {
        _warmUnsupported = true;
      }
      perf('warm $pluginId $streamId failed: $e');
    }));
  }

  /// [startPositionSec]: the Continue Watching resume point, when applicable
  /// (see resume_seek.dart's resolveStartPositionSec) — lets the server warm
  /// the segments around that point instead of the first ones. 0 (the
  /// default) is the proto field's own "not applicable" value.
  ///
  /// [takeOver]: contract "One device playing per profile" — true only for
  /// the explicit "Guarda qui"/"Riprendi qui" retry after an ABORTED/
  /// playback_elsewhere signal (see grpc_errors.dart's isPlayingElsewhere).
  Stream<ResolveStreamEvent> resolveStream(String pluginId, String streamId,
          {double startPositionSec = 0, bool takeOver = false}) =>
      _client.resolveStream(ResolveRequest(
          pluginId: pluginId,
          streamId: streamId,
          startPositionSec: startPositionSec,
          takeOver: takeOver));

  /// Best-effort, never blocks the caller — see ReleasePlaybackRequest's own
  /// doc and MediaGrpcClient.releasePlayback. Call whenever the player
  /// closes on a device that was actually holding the lease (exiting the
  /// screen, end of content with no next episode, TV backgrounded a while,
  /// logout, profile switch) — never on an episode switch, which keeps
  /// playing on this same device.
  ///
  /// Sent after the progress writes still in flight (the player's final
  /// save goes out on the same exit): a write claims the profile's playback,
  /// so one landing after the release held it again for 90 s and the next
  /// device got "in riproduzione su un altro dispositivo".
  void releasePlayback() {
    final pending = List.of(_progressInFlight);
    unawaited(() async {
      if (pending.isNotEmpty) {
        await Future.wait(pending)
            .timeout(const Duration(seconds: 8), onTimeout: () => const []);
      }
      await _client.releasePlayback().catchError((e) {
        if (kDebugMode) debugPrint('[MediaRepo] releasePlayback error: $e');
        return ReleasePlaybackResponse();
      });
    }());
  }

  // updateProgress calls not answered yet (see releasePlayback).
  final _progressInFlight = <Future<Object?>>{};

  static const String _pluginOrderKeyPrefix = '__plugin_order__';

  // Per profile — the same device may have a kid's profile and an adult's
  // sharing the plugin list but wanting a different browsing order. Falls
  // back to the pre-per-profile key (a bare '__plugin_order__' row, with no
  // ':$profileId' suffix) so an order set before this became per-profile
  // isn't silently lost — it's just the shared starting point until a
  // profile reorders it, same fallback pattern as SettingsRepository.
  String get _pluginOrderKey {
    final pid = _interceptor.profileId;
    return (pid == null || pid.isEmpty)
        ? _pluginOrderKeyPrefix
        : '$_pluginOrderKeyPrefix:$pid';
  }

  Future<List<PluginInfo>> listPlugins() async => withNewEpisodesRow(
      _applyPluginPrefs(await _orderedPlugins(), await loadPluginPrefs()));

  // ── Nuovi episodi (new_episodes.dart) ──────────────────────────────────
  // One GetNewEpisodes answers every plugin's row: kept a few minutes per
  // profile, one call in flight. Any failure is an empty row (hidden), never
  // an error on the home; a server without the RPC isn't asked again.
  static const _newEpisodesTtl = Duration(minutes: 5);
  (String, DateTime, List<NewEpisode>)? _newEpisodesCache;
  (String, Future<List<NewEpisode>>)? _newEpisodesInFlight;
  bool _newEpisodesUnsupported = false;

  Future<List<NewEpisode>> _newEpisodes({bool fresh = false}) {
    if (_newEpisodesUnsupported) return Future.value(const []);
    final profile = _interceptor.profileId ?? '';
    final c = _newEpisodesCache;
    if (!fresh &&
        c != null &&
        c.$1 == profile &&
        DateTime.now().difference(c.$2) < _newEpisodesTtl) {
      return Future.value(c.$3);
    }
    final running = _newEpisodesInFlight;
    if (running != null && running.$1 == profile) return running.$2;
    final call = _fetchNewEpisodes(profile);
    _newEpisodesInFlight = (profile, call);
    call.whenComplete(() {
      if (identical(_newEpisodesInFlight?.$2, call)) {
        _newEpisodesInFlight = null;
      }
    });
    return call;
  }

  Future<List<NewEpisode>> _fetchNewEpisodes(String profile) async {
    try {
      final items = (await _client.getNewEpisodes()).items;
      if ((_interceptor.profileId ?? '') == profile) {
        _newEpisodesCache = (profile, DateTime.now(), items);
      }
      return items;
    } on GrpcError catch (e) {
      if (e.code == StatusCode.unimplemented) _newEpisodesUnsupported = true;
      return const <NewEpisode>[];
    } catch (_) {
      return const <NewEpisode>[];
    }
  }

  // Last good _orderedPlugins() result — HomeScreen refreshes it every ~30s,
  // so it's normally warm. listAllPlugins() falls back to it when a call
  // fails, so the per-plugin settings screen isn't left blank on a transient
  // gRPC error (e.g. right after another screen's request timed out).
  List<PluginInfo>? _lastOrdered;

  /// Whether the last list the server gave had any plugin at all, hidden ones
  /// included: an empty [listPlugins] with this true means the profile hides
  /// them all.
  bool get serverHasPlugins => _lastOrdered?.isNotEmpty ?? false;

  /// Every installed plugin in the profile's chosen order, with full catalog
  /// lists and WITHOUT the hide filter — for the settings screens, which have
  /// to keep a hidden plugin reachable so it can be re-enabled.
  Future<List<PluginInfo>> listAllPlugins() async {
    try {
      return await _orderedPlugins();
    } catch (_) {
      final cached = _lastOrdered;
      if (cached != null && cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  // LoadPluginsEvent is dispatched by auth, home, search and the shell at
  // about the same moment (4 ListPlugins in one web page load). They all want
  // the same wire response — profile prefs/order are applied per caller below,
  // so sharing the network call is safe across a profile switch.
  Future<PluginListResponse>? _listPluginsInFlight;

  Future<PluginListResponse> _fetchPluginList() => _listPluginsInFlight ??=
      _client.listPlugins().whenComplete(() => _listPluginsInFlight = null);

  // Last ListPlugins answer per profile, on disk (a layoutcache row, so
  // "Svuota cache" and a cache-version bump drop it too): what the home is
  // drawn from at the next cold start before the server has answered —
  // see cachedPlugins / PluginBloc._onLoad. Written only when it changed:
  // the 30 s poll would otherwise rewrite the same bytes forever.
  static const String _pluginsSnapshotPrefix = '__plugins_snapshot__:';
  String? _lastPluginsSnapshot;

  void _savePluginsSnapshot(PluginListResponse resp) {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return;
    final encoded = base64Encode(resp.writeToBuffer());
    if ('$pid|$encoded' == _lastPluginsSnapshot) return;
    _lastPluginsSnapshot = '$pid|$encoded';
    unawaited(_writeEntry(LayoutCache()
      ..screenEndpoint = '$_pluginsSnapshotPrefix$pid'
      ..jsonLayoutStructure = encoded
      ..cachedAtTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000));
  }

  PluginListResponse? _readPluginsSnapshot(String profileId) {
    final entry = _readEntry('$_pluginsSnapshotPrefix$profileId');
    if (entry == null || entry.jsonLayoutStructure.isEmpty) return null;
    try {
      return PluginListResponse.fromBuffer(
          base64Decode(entry.jsonLayoutStructure));
    } catch (_) {
      return null;
    }
  }

  /// Synchronous — the splash asks it before AuthBloc has done anything:
  /// can the home be drawn from disk for [profileId] right away?
  bool hasStartupSnapshot(String profileId) =>
      profileId.isNotEmpty && _readPluginsSnapshot(profileId) != null;

  /// The plugin list as of the last successful ListPlugins for the active
  /// profile — same order and home customisation as [listPlugins], no
  /// network. Null when there's none. Plugin statuses in it are as old as
  /// the snapshot; the caller replaces them with the live answer.
  Future<List<PluginInfo>?> cachedPlugins() async {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return null;
    final resp = _readPluginsSnapshot(pid);
    if (resp == null || resp.plugins.isEmpty) return null;
    return withNewEpisodesRow(
        _applyPluginPrefs(await _orderPlugins(resp), await loadPluginPrefs()));
  }

  Future<List<PluginInfo>> _orderedPlugins() async {
    final resp = await _fetchPluginList();
    _savePluginsSnapshot(resp);
    final sorted = await _orderPlugins(resp);
    _lastOrdered = sorted;
    return sorted;
  }

  Future<List<PluginInfo>> _orderPlugins(PluginListResponse resp) async {
    // Before anything opens one of their titles (plugin_kinds.dart).
    resp.plugins.forEach(PluginKinds.of);
    // mycelium-core's ListPlugins ranges over a Go map internally, so the
    // wire order is randomized on every single call — never rely on it.
    // Sorting here gives a stable fallback (both for a profile that never
    // set a custom order, and for the "newly added plugin" tail below)
    // instead of the nav silently reshuffling itself every ~30s.
    //
    // Sorted by pluginId, not by name: `name` is plugin-reported metadata
    // that can still be empty/generic on the very first call right after
    // launch, while a plugin's own backend process is still finishing
    // startup — sorting by it then meant the very first render used
    // whatever incomplete names had arrived so far, and the nav visibly
    // reordered itself a few seconds later once every plugin had reported
    // its real name. pluginId is known and stable from the moment a plugin
    // is registered, so sorting by it gives the same order on every call,
    // including the first.
    final byName = List<PluginInfo>.from(resp.plugins)
      ..sort((a, b) => a.pluginId.compareTo(b.pluginId));
    final order = await loadPluginOrder();
    List<PluginInfo> sorted;
    if (order.isEmpty) {
      sorted = byName;
    } else {
      final byId = {for (final p in byName) p.pluginId: p};
      sorted = <PluginInfo>[];
      for (final id in order) {
        if (byId.containsKey(id)) sorted.add(byId.remove(id)!);
      }
      sorted.addAll(byId.values); // newly added plugins go to the end, by name
    }
    return sorted;
  }

  /// Applies the active profile's home-customisation: drops hidden plugins
  /// entirely, and for the rest reorders + filters each plugin's catalog
  /// (carousel) list. Returns fresh PluginInfo clones where catalogs were
  /// touched so the cached wire objects aren't mutated.
  List<PluginInfo> _applyPluginPrefs(
      List<PluginInfo> plugins, PluginPrefs prefs) {
    if (prefs.isEmpty) return plugins;
    final out = <PluginInfo>[];
    for (final p in plugins) {
      if (prefs.isPluginHidden(p.pluginId)) continue;
      final cp = prefs.catalogPrefs(p.pluginId);
      if (cp.isEmpty) {
        out.add(p);
        continue;
      }
      final srcById = {for (final c in p.catalogs) c.id: c};
      final seen = <String>{};
      final ordered = <CatalogDef>[];
      for (final id in cp.order) {
        final c = srcById[id];
        if (c != null && !cp.isHidden(id) && seen.add(id)) ordered.add(c);
      }
      // Catalogs not covered by the saved order (e.g. added server-side
      // after the user last customised) keep their original relative order
      // and stay visible unless explicitly hidden.
      for (final c in p.catalogs) {
        if (!seen.contains(c.id) && !cp.isHidden(c.id)) {
          ordered.add(c);
          seen.add(c.id);
        }
      }
      // Fresh PluginInfo + fresh CatalogDefs so nothing in the cached wire
      // object graph is mutated or re-parented.
      final clone = PluginInfo()..mergeFromMessage(p);
      clone.catalogs
        ..clear()
        ..addAll(ordered.map((c) => CatalogDef()..mergeFromMessage(c)));
      out.add(clone);
    }
    return out;
  }

  // Returns (ok, message) rather than throwing on ok=false — a task already
  // running is an expected, common outcome (see TriggerRefreshResponse's
  // doc), not an error the caller should treat like a failed request.
  Future<TriggerRefreshResponse> triggerRefresh(String pluginId) =>
      _client.triggerRefresh(pluginId);

  // A device that's been paired for a while never re-pulls ProfilePrefs
  // (subtitles + plugin order/visibility) from the server on its own:
  // AuthBloc._onAppStarted's "remembered profile" cold-start path — the
  // common case, every launch after the first — reads straight from the
  // local profile cache and never calls syncProfilesFromServer(); that only
  // happens at a fresh pairing or when the profile picker is shown. So a
  // reorder made on another device would otherwise never arrive here until
  // something else forced a full re-sync. loadPluginOrder/loadPluginPrefs
  // below are the one shared read path every platform's UI already goes
  // through (see plugin_bloc.dart/mobile_plugins_screen.dart/
  // desktop_settings_pane.dart/plugin_settings_screen.dart), so refreshing
  // here — instead of teaching each of those call sites separately —
  // covers all of them at once.
  //
  // Fire-and-forget on purpose, not awaited before returning below: this
  // must never add a network round-trip to the latency of showing the home
  // screen's plugin row. It corrects SettingsRepository's cache in the
  // background; the fix becomes visible on the *next* call (PluginBloc's
  // own ~30s poll already re-runs loadPluginOrder/loadPluginPrefs, so a
  // stale order self-heals within about one poll cycle, not instantly but
  // without ever blocking).
  //
  // Debounced because listPlugins() calls both loadPluginOrder() and
  // loadPluginPrefs() back-to-back on every poll: without this they'd fire
  // two syncProfilesFromServer() calls each time for no benefit.
  DateTime? _lastPrefsSync;
  static const _prefsSyncMinInterval = Duration(seconds: 10);

  void _refreshProfilePrefsIfStale() {
    final now = DateTime.now();
    if (_lastPrefsSync != null &&
        now.difference(_lastPrefsSync!) < _prefsSyncMinInterval) {
      return;
    }
    _lastPrefsSync = now;
    unawaited(_syncProfilePrefsBestEffort());
  }

  Future<void> _syncProfilePrefsBestEffort() async {
    try {
      await getIt<AuthRepository>().syncProfilesFromServer();
    } catch (_) {
      // Best-effort — whatever's already cached in SettingsRepository just
      // stays as-is, same as before this existed.
    }
  }

  /// Server-synced (SettingsRepository, part of the profile's ProfilePrefs
  /// blob) — follows the profile to every paired device. Used to be
  /// local-only under [_pluginOrderKey] below, which meant pairing a new
  /// device lost any custom order; that key now only serves the one-time
  /// migration in [_legacyLoadPluginOrder].
  Future<List<String>> loadPluginOrder() async {
    _refreshProfilePrefsIfStale();
    final synced = _settings.getPluginOrder();
    final marker = _legacyMigratedKey(_pluginOrderKeyPrefix);
    final migrated = _prefs.getBool(marker) ?? false;
    if (synced.isNotEmpty || migrated) {
      if (!migrated) unawaited(_prefs.setBool(marker, true));
      return synced;
    }
    // Once per profile: the legacy row is never deleted, so "synced is
    // empty" alone can't mean "not migrated yet" — see loadPluginPrefs.
    final legacy = await _legacyLoadPluginOrder();
    await _prefs.setBool(marker, true);
    if (legacy.isNotEmpty) {
      await _settings.setPluginOrder(legacy);
    }
    return legacy;
  }

  /// Device-local flag: the old local-only row of [prefix] (plugin order or
  /// home customisation) was already copied into the synced ProfilePrefs
  /// for the active profile. Outside the 'layoutcache:' keyspace, so a
  /// catalog-cache wipe leaves it alone.
  String _legacyMigratedKey(String prefix) {
    final pid = _interceptor.profileId ?? '';
    return '__legacy_migrated__$prefix:$pid';
  }

  Future<List<String>> _legacyLoadPluginOrder() async {
    final entry =
        _readEntry(_pluginOrderKey) ?? _readEntry(_pluginOrderKeyPrefix);
    if (entry == null || entry.jsonLayoutStructure.isEmpty) return [];
    try {
      final list = jsonDecode(entry.jsonLayoutStructure) as List<dynamic>;
      return list.cast<String>();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePluginOrder(List<String> pluginIds) =>
      _settings.setPluginOrder(pluginIds);

  // ── per-plugin home customisation (visibility + catalog order/hiding) ──
  // Same per-profile keying + bare-key fallback as _pluginOrderKey above —
  // kept only for the one-time legacy-migration read in
  // _legacyLoadPluginPrefs, same story as loadPluginOrder above.
  static const String _pluginPrefsKeyPrefix = '__plugin_prefs__';

  String get _pluginPrefsKey {
    final pid = _interceptor.profileId;
    return (pid == null || pid.isEmpty)
        ? _pluginPrefsKeyPrefix
        : '$_pluginPrefsKeyPrefix:$pid';
  }

  /// Server-synced, same story as [loadPluginOrder] above.
  ///
  /// The old local-only row is copied into the synced prefs once per
  /// profile. It used to be copied whenever the synced prefs were empty —
  /// but they become empty again when the user un-hides the last hidden
  /// plugin, and the old row (never deleted) then brought the plugin back
  /// as hidden at the next load (a plugin update or a crash re-lists the
  /// plugins).
  Future<PluginPrefs> loadPluginPrefs() async {
    _refreshProfilePrefsIfStale();
    final synced = _settings.getPluginPrefs();
    final marker = _legacyMigratedKey(_pluginPrefsKeyPrefix);
    final migrated = _prefs.getBool(marker) ?? false;
    if (!synced.isEmpty || migrated) {
      if (!migrated) unawaited(_prefs.setBool(marker, true));
      return synced;
    }
    final legacy = await _legacyLoadPluginPrefs();
    await _prefs.setBool(marker, true);
    if (!legacy.isEmpty) {
      await _settings.setPluginPrefs(legacy);
    }
    return legacy;
  }

  Future<PluginPrefs> _legacyLoadPluginPrefs() async {
    final entry =
        _readEntry(_pluginPrefsKey) ?? _readEntry(_pluginPrefsKeyPrefix);
    if (entry == null || entry.jsonLayoutStructure.isEmpty) {
      return const PluginPrefs();
    }
    return PluginPrefs.decode(entry.jsonLayoutStructure);
  }

  Future<void> savePluginPrefs(PluginPrefs prefs) =>
      _settings.setPluginPrefs(prefs);

  /// Saves playback position + metadata (title, poster, rating, genres,
  /// plot, year) via gRPC, in one call — used both for the periodic
  /// heartbeat and for pause/dispose. Empty-string/zero fields merge
  /// server-side (UpsertProgress keeps the previously stored value instead
  /// of blanking it), so a position-only heartbeat doesn't need to resend
  /// metadata every tick.
  ///
  /// Returns the raw response (null on any error — logged, never thrown) so
  /// callers can check `playbackElsewhere`/`playingOn` (contract "One device
  /// playing per profile"): this device's next heartbeat/markStarted call
  /// after another device takes over the profile's playback lease is how it
  /// learns about it. Most callers don't care and just ignore the result,
  /// same as when this returned `void`.
  Future<ProgressResponse?> updateProgress({
    required String pluginId,
    required String mediaId,
    required Duration position,
    Duration totalDuration = Duration.zero,
    String parentId = '',
    String title = '',
    String showTitle = '',
    String poster = '',
    double rating = 0.0,
    List<String> genres = const [],
    String plot = '',
    int year = 0,
    // 0 = unknown/not-episodic (a movie) — same keep-if-empty merge as the
    // rest of this metadata server-side. See episode_poster.dart's
    // numberForEpisode() for how callers compute these.
    int seasonNumber = 0,
    int episodeNumber = 0,
    // false: a caller replaying/deciding itself (cw_advance.dart) — a
    // failure is reported (null) but not queued for later.
    bool queueOffline = true,
    // A write from the offline queue — see MediaGrpcClient.updateProgress.
    bool replay = false,
  }) async {
    final req = ProgressRequest(
      pluginId: pluginId,
      mediaId: mediaId,
      parentId: parentId,
      currentPosition: Int64(position.inSeconds),
      totalDuration: Int64(totalDuration.inSeconds),
      title: title,
      // The series name for an episode — the card's overline. Empty for a
      // movie, which merges server-side (keeps any stored value).
      navigationContext: showTitle,
      poster: poster,
      rating: rating,
      genres: genres,
      plot: plot,
      year: year,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      // As the server last described the series (details, Continue
      // Watching…): keeps "Ep. 350" on the card this write makes.
      episodeNumbering: EpisodeNumberings.of(pluginId, parentId),
    );
    try {
      final call = _client.updateProgress(req, replay: replay);
      final tracked = call.then<Object?>((r) => r, onError: (_) => null);
      _progressInFlight.add(tracked);
      unawaited(tracked.whenComplete(() => _progressInFlight.remove(tracked)));
      final resp = await call;
      // Watching a row removed offline brings it back: its queued removal
      // must not delete it later.
      final pending = _cwPending();
      if (pending.remove(_cwKey(pluginId, mediaId))) {
        await _setCwPending(pending);
      }
      // Reachable again: what was written offline goes out now — minus
      // anything this write just made stale.
      final pid = _interceptor.profileId;
      if (pid != null && pid.isNotEmpty && !_cwQueue.isEmpty(pid)) {
        await _cwQueue.dropSuperseded(pid, pluginId, mediaId, parentId);
        unawaited(flushCwOffline());
      }
      return resp;
    } catch (e) {
      if (_handledSessionExpiry(e)) return null;
      if (_handledProfileLock(e)) return null;
      if (kDebugMode) debugPrint('[MediaRepo] updateProgress error: $e');
      if (queueOffline) await _queueCw((pid) => _cwQueue.addUpdate(pid, req));
      return null;
    }
  }

  // ── Continue Watching written while offline ─────────────────────────────
  // A download watched with no server (a train), or a Wi-Fi drop
  // mid-episode: progress, automatic removals and "move to the next
  // episode" are queued per profile (CwOfflineQueue) and replayed in order
  // at the next write or Continue Watching fetch that reaches the server.
  late final CwOfflineQueue _cwQueue = CwOfflineQueue(_prefs);
  Future<void>? _cwFlushing;

  Future<void> _queueCw(Future<void> Function(String pid) add) async {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return;
    try {
      await add(pid);
    } catch (_) {}
  }

  /// See [advanceContinueWatching]: the server didn't answer, retry later.
  Future<void> queueCwAdvance(CwAdvanceRequest r) =>
      _queueCw((pid) => _cwQueue.addAdvance(pid, r));

  /// Replays the offline queue, oldest first; stops at the first op the
  /// server still doesn't take (the rest waits for the next try). One run
  /// at a time.
  Future<void> flushCwOffline() {
    final running = _cwFlushing;
    if (running != null) return running;
    final f = _flushCwOffline().whenComplete(() => _cwFlushing = null);
    _cwFlushing = f;
    return f;
  }

  Future<void> _flushCwOffline() async {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty || _cwQueue.isEmpty(pid)) return;
    final ops = _cwQueue.read(pid);
    var sent = 0;
    for (final op in ops) {
      bool? ok;
      try {
        switch (op) {
          case CwQueuedUpdate(:final request):
            await _client.updateProgress(request, replay: true);
            ok = true;
          case CwQueuedDelete(:final pluginId, :final mediaId):
            await _client.deleteProgress(
                DeleteProgressRequest(pluginId: pluginId, mediaId: mediaId));
            _dropFromCwSnapshot(pluginId, mediaId);
            ok = true;
          case CwQueuedAdvance(:final request):
            ok = await tryAdvanceContinueWatching(this, request, replay: true);
        }
      } catch (e) {
        // The session or profile lock refused it: nothing a retry fixes.
        if (isUnauthenticated(e) || isProfileLocked(e)) ok = true;
      }
      if (ok != true) break;
      sent++;
    }
    if (sent == 0) return;
    // Re-read: ops may have been queued while this ran.
    final now = _cwQueue.read(pid);
    final done = ops.take(sent).map(_cwOpId).toSet();
    await _cwQueue.write(pid, [
      for (final op in now)
        if (!done.contains(_cwOpId(op))) op
    ]);
  }

  static String _cwOpId(CwQueuedOp op) => switch (op) {
        CwQueuedUpdate(:final request) =>
          'u\u0000${request.pluginId}\u0000${request.mediaId}\u0000${request.currentPosition}',
        CwQueuedDelete(:final pluginId, :final mediaId) =>
          'd\u0000$pluginId\u0000$mediaId',
        CwQueuedAdvance(:final request) =>
          'a\u0000${request.pluginId}\u0000${request.seriesId}\u0000${request.currentCwId}',
      };

  /// The rows written offline, newest first, as Continue Watching items —
  /// laid over the copy on disk while the server is unreachable.
  List<ContinueWatchingItem> _queuedCwItems() {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty || _cwQueue.isEmpty(pid)) return const [];
    return [
      for (final op in _cwQueue.read(pid).reversed)
        if (op is CwQueuedUpdate)
          ContinueWatchingItem(
            providerID: op.request.pluginId,
            playableID: op.request.mediaId,
            parentID: op.request.parentId,
            title: op.request.title,
            showTitle: op.request.navigationContext,
            poster: op.request.poster,
            progressTime: op.request.currentPosition.toDouble(),
            totalTime: op.request.totalDuration.toDouble(),
            rating: op.request.rating,
            genres: op.request.genres,
            plot: op.request.plot,
            year: op.request.year,
            seasonNumber: op.request.seasonNumber,
            episodeNumber: op.request.episodeNumber,
            episodeNumbering: op.request.episodeNumbering,
          )
    ];
  }

  List<ContinueWatchingItem> _withQueued(List<ContinueWatchingItem> items) {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty || _cwQueue.isEmpty(pid)) return items;
    final ops = _cwQueue.read(pid);
    final deleted = {
      for (final op in ops)
        if (op is CwQueuedDelete) _cwKey(op.pluginId, op.mediaId)
    };
    final queued = _queuedCwItems();
    // One row per series, like the server keeps it: the newest offline
    // episode replaces the series' older row.
    final seen = <String>{};
    final out = <ContinueWatchingItem>[];
    for (final i in [...queued, ...items]) {
      if (deleted.contains(_cwKey(i.providerID, i.playableID))) continue;
      final group = i.parentID.isNotEmpty
          ? 'p\u0000${i.providerID}\u0000${i.parentID}'
          : 'm\u0000${_cwKey(i.providerID, i.playableID)}';
      if (seen.add(group)) out.add(i);
    }
    return out;
  }

  /// Returns whether the delete actually reached the server — callers doing
  /// an optimistic UI removal (ContinueWatchingBloc) need this to roll back
  /// when it didn't, instead of the item just vanishing from the list with
  /// no way to tell the delete silently failed server-side.
  // Continue Watching removals made while the server didn't answer: kept
  // per profile (a plain prefs list of "plugin\u0000media"), hidden from
  // every list from then on and sent again at the next successful fetch —
  // otherwise a row removed offline came straight back at the next start.
  static const String _cwPendingPrefix = 'cw_pending_removals:';

  String? get _cwPendingKey {
    final pid = _interceptor.profileId;
    return (pid == null || pid.isEmpty) ? null : '$_cwPendingPrefix$pid';
  }

  Set<String> _cwPending() {
    final key = _cwPendingKey;
    return key == null ? {} : (_prefs.getStringList(key) ?? const []).toSet();
  }

  Future<void> _setCwPending(Set<String> pending) async {
    final key = _cwPendingKey;
    if (key == null) return;
    if (pending.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setStringList(key, pending.toList());
    }
  }

  static String _cwKey(String pluginId, String mediaId) =>
      '$pluginId\u0000$mediaId';

  List<ContinueWatchingItem> _withoutPending(List<ContinueWatchingItem> items) {
    final pending = _cwPending();
    if (pending.isEmpty) return items;
    return [
      for (final i in items)
        if (!pending.contains(_cwKey(i.providerID, i.playableID))) i
    ];
  }

  /// The user removed a Continue Watching row. True when it's gone from the
  /// server — or queued because the server didn't answer (see
  /// [_cwPendingPrefix]); false only when the session or the profile lock
  /// refused it, which nothing queued could fix.
  /// The release calendar from today for [days] days, every plugin
  /// (calendar.dart), the followed series marked. Errors are the caller's to
  /// show.
  Future<CalendarResponse> getCalendar({int days = 14}) async {
    final (key, from, to) = _calendarRange(days);
    final r = await _client.getCalendar(CalendarRequest(from: from, to: to));
    _calendar = (key, r);
    return r;
  }

  /// The last answer of [getCalendar] for this profile and today, null when
  /// there is none: another profile's marks and yesterday's list are no use.
  CalendarResponse? lastCalendar({int days = 14}) {
    final c = _calendar;
    return c != null && c.$1 == _calendarRange(days).$1 ? c.$2 : null;
  }

  (String, CalendarResponse)? _calendar;

  (String key, String from, String to) _calendarRange(int days) {
    String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final now = calendarNow();
    final from = ymd(now);
    final to = ymd(DateTime(now.year, now.month, now.day + days - 1));
    return ('${_interceptor.profileId}|$from|$to', from, to);
  }

  @visibleForTesting
  DateTime Function() calendarNow = DateTime.now;

  /// The profile's "La mia lista", most recently added first.
  Future<List<MyListItem>> getMyList() async =>
      (await _client.getMyList(MyListRequest())).items;

  /// Adds [item] (in: true) or removes it — only pluginId/mediaId matter
  /// for a removal. Throws on failure; the caller rolls its optimistic
  /// state back.
  Future<void> setInMyList(MyListItem item, {required bool inList}) =>
      _client.setMyListItem(SetMyListItemRequest(item: item, inList: inList));

  /// The profile's own playlists of every plugin, without their songs.
  Future<List<Playlist>> getPlaylists() async =>
      (await _client.getPlaylists()).playlists;

  Future<Playlist> getPlaylist(String id) => _client.getPlaylist(id);

  /// Without an id: a new one. [setItems]: the songs are replaced too.
  Future<Playlist> savePlaylist(Playlist p, {bool setItems = false}) => _client
      .savePlaylist(SavePlaylistRequest(playlist: p, setItems: setItems));

  /// How many of [items] weren't there yet.
  Future<int> addToPlaylist(String id, List<CatalogItem> items) async =>
      (await _client.addToPlaylist(AddToPlaylistRequest(id: id, items: items)))
          .added;

  Future<void> deletePlaylist(String id) => _client.deletePlaylist(id);

  Future<bool> removeFromContinueWatching(
      {required String providerID, required String playableID}) async {
    try {
      await _client.deleteProgress(
          DeleteProgressRequest(pluginId: providerID, mediaId: playableID));
      _dropFromCwSnapshot(providerID, playableID);
      return true;
    } catch (e) {
      if (_handledSessionExpiry(e)) return false;
      if (_handledProfileLock(e)) return false;
      await _setCwPending(_cwPending()..add(_cwKey(providerID, playableID)));
      _dropFromCwSnapshot(providerID, playableID);
      return true;
    }
  }

  // The server answers again: send the queued removals. What still fails
  // stays queued (and hidden) for the next time.
  Future<void> _flushCwPending() async {
    final pending = _cwPending();
    if (pending.isEmpty) return;
    final left = <String>{};
    for (final key in pending) {
      final parts = key.split('\u0000');
      if (parts.length != 2) continue;
      try {
        await _client.deleteProgress(
            DeleteProgressRequest(pluginId: parts[0], mediaId: parts[1]));
      } catch (_) {
        left.add(key);
      }
    }
    await _setCwPending(left);
  }

  Future<bool> deleteProgress({
    required String providerID,
    required String playableID,
    // See updateProgress's queueOffline.
    bool queueOffline = true,
  }) async {
    try {
      await _client.deleteProgress(DeleteProgressRequest(
        pluginId: providerID,
        mediaId: playableID,
      ));
      _dropFromCwSnapshot(providerID, playableID);
      final pid = _interceptor.profileId;
      if (pid != null && pid.isNotEmpty) {
        await _cwQueue.dropSuperseded(pid, providerID, playableID, '');
      }
      return true;
    } catch (e) {
      if (_handledSessionExpiry(e)) return false;
      if (_handledProfileLock(e)) return false;
      if (kDebugMode) debugPrint('[MediaRepo] deleteProgress error: $e');
      if (queueOffline) {
        await _queueCw(
            (pid) => _cwQueue.addDelete(pid, providerID, playableID));
      }
      return false;
    }
  }

  /// Fetches items the user has not yet finished watching, most recent first.
  /// [parentId]/[pluginId] are optional server-side filters — the proto and
  /// generated gRPC client already supported them
  /// (`ContinueWatchingRequest.parent_id`/`plugin_id`), this method just
  /// hadn't exposed them yet. Used by the details screens' watch buttons to
  /// ask "is there progress for this specific series/movie?" instead of
  /// fetching the whole list and filtering client-side.
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      await fetchContinueWatching(
          limit: limit, parentId: parentId, pluginId: pluginId) ??
      const [];

  /// [getContinueWatching] that tells a failure (null) apart from an empty
  /// list — ContinueWatchingBloc must not replace the row it drew from disk
  /// with nothing just because the server didn't answer.
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
      {int limit = 20, String? parentId, String? pluginId}) async {
    try {
      // Offline writes first, so this answer already includes them. A
      // failure there leaves them queued; the fetch itself still decides.
      await flushCwOffline().catchError((_) {});
      final resp = await _client.getContinueWatching(ContinueWatchingRequest(
        limit: limit,
        parentId: parentId,
        pluginId: pluginId,
      ));
      // The home row (unfiltered) is kept on disk per profile — drawn at the
      // next cold start before the server answers (cachedContinueWatching).
      // Reachable again: queued removals go out now, and stay out of this
      // answer — and of the copy kept on disk — either way (the answer may
      // predate them).
      final pending = _cwPending();
      if (pending.isNotEmpty) {
        await _flushCwPending();
        resp.items.removeWhere(
            (i) => pending.contains(_cwKey(i.pluginId, i.mediaId)));
      }
      if (parentId == null && pluginId == null) _saveCwSnapshot(resp);
      final items = _cwItems(resp);
      // A format remembered for a content lasts as long as its Continue
      // Watching row — only a successful, unfiltered fetch can say which
      // rows are gone (never the [] an error returns below).
      if (parentId == null && pluginId == null) {
        contentViewModes.prune(items, complete: items.length < limit);
      }
      return items;
    } catch (e) {
      if (_handledSessionExpiry(e)) return null;
      if (_handledProfileLock(e)) return null;
      if (kDebugMode) debugPrint('[MediaRepo] getContinueWatching error: $e');
      return null;
    }
  }

  static const String _cwSnapshotPrefix = '__cw_snapshot__:';

  void _saveCwSnapshot(ContinueWatchingResponse resp) {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return;
    unawaited(_writeEntry(LayoutCache()
      ..screenEndpoint = '$_cwSnapshotPrefix$pid'
      ..jsonLayoutStructure = base64Encode(resp.writeToBuffer())
      ..cachedAtTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000));
  }

  // A removed row must not come back from disk at the next cold start (for
  // the second or two before the live list replaces it).
  void _dropFromCwSnapshot(String pluginId, String mediaId) {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return;
    final entry = _readEntry('$_cwSnapshotPrefix$pid');
    if (entry == null || entry.jsonLayoutStructure.isEmpty) return;
    try {
      final resp = ContinueWatchingResponse.fromBuffer(
          base64Decode(entry.jsonLayoutStructure));
      resp.items
          .removeWhere((i) => i.pluginId == pluginId && i.mediaId == mediaId);
      _saveCwSnapshot(resp);
    } catch (_) {}
  }

  /// The home's Continue Watching row as of the last successful fetch for
  /// the active profile, no network, with what was watched offline since
  /// laid over it. Null when there's none.
  List<ContinueWatchingItem>? cachedContinueWatching() {
    final pid = _interceptor.profileId;
    if (pid == null || pid.isEmpty) return null;
    final entry = _readEntry('$_cwSnapshotPrefix$pid');
    if (entry == null || entry.jsonLayoutStructure.isEmpty) {
      final queued = _withQueued(const []);
      return queued.isEmpty ? null : queued;
    }
    try {
      return _withQueued(_withoutPending(_cwItems(
          ContinueWatchingResponse.fromBuffer(
              base64Decode(entry.jsonLayoutStructure)))));
    } catch (_) {
      return null;
    }
  }

  List<ContinueWatchingItem> _cwItems(ContinueWatchingResponse resp) =>
      resp.items
          .map((i) => ContinueWatchingItem(
                providerID: i.pluginId,
                playableID: i.mediaId,
                parentID: i.parentId,
                title: i.title,
                showTitle: i.navigationContext,
                poster: i.poster,
                progressTime: i.progressTime,
                totalTime: i.totalTime,
                lastUpdated: ContinueWatchingItem.parseStamp(i.lastUpdated),
                rating: i.rating,
                genres: i.genres,
                plot: i.plot,
                year: i.year,
                seasonNumber: i.seasonNumber,
                episodeNumber: i.episodeNumber,
                episodeNumbering: i.episodeNumbering,
                badge: i.badge,
              ))
          .toList();

  // ── Offline downloads ────────────────────────────────────────────────────
  // Thin pass-throughs, deliberately NOT swallowing errors here (unlike
  // getContinueWatching/deleteProgress above) — the caller (DownloadOptionsCubit/
  // DownloadsBloc) needs the real exception to tell FAILED_PRECONDITION (a
  // ready-to-show message, never retried — see grpc_errors.dart's own doc)
  // apart from UNAVAILABLE ("downloads not active on this server", per the
  // contract) apart from a genuine transient failure. `available: false` +
  // `unavailable_reason` on a normal DownloadOptionsResponse is not an error
  // at all — that's just a field on a successful response.
  Future<DownloadOptionsResponse> getDownloadOptions(
          String pluginId, String streamId) =>
      _client.getDownloadOptions(
          DownloadOptionsRequest(pluginId: pluginId, streamId: streamId));

  Future<DownloadInfo> createDownload(CreateDownloadRequest request) =>
      _client.createDownload(request);

  /// A whole season/next-N batch — a single RPC, the server keys the chosen
  /// variant/audio/subtitle ids (criteria, not fixed values) against each
  /// item's own resolve. See CreateDownloadsResponse.estimatedTotalBytes for
  /// the server's own total once this returns (the sheet shows a client-side
  /// estimate — first item's weight × N — before confirming, since that
  /// number doesn't exist until this call actually runs).
  Future<CreateDownloadsResponse> createDownloads(
          CreateDownloadsRequest request) =>
      _client.createDownloads(request);

  Future<ListDownloadsResponse> listDownloads() => _client.listDownloads();

  Future<bool> cancelDownload(String downloadId) async {
    try {
      final resp = await _client.cancelDownload(downloadId);
      return resp.ok;
    } catch (e) {
      if (_handledSessionExpiry(e)) return false;
      if (_handledProfileLock(e)) return false;
      if (kDebugMode) debugPrint('[MediaRepo] cancelDownload error: $e');
      return false;
    }
  }

  Future<bool> deleteDownload(String downloadId) async {
    try {
      final resp = await _client.deleteDownload(downloadId);
      return resp.ok;
    } catch (e) {
      if (_handledSessionExpiry(e)) return false;
      if (_handledProfileLock(e)) return false;
      if (kDebugMode) debugPrint('[MediaRepo] deleteDownload error: $e');
      return false;
    }
  }

  /// Deliberately NOT swallowing errors (unlike cancel/deleteDownload above)
  /// — the caller (the local-index ack queue) needs to tell "genuinely
  /// failed, don't mark it acked" apart from "ok, or the download/server
  /// already forgot about it entirely" itself. See AckDownloadFetched's own
  /// doc: a server-side "delete after fetched" config can make the download
  /// disappear from ListDownloads on its own right after this succeeds —
  /// that's expected, not a failure.
  Future<bool> ackDownloadFetched(String downloadId) async {
    final resp = await _client.ackDownloadFetched(downloadId);
    return resp.ok;
  }

  Future<List<PluginSettingField>> getPluginSettings(
      String pluginId, String profileId) async {
    try {
      final resp = await _client.getPluginSettings(pluginId, profileId);
      return resp.fields;
    } on GrpcError catch (e) {
      // A server without this call has no settings to give: not a failure to
      // retry.
      if (e.code == StatusCode.unimplemented) return const [];
      rethrow;
    }
  }

  Future<bool> savePluginSetting(
      String pluginId, String profileId, String key, String value) async {
    final resp =
        await _client.savePluginSetting(pluginId, profileId, key, value);
    return resp.ok;
  }

  // ── cache helpers ──────────────────────────────────────────────────────────

  Future<void> _updateCache(String endpoint, CatalogResponse response) async {
    final items = response.items
        .map((i) => {
              'id': i.id,
              'title': i.title,
              'poster_url': i.posterUrl,
              'fanart_url': i.extra['fanart_url'] ?? '',
              'media_type': i.mediaType,
              'is_dir': i.isDir,
              'year': i.year,
              'rating': i.rating,
              'genres': i.extra['genres'] ?? '',
              'plot': i.extra['plot'] ?? '',
              'image_hint': i.extra['image_hint'] ?? '',
              'anilist_id': i.extra['anilist_id'] ?? '',
              'mal_id': i.extra['mal_id'] ?? '',
              'lang': i.extra['lang'] ?? '',
              'subs': i.extra['subs'] ?? '',
              'subtype': i.extra['subtype'] ?? '',
              'logo_url': i.logoUrl,
              'rank': i.rank,
              'badge': i.badge,
              // Every extra key, not just the ones above: a live row read
              // back from here had lost is_live/sport_cat/the start time —
              // no LIVE badge and no "starts in" until the network answered.
              'extra': Map<String, String>.of(i.extra),
              if (i.hasLogoMeta())
                'logo_meta': base64Encode(i.logoMeta.writeToBuffer()),
            })
        .toList();
    final jsonStr = jsonEncode({'items': items, 'has_more': response.hasMore});

    final entry = LayoutCache()
      ..screenEndpoint = endpoint
      ..jsonLayoutStructure = jsonStr
      ..cachedAtTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    await _writeEntry(entry);
  }

  static LogoMeta? _cachedLogoMeta(Object? encoded) {
    if (encoded is! String) return null;
    try {
      return LogoMeta.fromBuffer(base64Decode(encoded));
    } catch (_) {
      return null;
    }
  }

  CatalogResponse _parseCachedCatalog(String jsonStr) {
    try {
      final map = jsonDecode(jsonStr) as Map<String, dynamic>;
      final rawItems = map['items'] as List<dynamic>? ?? [];
      final items = rawItems.map((e) {
        final m = e as Map<String, dynamic>;
        final fanartUrl = m['fanart_url'] as String? ?? '';
        final genres = m['genres'] as String? ?? '';
        final plot = m['plot'] as String? ?? '';
        final imageHint = m['image_hint'] as String? ?? '';
        final anilistId = m['anilist_id'] as String? ?? '';
        final malId = m['mal_id'] as String? ?? '';
        final lang = m['lang'] as String? ?? '';
        final subs = m['subs'] as String? ?? '';
        final subtype = m['subtype'] as String? ?? '';
        final logoUrl = m['logo_url'] as String? ?? '';
        return CatalogItem(
          id: m['id'] as String? ?? '',
          title: m['title'] as String? ?? '',
          posterUrl: m['poster_url'] as String? ?? '',
          logoUrl: logoUrl,
          logoMeta: _cachedLogoMeta(m['logo_meta']),
          mediaType: m['media_type'] as String? ?? '',
          isDir: m['is_dir'] as bool? ?? false,
          year: m['year'] as int? ?? 0,
          rating: (m['rating'] as num?)?.toDouble() ?? 0.0,
          rank: m['rank'] as int? ?? 0,
          badge: m['badge'] as String? ?? '',
          extra: {
            'fanart_url': fanartUrl,
            'genres': genres,
            'plot': plot,
            'image_hint': imageHint,
            'anilist_id': anilistId,
            'mal_id': malId,
            'lang': lang,
            'subs': subs,
            'subtype': subtype,
            // The full map (cache version 14+) wins over the picked keys.
            if (m['extra'] is Map)
              for (final e in (m['extra'] as Map).entries)
                if (e.value is String) e.key as String: e.value as String,
          }.entries,
        );
      }).toList();
      return CatalogResponse(
          items: items, hasMore: map['has_more'] as bool? ?? false);
    } catch (_) {
      return CatalogResponse();
    }
  }
}
