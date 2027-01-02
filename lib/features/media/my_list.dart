// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../core/di/injection.dart' show getIt;
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/utils/media_type.dart';
import '../../core/utils/perf_log.dart';
import 'data/media_repository.dart';

/// Marks a card that is a playlist of the user's own, not a title.
const kPlaylistPrefix = 'pileus-playlist:';

/// "La mia lista" — titles the active profile saved to watch later, kept on
/// mycelium (GetMyList/SetMyListItem) so the list follows the profile across
/// devices. One app-wide instance; every screen reads it and rebuilds on
/// [notifyListeners].
///
/// Changes are optimistic: the UI flips at once and rolls back if the
/// server refuses. A server without the RPCs (UNIMPLEMENTED) turns the
/// feature off ([supported]) until the next server change.
class MyList extends ChangeNotifier {
  MyList._();
  static final instance = MyList._();

  List<MyListItem> _items = const [];
  // The profile _items belong to — a list never shows on another profile.
  String? _owner;
  bool _supported = true;
  // The last load attempt failed (server unreachable, timeout…): an empty
  // [items] then means "not loaded", not "nothing saved" — the screens offer
  // a retry instead of a definitive empty list.
  bool _failed = false;
  Future<void>? _loading;

  /// Goes up when the server has taken a series in or out: what it works out
  /// from the list (the calendar's followed series) can be asked again.
  final seriesSaved = ValueNotifier<int>(0);
  // Local changes a GetMyList answer may not have seen yet: replayed on top of
  // it, so neither the change nor the rest of the list is lost. One stays here
  // until the server has answered it and no load is in flight.
  final List<_Change> _changes = [];
  int _loads = 0;

  bool get supported => _supported;

  /// Whether the last load failed, so an empty [items] is not "nothing saved".
  bool get failed => _failed;

  static String? get _profile {
    try {
      final pid = getIt<AuthInterceptor>().profileId ?? '';
      return pid.isEmpty ? null : pid;
    } catch (_) {
      return null;
    }
  }

  bool get _current => _owner != null && _owner == _profile;

  List<MyListItem> get items => [
        for (final i in _stored)
          if (!i.mediaId.startsWith(kPlaylistPrefix)) i
      ];

  /// Playlists the first builds with music kept here: no titles of a plugin,
  /// waiting to be moved (audio/audio_playlists.dart).
  List<MyListItem> get playlistEntries => [
        for (final i in _stored)
          if (i.mediaId.startsWith(kPlaylistPrefix)) i
      ];

  List<MyListItem> get _stored => _current ? _items : const [];

  List<MyListItem> forPlugin(String pluginId) => [
        for (final i in items)
          if (i.pluginId == pluginId) i
      ];

  bool contains(String pluginId, String mediaId) =>
      _stored.any((i) => i.pluginId == pluginId && i.mediaId == mediaId);

  /// Reloads the list for the active profile. Concurrent calls share one
  /// request.
  /// Keyed by profile: a load still in flight for the profile just left
  /// must not stand in for the new one's (it discards its own answer, so
  /// the new profile would show no list until the next refresh).
  Future<void> refresh() {
    final profile = _profile;
    if (_loading != null && _loadingFor == profile) return _loading!;
    _loadingFor = profile;
    late final Future<void> f;
    f = _load().whenComplete(() {
      if (identical(_loading, f)) _loading = null;
    });
    return _loading = f;
  }

  String? _loadingFor;

  Future<void> _load() async {
    final profile = _profile;
    _loads++;
    try {
      final list = await getIt<MediaRepository>().getMyList();
      if (profile != _profile) return; // switched meanwhile
      _items = _withChanges(list, profile);
      _owner = profile;
      _supported = true;
      _failed = false;
    } on GrpcError catch (e) {
      if (profile != _profile) return; // switched meanwhile
      if (e.code == StatusCode.unimplemented) {
        _supported = false;
        _items = const [];
        _owner = profile;
      } else {
        _failed = true;
        perf('mylist: load failed: $e');
      }
    } catch (e) {
      if (profile != _profile) return; // switched meanwhile
      _failed = true;
      perf('mylist: load failed: $e');
    } finally {
      _loads--;
      _dropSettled();
    }
    notifyListeners();
  }

  List<MyListItem> _withChanges(List<MyListItem> list, String? profile) {
    var out = list;
    for (final c in _changes) {
      if (c.profile != profile) continue;
      final there = out.any(c.isFor);
      if (c.add && !there) out = [c.item, ...out];
      if (!c.add && there) out = [...out.where((i) => !c.isFor(i))];
    }
    return out;
  }

  void _dropSettled() {
    if (_loads == 0) _changes.removeWhere((c) => c.settled);
  }

  // ── changes ───────────────────────────────────────────────────────────────

  /// Adds [item] if it isn't in the list, removes it otherwise. Returns the
  /// new state (true = in the list), or null when the server refused and
  /// the change was rolled back.
  Future<bool?> toggle(MyListItem item) async {
    final profile = _profile;
    if (profile == null) return null;
    if (!_current) {
      _items = const [];
      _owner = profile;
    }
    final at = _items.indexWhere(
        (i) => i.pluginId == item.pluginId && i.mediaId == item.mediaId);
    final add = at < 0;
    final change = _Change(profile, item, add);
    _changes.add(change);
    _items = add
        ? [item, ..._items]
        : [
            for (final i in _items)
              if (!(i.pluginId == item.pluginId && i.mediaId == item.mediaId)) i
          ];
    notifyListeners();
    try {
      await getIt<MediaRepository>().setInMyList(item, inList: add);
      change.settled = true;
      _dropSettled();
      if (item.mediaType == 'series') seriesSaved.value++;
      return add;
    } catch (e) {
      _changes.remove(change);
      perf('mylist: ${add ? 'add' : 'remove'} failed: $e');
      if (e is GrpcError && e.code == StatusCode.unimplemented) {
        _supported = false;
      }
      if (_owner == profile) {
        // Undo this toggle only: another toggle may have landed and been
        // accepted by the server since, and restoring a whole snapshot
        // would drop it from the UI while it stays on the server.
        _items = add
            ? [
                for (final i in _items)
                  if (!(i.pluginId == item.pluginId &&
                      i.mediaId == item.mediaId))
                    i
              ]
            : [
                ..._items.take(at.clamp(0, _items.length)),
                item,
                ..._items.skip(at.clamp(0, _items.length)),
              ];
        notifyListeners();
      }
      return null;
    }
  }

  /// The card for a catalog item (home card, search result, details page),
  /// with everything it carries in `extra` — what a home shows for a focused
  /// card (plot, genres…) and what tells an anime from a series. The named
  /// arguments are what only a details page knows.
  static MyListItem itemFrom(
    String pluginId,
    CatalogItem item, {
    String mediaType = '',
    String plot = '',
    List<String> genres = const [],
    String fanartUrl = '',
    String logoUrl = '',
    LogoMeta? logoMeta,
  }) {
    final extra = Map<String, String>.of(item.extra);
    if (plot.isNotEmpty) extra['plot'] = plot;
    if (genres.isNotEmpty) extra['genres'] = genres.join(', ');
    // An album or a podcast opens a list, not a page: MyListItem has no
    // field for it.
    if (item.isDir && isAudioMediaType(item.mediaType)) extra['is_dir'] = '1';
    return MyListItem(
      pluginId: pluginId,
      mediaId: item.id,
      title: item.title,
      posterUrl: item.posterUrl,
      mediaType: mediaType.isNotEmpty ? mediaType : item.mediaType,
      year: item.year,
      rating: item.rating,
      fanartUrl: fanartUrl.isNotEmpty ? fanartUrl : extra['fanart_url'] ?? '',
      logoUrl: logoUrl.isNotEmpty ? logoUrl : item.logoUrl,
      logoMeta: logoMeta ??
          (item.hasLogoMeta() && (logoUrl.isEmpty || logoUrl == item.logoUrl)
              ? item.logoMeta
              : null),
      extra: extra.entries,
    );
  }

  /// [itemFrom] with the typed metadata of a GetDetails answer.
  static MyListItem itemFromDetails(
    String pluginId,
    CatalogItem item,
    DetailsResponse? d, {
    String mediaType = '',
  }) {
    final series = d != null && d.hasSeries() ? d.series : null;
    final movie = d != null && d.hasMovie() ? d.movie : null;
    final entry = itemFrom(
      pluginId,
      item,
      mediaType: mediaType,
      plot: series?.plot ?? movie?.plot ?? '',
      genres: series?.genres ?? movie?.genres ?? const [],
      fanartUrl: series?.fanartUrl ?? movie?.fanartUrl ?? '',
      logoUrl: series?.logoUrl ?? movie?.logoUrl ?? '',
      logoMeta: series?.hasLogoMeta() == true
          ? series!.logoMeta
          : movie?.hasLogoMeta() == true
              ? movie!.logoMeta
              : null,
    );
    if (entry.year == 0) entry.year = series?.year ?? movie?.year ?? 0;
    return entry;
  }

  /// The catalog card for a saved title — what the "La mia lista" page opens.
  static CatalogItem toCatalogItem(MyListItem i) => CatalogItem(
        id: i.mediaId,
        title: i.title,
        posterUrl: i.posterUrl,
        mediaType: i.mediaType,
        year: i.year,
        rating: i.rating,
        logoUrl: i.logoUrl,
        logoMeta: i.hasLogoMeta() ? i.logoMeta : null,
        isDir: i.mediaType == 'series' || i.extra['is_dir'] == '1',
        badge: i.badge,
        extra: i.extra.entries,
      )..extra.addAll({
          if (i.fanartUrl.isNotEmpty) 'fanart_url': i.fanartUrl,
        });

  @visibleForTesting
  void resetForTest() {
    _items = const [];
    _owner = null;
    _supported = true;
    _failed = false;
    _loading = null;
    _loadingFor = null;
    _changes.clear();
  }
}

/// A toggle made on this device, see [MyList._changes].
class _Change {
  final String profile;
  final MyListItem item;
  final bool add;
  bool settled = false; // the server took it
  _Change(this.profile, this.item, this.add);

  bool isFor(MyListItem i) =>
      i.pluginId == item.pluginId && i.mediaId == item.mediaId;
}

/// Toggles [item] and says what happened — the one confirmation every
/// "La mia lista" button/menu entry shows.
Future<void> toggleMyListWithFeedback(
    ScaffoldMessengerState messenger, MyListItem item) async {
  final added = await MyList.instance.toggle(item);
  messenger.showSnackBar(SnackBar(
    content: Text(switch (added) {
      true => 'Aggiunto a La mia lista',
      false => 'Rimosso da La mia lista',
      null => 'Non è stato possibile aggiornare La mia lista',
    }),
  ));
}
