// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/theme/app_theme.dart';
import '../../../mobile/widgets/press_scale.dart';
import '../../media/my_list.dart';
import '../audio_controller.dart';
import '../audio_track.dart';
import '../../../shared/widgets/hover_pager.dart';
import 'audio_actions.dart';
import 'audio_host.dart';
import 'audio_motion.dart';
import 'mini_player.dart';
import 'track_tile.dart';

const audioCardSize = 148.0;
double audioCardSizeOf(BuildContext context) =>
    AudioPageHost.of(context) == null ? audioCardSize : 180.0;

// Two lines of text under the cover, at whatever size the user reads.
double audioCardHeight(BuildContext context) =>
    audioCardSizeOf(context) +
    14 +
    MediaQuery.textScalerOf(context).scale(1) * 52;

class AudioSection extends StatelessWidget {
  final String title;
  final Widget child;
  final VoidCallback? onAll;
  const AudioSection(
      {super.key, required this.title, required this.child, this.onAll});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 26),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            onTap: onAll,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
              child: Row(children: [
                Expanded(
                  child: Text(title,
                      style: const TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 20,
                          height: 1.2,
                          fontWeight: FontWeight.w800)),
                ),
                if (onAll != null)
                  const Text('Mostra tutto',
                      style: TextStyle(
                          color: AppTheme.textMid,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
          child,
        ]),
      );
}

/// The cover of a list: round for an artist, a heart for the liked songs.
class ListCover extends StatelessWidget {
  final CatalogItem item;
  final double size;
  final double radius;
  const ListCover(this.item, {super.key, required this.size, this.radius = 8});

  @override
  Widget build(BuildContext context) {
    if (item.id == kLikedId) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF4B2BD6), Color(0xFFA9C7E8)]),
        ),
        child:
            Icon(Icons.favorite_rounded, color: Colors.white, size: size * .42),
      );
    }
    if (item.id == kDownloadedId) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            color: const Color(0xFF1F6B57)),
        child:
            Icon(Icons.download_rounded, color: Colors.white, size: size * .46),
      );
    }
    return AudioCover(item.posterUrl,
        size: size,
        radius: isArtistItem(item) ? size / 2 : radius,
        podcast: item.mediaType == 'podcast');
  }
}

class AudioCard extends StatelessWidget {
  final Widget cover;
  final String title, subtitle;
  final bool centered;
  final double size;
  final double? progress;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const AudioCard(
      {super.key,
      required this.cover,
      required this.title,
      required this.subtitle,
      required this.onTap,
      this.size = audioCardSize,
      this.centered = false,
      this.progress,
      this.onLongPress});

  /// The card of anything a row can hold.
  factory AudioCard.of(BuildContext context, String pluginId, CatalogItem item,
      {double size = audioCardSize,
      List<CatalogItem> among = const [],
      bool kind = false}) {
    final t = AudioTrack.fromItem(pluginId, item);
    return AudioCard(
      size: size,
      cover: ListCover(item, size: size),
      title: item.title,
      subtitle: audioCaption(item, kind: kind),
      centered: isArtistItem(item),
      onTap: () => openAudioItem(context, pluginId, item, among: among),
      onLongPress: () => item.isDir
          ? showListSheet(context, pluginId, item)
          : showTrackSheet(context, t),
    );
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        child: PressScale(
          onTap: onTap,
          onLongPress: onLongPress,
          mouse: AudioPageHost.of(context) != null,
          child: Column(
              crossAxisAlignment: centered
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                cover,
                if (progress != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        backgroundColor: AppTheme.surface2,
                        color: AppTheme.primary),
                  ),
                const SizedBox(height: 8),
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700)),
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        const TextStyle(color: AppTheme.textLow, fontSize: 12)),
              ]),
        ),
      );
}

/// Albums, playlists, artists, shows, saved songs: covers in a row.
class AudioCards extends StatelessWidget {
  final String pluginId;
  final List<CatalogItem> items;
  const AudioCards({super.key, required this.pluginId, required this.items});

  @override
  Widget build(BuildContext context) {
    final kind = mixedAudioKinds(items);
    final size = audioCardSizeOf(context);
    final height = audioCardHeight(context);
    Widget list([ScrollController? c]) => ListView.separated(
          controller: c,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (context, i) => AudioCard.of(context, pluginId, items[i],
              size: size, among: items, kind: kind),
        );
    return AudioPageHost.of(context) == null
        ? SizedBox(height: height, child: list())
        : HoverPager(height: height, pageStep: size + 14, builder: list);
  }
}

/// The same covers, over the whole page: "Mostra tutto", a genre.
class AudioGrid extends StatelessWidget {
  final String pluginId;
  final List<CatalogItem> items;
  const AudioGrid({super.key, required this.pluginId, required this.items});

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
        builder: (context, box) {
          const gap = 16.0;
          final width = box.crossAxisExtent - 32;
          final columns = (width / 190).ceil().clamp(2, 8);
          final size = (width - gap * (columns - 1)) / columns;
          final kind = mixedAudioKinds(items);
          return SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: 14,
                  mainAxisExtent: size +
                      audioCardHeight(context) -
                      audioCardSizeOf(context)),
              itemCount: items.length,
              itemBuilder: (context, i) => AudioCard.of(
                  context, pluginId, items[i],
                  kind: kind, size: size, among: items),
            ),
          );
        },
      );
}

/// A whole row, on its own page.
class AudioAllScreen extends StatelessWidget {
  final String pluginId;
  final String title;
  final List<CatalogItem> items;
  const AudioAllScreen(
      {super.key,
      required this.pluginId,
      required this.title,
      required this.items});

  @override
  Widget build(BuildContext context) => AudioPage(
        title: title,
        slivers: [
          if (items.every((i) => !i.isDir))
            TrackSliver(
                tracks: tracksOf(pluginId, items),
                numbered: true,
                onTap: (tracks, i) => playAudio(context, tracks, index: i))
          else
            AudioGrid(pluginId: pluginId, items: items),
        ],
      );
}

class TrackSliver extends StatelessWidget {
  final List<AudioTrack> tracks;
  final bool numbered;
  final void Function(List<AudioTrack> tracks, int index) onTap;
  const TrackSliver(
      {super.key,
      required this.tracks,
      required this.onTap,
      this.numbered = false});

  @override
  Widget build(BuildContext context) => SliverList.builder(
        itemCount: tracks.length,
        itemBuilder: (_, i) => TrackTile(
          track: tracks[i],
          number: numbered ? i + 1 : null,
          swipe: true,
          onTap: () => onTap(tracks, i),
          onMenu: () => showTrackSheet(context, tracks[i]),
        ),
      );
}

/// The round play button of a list; pause while that list is playing.
class BigPlayButton extends StatelessWidget {
  final List<AudioTrack> tracks;
  final CatalogItem? source;
  const BigPlayButton({super.key, required this.tracks, this.source});

  @override
  Widget build(BuildContext context) {
    final c = AudioController.instance;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final here = c.active &&
            source != null &&
            c.context == source!.title &&
            tracks.any((t) => t.id == c.track!.id);
        return SizedBox.square(
          dimension: 56,
          child: IconButton.filled(
            onPressed: tracks.isEmpty
                ? null
                : here
                    ? c.toggle
                    : () => playAudio(context, tracks, source: source),
            tooltip: here && c.playing ? 'Pausa' : 'Riproduci',
            style: IconButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white),
            iconSize: 34,
            icon: PopIcon(
                here && c.playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                color: tracks.isEmpty ? AppTheme.textLow : Colors.white,
                size: 34),
          ),
        );
      },
    );
  }
}

class ShuffleButton extends StatelessWidget {
  final List<AudioTrack> tracks;
  final CatalogItem? source;
  const ShuffleButton({super.key, required this.tracks, this.source});

  @override
  Widget build(BuildContext context) => IconButton(
        onPressed: tracks.length < 2
            ? null
            : () => playAudio(context, tracks,
                index: DateTime.now().microsecondsSinceEpoch % tracks.length,
                shuffle: true,
                source: source),
        tooltip: 'Casuale',
        iconSize: 28,
        color: AppTheme.textMid,
        disabledColor: AppTheme.textLow,
        icon: const Icon(Icons.shuffle_rounded),
      );
}

/// Heart (a list) or "Segui" (an artist, a show).
class SaveButton extends StatelessWidget {
  final String pluginId;
  final CatalogItem item;
  final bool follow;
  const SaveButton(
      {super.key,
      required this.pluginId,
      required this.item,
      this.follow = false});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          if (!MyList.instance.supported) return const SizedBox.shrink();
          final on = MyList.instance.contains(pluginId, item.id);
          void run() =>
              toggleFavourite(ScaffoldMessenger.of(context), pluginId, item);
          if (follow) {
            return OutlinedButton(
              onPressed: run,
              style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.textHigh,
                  side: BorderSide(
                      color: on ? AppTheme.textHigh : AppTheme.textLow)),
              child: Text(on ? 'Segui già' : 'Segui'),
            );
          }
          return IconButton(
            onPressed: run,
            tooltip: on ? 'Togli dalla libreria' : 'Aggiungi alla libreria',
            iconSize: 28,
            icon: PopIcon(
                on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                color: on ? AppTheme.primary : AppTheme.textMid,
                size: 28),
          );
        },
      );
}

class AudioLoading extends StatelessWidget {
  const AudioLoading({super.key});
  @override
  Widget build(BuildContext context) => const Padding(
      padding: EdgeInsets.all(40),
      child: Center(child: CircularProgressIndicator()));
}

/// Rows of songs on their way: the shape of the results they stand in for.
class AudioRowsSkeleton extends StatelessWidget {
  final int rows;
  const AudioRowsSkeleton({super.key, this.rows = 10});

  @override
  Widget build(BuildContext context) {
    Widget bar(double w, double h) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: AppTheme.surface, borderRadius: BorderRadius.circular(4)));
    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.only(top: 6),
      itemCount: rows,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
        child: Row(children: [
          bar(58, 58),
          const SizedBox(width: 13),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            bar(130 + (i * 37) % 70, 13),
            const SizedBox(height: 9),
            bar(90 + (i * 23) % 40, 11),
          ]),
        ]),
      ),
    );
  }
}

class AudioMessage extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  const AudioMessage(this.text, {super.key, this.onRetry});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(32),
        child: Column(children: [
          Text(text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppTheme.textMid, height: 1.4)),
          if (onRetry != null) ...[
            const SizedBox(height: 14),
            FilledButton(onPressed: onRetry, child: const Text('Riprova')),
          ],
        ]),
      );
}

/// A plain page of the audio part: title, content, mini player.
class AudioPage extends StatelessWidget {
  final String title;
  final List<Widget> slivers;
  final List<Widget> actions;
  const AudioPage(
      {super.key,
      required this.title,
      required this.slivers,
      this.actions = const []});

  @override
  Widget build(BuildContext context) => WithMiniPlayer(
        child: Scaffold(
          backgroundColor: AppTheme.bg,
          body: CustomScrollView(slivers: [
            SliverAppBar(
              pinned: true,
              backgroundColor: AppTheme.bg,
              surfaceTintColor: Colors.transparent,
              foregroundColor: AppTheme.textHigh,
              actions: actions,
              title: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            ...slivers,
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ]),
        ),
      );
}
