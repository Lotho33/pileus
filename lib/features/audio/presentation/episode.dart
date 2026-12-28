import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/di/injection.dart';
import '../../../core/theme/app_theme.dart';
import '../../media/data/media_repository.dart';
import '../../media/my_list.dart';
import '../audio_controller.dart';
import '../audio_history.dart';
import '../audio_track.dart';
import 'audio_actions.dart';
import 'audio_motion.dart';
import 'cover_art.dart';
import 'mini_player.dart';
import 'now_playing_screen.dart' show FavouriteButton;
import 'track_tile.dart';

/// "23 dic · Restano 12 min".
String episodeFacts(AudioTrack t, EpisodeProgress? p) {
  final left = p == null || p.done ? Duration.zero : p.duration - p.position;
  return [
    formatEpisodeDate(t.airDate),
    if (p?.done ?? false)
      'Ascoltato'
    else if (left > Duration.zero)
      'Restano ${formatEpisodeLength(left)}'
    else
      formatEpisodeLength(t.duration),
  ].where((s) => s.isNotEmpty).join(' · ');
}

bool _isPlaying(AudioTrack t) {
  final now = AudioController.instance.track;
  return now?.id == t.id && now?.pluginId == t.pluginId;
}

/// Play for one episode: pause while it is the one playing.
class EpisodePlayButton extends StatelessWidget {
  final AudioTrack track;
  final double size;
  const EpisodePlayButton(this.track, {super.key, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final here = _isPlaying(track), on = here && c.playing;
        return SizedBox.square(
          dimension: size,
          child: IconButton(
            onPressed: () => here ? c.toggle() : playAudio(context, [track]),
            tooltip: on ? 'Pausa' : 'Riproduci',
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(backgroundColor: AppTheme.textHigh),
            icon: PopIcon(on ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: AppTheme.bg, size: size * .68),
          ),
        );
      },
    );
  }
}

/// An episode in a list: what it is about, how much is left, play. A tap
/// opens its page, a swipe queues it.
class EpisodeTile extends StatelessWidget {
  final AudioTrack track;
  final EpisodeProgress? progress;

  /// With cover and show name, where several shows are mixed.
  final bool showCover;
  const EpisodeTile(
      {super.key, required this.track, this.progress, this.showCover = false});

  @override
  Widget build(BuildContext context) {
    final t = track, p = progress;
    final messenger = ScaffoldMessenger.of(context);
    return SwipeToQueue(
      track: t,
      child: InkWell(
        onTap: () => pushAudioPage(context, EpisodeScreen(t)),
        onLongPress: () => showTrackSheet(context, t),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              if (showCover) ...[
                AudioCover(t.cover, size: 52, radius: 6, podcast: true),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ValueListenableBuilder(
                        valueListenable: AudioController.instance.nowPlaying,
                        builder: (_, __, ___) => Text(t.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: _isPlaying(t)
                                    ? AppTheme.primary
                                    : p?.done ?? false
                                        ? AppTheme.textMid
                                        : AppTheme.textHigh,
                                fontSize: 15,
                                height: 1.25,
                                fontWeight: FontWeight.w700)),
                      ),
                      if (showCover && t.subtitle.isNotEmpty)
                        Text(t.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: AppTheme.textMid, fontSize: 12.5)),
                    ]),
              ),
              const SizedBox(width: 12),
            ]),
            if (t.notes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 6, 12, 0),
                child: Text(t.notes,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppTheme.textMid, fontSize: 13, height: 1.35)),
              ),
            Row(children: [
              EpisodePlayButton(t, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        DownloadMark(t),
                        Flexible(
                          child: Text(episodeFacts(t, p),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: AppTheme.textLow, fontSize: 12.5)),
                        ),
                      ]),
                      if (p != null && !p.done)
                        Padding(
                          padding: const EdgeInsets.only(top: 5, right: 8),
                          child: LinearProgressIndicator(
                              value: p.fraction,
                              minHeight: 3,
                              borderRadius: BorderRadius.circular(2),
                              backgroundColor: AppTheme.surface2,
                              color: AppTheme.primary),
                        ),
                    ]),
              ),
              IconButton(
                onPressed: () => queueTracks(messenger, [t]),
                tooltip: 'Aggiungi alla coda',
                icon: const Icon(Icons.playlist_add_rounded,
                    color: AppTheme.textMid, size: 24),
              ),
              IconButton(
                onPressed: () => showTrackSheet(context, t),
                tooltip: 'Altro',
                icon: const Icon(Icons.more_vert_rounded,
                    color: AppTheme.textMid, size: 20),
              ),
            ]),
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: Divider(height: 1, color: AppTheme.border),
            ),
          ]),
        ),
      ),
    );
  }
}

/// One episode: cover, show, play, and the whole of its notes.
class EpisodeScreen extends StatefulWidget {
  final AudioTrack track;
  const EpisodeScreen(this.track, {super.key});

  @override
  State<EpisodeScreen> createState() => _EpisodeScreenState();
}

class _EpisodeScreenState extends State<EpisodeScreen> {
  // Lists may shorten the notes, and "continue" rows have none.
  String _notes = '';

  @override
  void initState() {
    super.initState();
    getIt<MediaRepository>()
        .getDetails(widget.track.pluginId, widget.track.id)
        .then((d) {
      if (mounted) setState(() => _notes = d.item.extra['plot'] ?? '');
    }, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.track, c = AudioController.instance;
    final notes = _notes.length > t.notes.length ? _notes : t.notes;
    return WithMiniPlayer(
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        body: CoverTint(
          url: t.cover,
          builder: (context, tint, child) => DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, .45],
                colors: [Color.lerp(tint, AppTheme.bg, .25)!, AppTheme.bg],
              ),
            ),
            child: child,
          ),
          child: CustomScrollView(slivers: [
            const SliverAppBar(
                backgroundColor: Colors.transparent,
                surfaceTintColor: Colors.transparent,
                foregroundColor: AppTheme.textHigh),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
              sliver: SliverToBoxAdapter(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        FullCover(t.cover, size: 96, podcast: true),
                        const SizedBox(width: 14),
                        Expanded(
                          child: InkWell(
                            onTap: t.showId.isEmpty
                                ? null
                                : () => openAudioItem(
                                    context, t.pluginId, showItem(t)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: Row(children: [
                                Flexible(
                                  child: Text(t.subtitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          color: AppTheme.textHigh,
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700)),
                                ),
                                if (t.showId.isNotEmpty)
                                  const Icon(Icons.chevron_right_rounded,
                                      color: AppTheme.textMid),
                              ]),
                            ),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 18),
                      Text(t.title,
                          style: const TextStyle(
                              color: AppTheme.textHigh,
                              fontSize: 23,
                              height: 1.2,
                              fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      ListenableBuilder(
                        listenable: Listenable.merge([c, AudioHistory.changes]),
                        builder: (context, _) {
                          final p = AudioHistory.positions(t.pluginId)[t.id];
                          return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(episodeFacts(t, p),
                                    style: const TextStyle(
                                        color: AppTheme.textMid, fontSize: 13)),
                                if (p != null && !p.done)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 10),
                                    child: LinearProgressIndicator(
                                        value: p.fraction,
                                        minHeight: 3,
                                        borderRadius: BorderRadius.circular(2),
                                        backgroundColor: AppTheme.surface2,
                                        color: AppTheme.primary),
                                  ),
                              ]);
                        },
                      ),
                      const SizedBox(height: 12),
                      Row(children: [
                        EpisodePlayButton(t, size: 54),
                        const SizedBox(width: 10),
                        if (MyList.instance.supported)
                          FavouriteButton(track: t, size: 25),
                        IconButton(
                          onPressed: () =>
                              queueTracks(ScaffoldMessenger.of(context), [t]),
                          tooltip: 'Aggiungi alla coda',
                          icon: const Icon(Icons.playlist_add_rounded,
                              color: AppTheme.textHigh, size: 28),
                        ),
                        IconButton(
                          onPressed: () => showTrackSheet(context, t),
                          tooltip: 'Altro',
                          icon: const Icon(Icons.more_vert_rounded,
                              color: AppTheme.textHigh),
                        ),
                      ]),
                      if (notes.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        EpisodeNotes(track: t, notes: notes),
                      ],
                    ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

final _time = RegExp(r'(?<![\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])');

/// The chapters written in an episode's notes ("12:40 Le notizie"), as where
/// each time stands in the text. One time alone, or times out of order, are
/// more likely the hour something happens: none then.
List<(Match, Duration)> chaptersIn(String notes, Duration length) {
  final out = <(Match, Duration)>[];
  for (final m in _time.allMatches(notes)) {
    final at = Duration(
        hours: int.parse(m[1] ?? '0'),
        minutes: int.parse(m[2]!),
        seconds: int.parse(m[3]!));
    if (out.isNotEmpty && at <= out.last.$2) return const [];
    if (length > Duration.zero && at >= length) return const [];
    out.add((m, at));
  }
  return out.length < 2 ? const [] : out;
}

/// The notes, with their chapters to tap.
class EpisodeNotes extends StatefulWidget {
  final AudioTrack track;
  final String notes;
  const EpisodeNotes({super.key, required this.track, required this.notes});

  @override
  State<EpisodeNotes> createState() => _EpisodeNotesState();
}

class _EpisodeNotesState extends State<EpisodeNotes> {
  final _taps = <TapGestureRecognizer>[];
  List<InlineSpan> _spans = const [];

  @override
  void initState() {
    super.initState();
    _build();
  }

  @override
  void didUpdateWidget(EpisodeNotes old) {
    super.didUpdateWidget(old);
    if (old.notes != widget.notes) _build();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  void _drop() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  void _goTo(Duration at) {
    final c = AudioController.instance;
    if (_isPlaying(widget.track)) {
      c.seek(at);
      c.resume();
    } else {
      playAudio(context, [widget.track], from: at);
    }
  }

  void _build() {
    _drop();
    final text = widget.notes;
    var end = 0;
    _spans = [
      for (final (m, at) in chaptersIn(text, widget.track.duration)) ...[
        TextSpan(text: text.substring(end, m.start)),
        TextSpan(
            text: text.substring(m.start, end = m.end),
            style: const TextStyle(
                color: AppTheme.primary, fontWeight: FontWeight.w700),
            recognizer: (_taps
                  ..add(TapGestureRecognizer()..onTap = () => _goTo(at)))
                .last),
      ],
      TextSpan(text: text.substring(end)),
    ];
  }

  @override
  Widget build(BuildContext context) => Text.rich(
        TextSpan(children: _spans),
        style: const TextStyle(
            color: AppTheme.textMid, fontSize: 14.5, height: 1.5),
      );
}
