// "Cambia server" (rebuildGrpcClients) drop la cache degli episodi del player
// perché «those ids belong to the server we're leaving», ma non toccava
// EpisodeNumberings._byKey — mappa con la stessa forma di chiave
// `pluginId\0seriesId`, senza host. Due installazioni mycelium riusano gli
// stessi id di plugin/serie: una serie numerata in ABSOLUTE dal server
// vecchio resta ABSOLUTE anche sul nuovo, e l'overlay del player e le opzioni
// di download mostrano «Ep. 3» dove il nuovo server dice «S1 · E3», per tutta
// la sessione (episode_poster.dart isAbsoluteEpisode, player_info.dart,
// download_options_cubit.dart). Un server che non riporta il campo
// (mycelium < 2.0.8, UNSPECIFIED non sovrascrive mai) non si corregge da solo.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt, rebuildGrpcClients;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/episode_numbering.dart';
import 'package:pileus/features/player/playback_episode_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerLazySingleton<SharedPreferences>(() => prefs);
    getIt.registerLazySingleton<AuthInterceptor>(() => AuthInterceptor());
    EpisodeNumberings.clear();
    playbackEpisodeCache.clear();
  });

  tearDown(() async {
    EpisodeNumberings.clear();
    playbackEpisodeCache.clear();
    await getIt.reset();
  });

  // Control arm: the reset that already exists, so the test proves the switch
  // ran and that per-server data is dropped — not that rebuildGrpcClients was
  // a no-op.
  test('the episode lists of the server left are dropped', () async {
    playbackEpisodeCache['stremio seriesA'] = [];
    await rebuildGrpcClients('10.11.12.13');
    expect(playbackEpisodeCache, isEmpty);
  });

  test('the episode numbering of the server left is dropped', () async {
    EpisodeNumberings.note(
        'stremio', 'seriesA', EpisodeNumbering.EPISODE_NUMBERING_ABSOLUTE);
    expect(EpisodeNumberings.of('stremio', 'seriesA'),
        EpisodeNumbering.EPISODE_NUMBERING_ABSOLUTE);

    await rebuildGrpcClients('10.11.12.13');

    expect(EpisodeNumberings.of('stremio', 'seriesA'),
        EpisodeNumbering.EPISODE_NUMBERING_UNSPECIFIED,
        reason: 'the numbering belongs to the server we left; the new one '
            'must answer for the same plugin+series ids');
  });
}
