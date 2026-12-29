import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/utils/media_type.dart';
import '../media/data/continue_watching_item.dart';

/// Something played by ear: a song or a podcast episode. Built from any card
/// the server sends (catalog, search, album, episode list) — the plugins put
/// what [CatalogItem] has no field for in `extra` (artist, duration in
/// seconds, air_date, show_title, radio_id).
class AudioTrack {
  final String pluginId;
  final String id;
  final String title;

  /// The artist of a song, the show of a podcast episode.
  final String subtitle;
  final String cover;
  final String mediaType;
  final Duration duration;

  /// Podcast: the show it belongs to, its date (ISO) and its notes.
  final String showId;
  final String airDate;
  final String notes;

  /// A directory of similar songs, to go on with after this one.
  final String radioId;

  /// Where "Vai all'artista" / "Vai all'album" lead, and its public page.
  final String artistId;
  final String albumId;
  final String album;
  final String shareUrl;

  const AudioTrack({
    required this.pluginId,
    required this.id,
    required this.title,
    this.subtitle = '',
    this.cover = '',
    this.mediaType = 'music',
    this.duration = Duration.zero,
    this.showId = '',
    this.airDate = '',
    this.notes = '',
    this.radioId = '',
    this.artistId = '',
    this.albumId = '',
    this.album = '',
    this.shareUrl = '',
  });

  bool get isPodcast => mediaKindOf(mediaType) == MediaKind.podcast;

  /// The album, where it says more than the title: a single is named after
  /// its only song.
  String get albumShown =>
      isPodcast || album.toLowerCase() == title.toLowerCase() ? '' : album;

  /// The same song with the album [other] knows.
  AudioTrack withAlbumOf(AudioTrack other) => AudioTrack(
        pluginId: pluginId,
        id: id,
        title: title,
        subtitle: subtitle,
        cover: cover,
        mediaType: mediaType,
        duration: duration,
        showId: showId,
        airDate: airDate,
        notes: notes,
        radioId: radioId,
        artistId: artistId.isEmpty ? other.artistId : artistId,
        albumId: other.albumId,
        album: other.album,
        shareUrl: shareUrl,
      );

  /// [show]: the page the episode was listed on, for a plugin that doesn't
  /// repeat its name and cover on every episode.
  factory AudioTrack.fromItem(String pluginId, CatalogItem item,
      {CatalogItem? show}) {
    final x = item.extra;
    final podcast = mediaKindOf(item.mediaType) == MediaKind.podcast;
    final subtitle = podcast
        ? _first([x['show_title'], show?.title, x['author']])
        : _first([x['artist'], show?.extra['artist'], x['plot']]);
    return AudioTrack(
      pluginId: pluginId,
      id: item.id,
      title: item.title,
      subtitle: subtitle,
      cover: _first([item.posterUrl, show?.posterUrl]),
      mediaType: item.mediaType,
      duration: Duration(seconds: int.tryParse(x['duration'] ?? '') ?? 0),
      showId: podcast ? _first([item.showId, item.parentId, show?.id]) : '',
      airDate: x['air_date'] ?? '',
      notes: podcast ? x['plot'] ?? '' : '',
      radioId: x['radio_id'] ?? '',
      artistId: x['artist_id'] ?? '',
      albumId: x['album_id'] ?? '',
      album: x['album'] ?? '',
      shareUrl: x['share_url'] ?? '',
    );
  }

  factory AudioTrack.fromContinue(ContinueWatchingItem i) => AudioTrack(
        pluginId: i.providerID,
        id: i.playableID,
        title: i.title,
        subtitle: i.showTitle,
        cover: i.poster,
        mediaType: 'podcast',
        duration: Duration(seconds: i.totalTime.round()),
        showId: i.parentID,
        notes: i.plot,
      );

  /// Back to a card: the favourites list and the info page want one.
  CatalogItem toItem() => CatalogItem(
        id: id,
        title: title,
        posterUrl: cover,
        mediaType: mediaType,
        showId: showId,
        extra: {
          if (subtitle.isNotEmpty)
            isPodcast ? 'show_title' : 'artist': subtitle,
          if (duration > Duration.zero) 'duration': '${duration.inSeconds}',
          if (airDate.isNotEmpty) 'air_date': airDate,
          if (notes.isNotEmpty) 'plot': notes,
          if (radioId.isNotEmpty) 'radio_id': radioId,
          if (artistId.isNotEmpty) 'artist_id': artistId,
          if (albumId.isNotEmpty) 'album_id': albumId,
          if (album.isNotEmpty) 'album': album,
          if (shareUrl.isNotEmpty) 'share_url': shareUrl,
        }.entries,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'cover': cover,
        'type': mediaType,
        'duration': duration.inSeconds,
        if (showId.isNotEmpty) 'show': showId,
        if (airDate.isNotEmpty) 'date': airDate,
        if (notes.isNotEmpty) 'plot': notes,
        if (radioId.isNotEmpty) 'radio': radioId,
        if (artistId.isNotEmpty) 'artist': artistId,
        if (albumId.isNotEmpty) 'albumId': albumId,
        if (album.isNotEmpty) 'album': album,
        if (shareUrl.isNotEmpty) 'share': shareUrl,
      };

  static AudioTrack? fromJson(String pluginId, Object? j) {
    if (j is! Map || j['id'] is! String || j['title'] is! String) return null;
    String s(String k) => j[k] is String ? j[k] as String : '';
    return AudioTrack(
      pluginId: pluginId,
      id: s('id'),
      title: s('title'),
      subtitle: s('subtitle'),
      cover: s('cover'),
      mediaType: s('type').isEmpty ? 'music' : s('type'),
      duration:
          Duration(seconds: j['duration'] is int ? j['duration'] as int : 0),
      showId: s('show'),
      airDate: s('date'),
      notes: s('plot'),
      radioId: s('radio'),
      artistId: s('artist'),
      albumId: s('albumId'),
      album: s('album'),
      shareUrl: s('share'),
    );
  }

  static String _first(List<String?> values) =>
      values.firstWhere((v) => v != null && v.isNotEmpty, orElse: () => '')!;
}

/// "artist", "album", "playlist", "genre" or "song", as the plugin says it.
String audioKindOf(CatalogItem i) => i.extra['kind'] ?? '';
bool isArtistItem(CatalogItem i) => i.isDir && audioKindOf(i) == 'artist';

/// What a cover is, in a word: "Brano", "Album"… '' where the title says it
/// ("Brani che ti piacciono", a genre).
String audioKindLabel(CatalogItem i) => !isAudioMediaType(i.mediaType)
    ? ''
    : i.mediaType == 'podcast'
        ? i.isDir
            ? 'Podcast'
            : 'Episodio'
        : !i.isDir
            ? 'Brano'
            : switch (audioKindOf(i)) {
                'album' => 'Album',
                'artist' => 'Artista',
                'playlist' || 'own_playlist' => 'Playlist',
                _ => '',
              };

/// Things of several kinds together: only there each says which it is.
bool mixedAudioKinds(Iterable<CatalogItem> items) =>
    {for (final i in items) audioKindLabel(i)}.difference({''}).length > 1;

// A plugin may say it already, in a word of its own: "Singolo • 2024".
final _saysKind = RegExp(
    r'^(Album|Singolo|EP|Raccolta|Playlist|Artista|Podcast)(?=\s*[•·]|$)');

/// The line under a cover: who made it, and what it is with [kind].
String audioCaption(CatalogItem i, {bool kind = false}) {
  if (isArtistItem(i)) return 'Artista';
  final by =
      i.isDir ? i.extra['plot'] ?? '' : AudioTrack.fromItem('', i).subtitle;
  if (!kind) return by;
  if (i.isDir && _saysKind.hasMatch(by)) return by.replaceAll(' • ', ' · ');
  return [audioKindLabel(i), by].where((s) => s.isNotEmpty).join(' · ');
}

/// The playable entries of a list, in order: albums and shows are left out.
List<AudioTrack> tracksOf(String pluginId, Iterable<CatalogItem> items,
        {CatalogItem? show}) =>
    [
      for (final i in items)
        if (!i.isDir && isAudioMediaType(i.mediaType))
          AudioTrack.fromItem(pluginId, i, show: show)
    ];

/// "4:06", "1:02:05".
String formatTrackTime(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  final mm = (s ~/ 60) % 60, ss = (s % 60).toString().padLeft(2, '0');
  return s >= 3600
      ? '${s ~/ 3600}:${mm.toString().padLeft(2, '0')}:$ss'
      : '$mm:$ss';
}

const _months = [
  'gen', 'feb', 'mar', 'apr', 'mag', 'giu', //
  'lug', 'ago', 'set', 'ott', 'nov', 'dic'
];

/// "23 dic" this year, "23 dic 2024" otherwise; '' for no usable date.
String formatEpisodeDate(String iso, {DateTime? now}) {
  final d = DateTime.tryParse(iso);
  if (d == null) return '';
  final day = '${d.day} ${_months[d.month - 1]}';
  return d.year == (now ?? DateTime.now()).year ? day : '$day ${d.year}';
}

/// "1 h 47 min", "28 min".
String formatEpisodeLength(Duration d) {
  if (d <= Duration.zero) return '';
  final m = (d.inSeconds / 60).ceil();
  if (m < 60) return '$m min';
  return m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min';
}
