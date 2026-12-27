// Regression test: a song sent to a TV ("Guarda su TV", "Sposta sulla TV")
// arrived without its media type. RemotePlay (proto/media.proto) has no
// field for it, so remotePlayExtra rebuilt the /player `extra` without one:
// on the TV PlaybackArgs.isAudio stayed false, the track opened on the black
// video surface instead of the album artwork (the same regression
// audio_launch_media_type_fix_test.dart guards on the phone's own launches)
// and keepsProgress stayed true, so the TV wrote a Continue Watching row for
// a song — which the phone never does.
//
// The phone's extra does carry the type (audio_actions.dart playAudio,
// mobile_item_sheet.dart), and the same fallback a Continue Watching resume
// uses (continue_watching_launch.dart) is what the TV side can rebuild it
// from: what the plugin is for (remembered when the plugin list is fetched,
// media_repository.dart _orderPlugins).
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show RemotePlay;
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/features/player/models/playback_args.dart';
import 'package:pileus/features/remote/remote_cast.dart';
import 'package:pileus/features/remote/remote_receiver.dart'
    show remotePlayExtra;

/// The args the TV's player builds for a cast launch, exactly as
/// main.dart's RemoteReceiver.instance.play does (extra = remotePlayExtra,
/// pluginId/mediaId from the route it pushes).
PlaybackArgs tvArgs(RemotePlay play,
        {required String pluginId, required String mediaId}) =>
    PlaybackArgs.fromExtra(remotePlayExtra(play),
        pluginId: pluginId, mediaId: mediaId);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(PluginKinds.resetForTest);

  test('a song cast to the TV stays audio', () {
    PluginKinds.note('music-plugin', 'music');
    // What the phone holds: the type is there, and the phone opens it as
    // audio (the launch never reaches the TV's player).
    const phoneExtra = {'mediaType': 'music', 'artist': 'Autore'};
    expect(
        PlaybackArgs.fromExtra(phoneExtra,
            pluginId: 'music-plugin', mediaId: 'track-1').isAudio,
        isTrue);

    final play = RemoteCast.playFor('music-plugin', 'track-1', phoneExtra);
    expect(remotePlayExtra(play)['mediaType'], 'music');
    final args = tvArgs(play,
        pluginId: 'music-plugin', mediaId: 'track-1');
    expect(args.isAudio, isTrue); // artwork, not the black video surface
    expect(args.isMusic, isTrue);
    expect(args.keepsProgress, isFalse); // no Continue Watching row
  });

  test('"Sposta sulla TV" from the phone\'s player keeps the type', () {
    PluginKinds.note('music-plugin', 'music');
    const playing = PlaybackArgs(
      isAudio: true,
      isMusic: true,
      isLive: false,
      epPluginId: 'music-plugin',
      livePluginId: '',
      liveMediaId: '',
      title: 'Brano',
      poster: 'https://example.test/cover.jpg',
    );
    final play = RemoteCast.playFromArgs(playing, 'stream-1', 42);
    final args =
        tvArgs(play, pluginId: 'music-plugin', mediaId: 'stream-1');
    expect(args.isAudio, isTrue);
    expect(args.isMusic, isTrue);
    expect(args.keepsProgress, isFalse);
    // What it was playing, from where it stopped.
    expect(args.title, 'Brano');
    expect(args.poster, 'https://example.test/cover.jpg');
  });

  test('a podcast episode stays audio and still keeps progress', () {
    PluginKinds.note('pod-plugin', 'podcast');
    final play = RemoteCast.playFor(
        'pod-plugin', 'ep-1', const {'mediaType': 'podcast'});
    expect(remotePlayExtra(play)['mediaType'], 'podcast');
    final args = tvArgs(play, pluginId: 'pod-plugin', mediaId: 'ep-1');
    expect(args.isAudio, isTrue);
    expect(args.isMusic, isFalse);
    expect(args.keepsProgress, isTrue);
  });

  test('a film from a video plugin gains no media type', () {
    final play = RemoteCast.playFor(
        'film-plugin', 'movie-1', const {'mediaType': 'movie'});
    expect(remotePlayExtra(play).containsKey('mediaType'), isFalse);
    final args = tvArgs(play, pluginId: 'film-plugin', mediaId: 'movie-1');
    expect(args.isAudio, isFalse);
    expect(args.keepsProgress, isTrue);
  });
}
