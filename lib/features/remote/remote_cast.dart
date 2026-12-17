// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/theme/app_theme.dart';
import '../player/episode_poster.dart' show numberForEpisode;
import '../player/models/playback_args.dart';
import 'remote_access.dart';

// "Guarda su TV" on a phone (mobile app and PWA): a TV chosen as where to
// play. While one is set, every /player launch (Guarda, Riprendi, a
// Continue Watching card…) goes to the TV as a RemotePlay instead of opening
// the phone's player — the router's /player redirect (mobile_router.dart,
// web_router.dart) is the single place that does it. "Sposta sulla TV" in
// the phone's player sends the same command from where it is.

class RemoteCast {
  RemoteCast._();
  static final instance = RemoteCast._();

  /// The TV playback goes to; null = this phone.
  final target = ValueNotifier<RemoteTarget?>(null);

  /// The RemotePlay for a `/player/:pluginId/:mediaId` launch and its
  /// `extra` (the same keys PlaybackArgs.fromExtra reads).
  static RemotePlay playFor(
      String pluginId, String mediaId, Map<String, dynamic>? extra,
      {double? startAt}) {
    final e = extra ?? const {};
    String str(String k) => (e[k] as String?) ?? '';
    final live = e['isLive'] == true;
    // This episode's numbers: a resume carries them, an episode list has
    // them parallel to it (the TV finds the episode list by them).
    final idx = (e['episodeIndex'] as int?) ?? -1;
    final seasons = (e['seasonNumbers'] as List?)?.cast<int>() ?? const [];
    final episodes = (e['episodeNumbers'] as List?)?.cast<int>() ?? const [];
    final season = (e['seasonNumber'] as int?) ??
        (idx >= 0 && idx < seasons.length ? seasons[idx] : 0);
    final episode = (e['episodeNumber'] as int?) ??
        (idx >= 0 && idx < episodes.length ? episodes[idx] : 0);
    final thumbs = (e['episodeThumbs'] as List?)?.cast<String>() ?? const [];
    return RemotePlay(
      backdrop: remoteBackdrop(
        episodeThumb: idx >= 0 && idx < thumbs.length ? thumbs[idx] : '',
        backdrop: str('backdrop'),
        seriesCoverUrl: str('seriesCoverUrl'),
      ),
      seasonNumber: season,
      episodeNumber: episode,
      pluginId: live
          ? (str('livePluginId').isNotEmpty ? str('livePluginId') : pluginId)
          : pluginId,
      streamId: str('streamId').isNotEmpty ? str('streamId') : mediaId,
      sourceLabel: str('sourceLabel'),
      parentId: str('parentId'),
      title: str('title'),
      showTitle: str('showTitle'),
      poster: str('poster').isNotEmpty ? str('poster') : str('seriesPoster'),
      plot: str('plot'),
      startAt: startAt ?? ((e['seekTo'] as num?)?.toDouble() ?? 0),
      isLive: live,
      liveMediaId: str('liveMediaId'),
    );
  }

  /// "Sposta sulla TV" from a phone's player: what it plays, from [startAt].
  static RemotePlay playFromArgs(
          PlaybackArgs a, String streamId, double startAt) =>
      RemotePlay(
        backdrop: remoteBackdrop(
          episodeThumb:
              a.episodeIndex >= 0 && a.episodeIndex < a.episodeThumbs.length
                  ? a.episodeThumbs[a.episodeIndex]
                  : '',
          backdrop: a.backdrop,
          seriesCoverUrl: a.seriesCoverUrl,
        ),
        seasonNumber: numberForEpisode(a.seasonNumbers, a.episodeIndex),
        episodeNumber: numberForEpisode(a.episodeNumbers, a.episodeIndex),
        pluginId: a.isLive ? a.livePluginId : a.epPluginId,
        streamId: streamId,
        sourceLabel: a.sourceLabel,
        parentId: a.parentId,
        title: a.title ?? '',
        showTitle: a.showTitle,
        poster: a.poster.isNotEmpty ? a.poster : a.seriesPoster,
        plot: a.plot,
        startAt: a.isLive ? 0 : startAt,
        isLive: a.isLive,
        liveMediaId: a.isLive ? a.liveMediaId : '',
      );

  /// The player's "Sposta sulla TV": sends what it plays to a TV, then
  /// closes it ([exit]) and makes that TV the target, showing Telecomando.
  Future<void> moveFromPlayer(BuildContext context, RemotePlay play,
      {required VoidCallback exit}) async {
    final tv = await moveTo(context, play);
    if (tv == null || !context.mounted) return;
    final router = GoRouter.of(context);
    exit();
    target.value = tv;
    router.push('/remote');
  }

  /// A launch that stays on the phone whatever the target: a file on this
  /// device, or the phone's own "Guarda qui".
  static bool staysLocal(Map<String, dynamic>? extra) =>
      extra?['remoteLocal'] == true || (extra?['directUrl'] as String?) != null;

  /// The send a /player redirect started, for the Telecomando page it lands
  /// on to report how it went.
  Future<String?>? pending;
  String _lastKey = '';
  DateTime _lastAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// The /player route's redirect: with a TV chosen, the launch goes there
  /// (and the Telecomando page opens) instead of the phone's player.
  String? redirectPlayer(String pluginId, String mediaId, Object? extra) {
    final e = extra is Map<String, dynamic> ? extra : null;
    if (target.value == null || staysLocal(e)) return null;
    // The router may run this twice for one launch: send it once.
    final key = '$pluginId|$mediaId';
    final now = DateTime.now();
    if (key != _lastKey ||
        now.difference(_lastAt) > const Duration(seconds: 2)) {
      _lastKey = key;
      _lastAt = now;
      pending = send(playFor(pluginId, mediaId, e));
    }
    return '/remote';
  }

  /// Sends [play] to [to] (the current target by default). Null when sent,
  /// otherwise what to tell the user.
  Future<String?> send(RemotePlay play, {RemoteTarget? to}) async {
    final t = to ?? target.value;
    if (t == null) return 'Nessun TV scelto.';
    try {
      final r = await getIt<MediaGrpcClient>()
          .sendRemoteCommand(t.deviceId, RemoteCommand(play: play));
      if (r.delivered) return null;
      return switch (r.reason) {
        'not_lan' =>
          'Il telecomando funziona dalla rete di casa o da Tailscale, non dal dominio pubblico.',
        'offline' => '«${t.label}» non risponde: Pileus è aperto?',
        'not_allowed' =>
          '«${t.label}» è in uso da un altro profilo: chiedi di usarla dal Telecomando.',
        'self' => 'Questo dispositivo è il TV scelto: scegline un altro.',
        'rate_limited' => 'Troppi comandi di fila: riprova tra un attimo.',
        'empty' =>
          'Il TV non ha accettato questo titolo (dati mancanti o troppo lunghi).',
        _ => 'Non è stato possibile avviare la riproduzione sul TV'
            '${r.reason.isEmpty ? '' : ' (${r.reason})'}.',
      };
    } catch (_) {
      return 'Impossibile raggiungere il server.';
    }
  }

  /// "Sposta sulla TV": picks a TV and sends [play] there; the TV it went
  /// to, or null. The caller closes its player, then sets [target] (not
  /// before: the /player redirect would send again on a router refresh).
  Future<RemoteTarget?> moveTo(BuildContext context, RemotePlay play) async {
    List<RemoteTarget> targets;
    bool lan;
    try {
      final r = await getIt<MediaGrpcClient>().listRemoteTargets();
      targets = r.targets;
      lan = r.lan;
    } catch (_) {
      targets = const [];
      lan = true;
    }
    if (!context.mounted) return null;
    final messenger = ScaffoldMessenger.of(context);
    if (!lan || targets.isEmpty) {
      messenger.showSnackBar(SnackBar(
          content: Text(!lan
              ? 'Il telecomando funziona dalla rete di casa o da Tailscale, non dal dominio pubblico.'
              : 'Nessun TV con Pileus aperto.')));
      return null;
    }
    // TVs on another profile can't take it until they say yes (Telecomando
    // → "Chiedi di usarla"): listed, not pickable.
    final usable = targets.where((t) => remoteAccessAllowed(t.access));
    final picked = targets.length == 1 && usable.length == 1
        ? targets.first
        : await showModalBottomSheet<RemoteTarget>(
            context: context,
            backgroundColor: AppTheme.surface,
            builder: (ctx) => SafeArea(
              child: ListView(shrinkWrap: true, children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Sposta sulla TV',
                      style: TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 18,
                          fontWeight: FontWeight.w700)),
                ),
                for (final t in targets)
                  remoteAccessAllowed(t.access)
                      ? ListTile(
                          leading: const Icon(Icons.tv_rounded),
                          title: Text(t.label),
                          onTap: () => Navigator.pop(ctx, t),
                        )
                      : ListTile(
                          enabled: false,
                          leading: const Icon(Icons.lock_rounded),
                          title: Text(t.label),
                          subtitle: Text(t.state.profileName.isNotEmpty
                              ? 'In uso da ${t.state.profileName}'
                              : 'In uso da un altro profilo'),
                        ),
              ]),
            ),
          );
    if (picked == null) return null;
    final err = await send(play, to: picked);
    if (err != null) {
      messenger.showSnackBar(SnackBar(content: Text(err)));
      return null;
    }
    return picked;
  }
}
