import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/cw_advance.dart';
import 'package:pileus/features/player/episode_poster.dart';
import 'package:pileus/features/player/playback_episode_list.dart';
import 'package:pileus/core/grpc/episode_numbering.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Repositorya fake: nessuna rete, nessun timer.
class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  DetailsResponse details = DetailsResponse();
  final Map<String, BrowseResponse> folders = {};
  final Map<String, StreamsResponse> streams = {};
  final List<ProgressRequest> updates = [];
  final List<String> deletes = [];

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      details;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      folders[parentId] ?? BrowseResponse();

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      streams[mediaId] ?? StreamsResponse();

  @override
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
    int seasonNumber = 0,
    int episodeNumber = 0,
    bool queueOffline = true,
    bool replay = false,
  }) async {
    updates.add(ProgressRequest(
      pluginId: pluginId,
      mediaId: mediaId,
      parentId: parentId,
      title: title,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
    ));
    return ProgressResponse();
  }

  @override
  Future<bool> deleteProgress({
    required String providerID,
    required String playableID,
    bool queueOffline = true,
  }) async {
    deletes.add(playableID);
    return true;
  }
}

EpisodeInfo _ep(String id, int s, int n, {String? title}) => EpisodeInfo(
      id: id,
      title: title ?? 'Episodio $n',
      seasonNumber: s,
      episodeNumber: n,
    );

DetailsResponse _series(List<(int, String)> seasons) => DetailsResponse(
      series: SeriesDetails(
        seasons: [
          for (final (number, dir) in seasons)
            SeasonInfo(number: number, directoryId: dir),
        ],
      ),
    );

CwAdvanceRequest _req(String current,
        {int season = 0, int episode = 0, String title = ''}) =>
    CwAdvanceRequest(
      pluginId: 'p',
      seriesId: 'show',
      currentCwId: current,
      currentTitle: title,
      seasonNumber: season,
      episodeNumber: episode,
      showTitle: 'Serie',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Repo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repo = _Repo(await SharedPreferences.getInstance());
    // Un anime servito in blocchi da 100: «stagione 2» = episodi 101..200.
    repo.details = _series([
      (1, 'b1'),
      (2, 'b2'),
      (3, 'b3'),
    ]);
    repo.folders['b1'] = BrowseResponse(episodes: [
      _ep('e1', 1, 1, title: 'Ep. 1'),
      _ep('e2', 1, 2, title: 'Ep. 2'),
    ]);
    repo.folders['b2'] = BrowseResponse(episodes: [
      _ep('e199', 2, 199, title: 'Ep. 199'),
      _ep('e200', 2, 200, title: 'Ep. 200'),
    ]);
    repo.folders['b3'] =
        BrowseResponse(episodes: [_ep('e201', 3, 201, title: 'Ep. 201')]);
    repo.streams['e201'] = StreamsResponse(
        sources: [StreamSource(id: 'st-e201-ita', label: 'ITA')]);
  });

  group('numerazione assoluta degli anime', () {
    test('l\'ultimo episodio del blocco passa al primo del blocco dopo',
        () async {
      final done = await tryAdvanceContinueWatching(
          repo, _req('st-e200', season: 2, episode: 200));
      expect(done, isTrue);
      expect(repo.updates.single.mediaId, 'st-e201-ita');
      expect(repo.updates.single.parentId, 'show');
      expect(repo.updates.single.seasonNumber, 3);
      expect(repo.updates.single.episodeNumber, 201);
      expect(repo.deletes, ['st-e200']);
    });

    test('il blocco senza numero d\'episodio trova comunque il successivo',
        () async {
      // Il plugin non etichetta gli episodi con il numero d'episodio: la
      // riga porta il titolo dell'episodio, e la corrispondenza passa da
      // lì (la riga di «Continua a guardare» ha sempre un titolo).
      repo.folders['b2'] = BrowseResponse(episodes: [
        _ep('e199', 0, 0, title: 'Ep. 199'),
        _ep('e200', 0, 0, title: 'Ep. 200'),
      ]);
      await tryAdvanceContinueWatching(
          repo, _req('st-e200', season: 2, episode: 200, title: 'Ep. 200'));
      expect(repo.updates.single.mediaId, 'st-e201-ita');
    });

    test('un numero d\'episodio sbagliato lascia la riga dov\'è', () async {
      final done = await tryAdvanceContinueWatching(
          repo, _req('st-x', season: 2, episode: 999));
      expect(done, isTrue);
      expect(repo.updates, isEmpty);
      expect(repo.deletes, isEmpty);
    });

    test('le stagioni elencate dal più recente si attraversano per numero',
        () async {
      // Un plugin che elenca le stagioni dall'ultima alla prima: l'ultimo
      // episodio della stagione 2 deve andare alla stagione 3, non alla 1.
      repo.details = _series([
        (3, 'b3'),
        (2, 'b2'),
        (1, 'b1'),
      ]);
      await tryAdvanceContinueWatching(
          repo, _req('st-e200', season: 2, episode: 200));
      expect(repo.updates.single.seasonNumber, 3);
      expect(repo.updates.single.episodeNumber, 201);
      expect(repo.deletes, ['st-e200']);
    });

    test('la stagione più alta elencata per prima è la fine della serie',
        () async {
      // Stesso elenco dall'ultima alla prima, ma siamo sull'ultima:
      // la riga va tolta, non rimandata alla stagione 1.
      repo.details = _series([
        (3, 'b3'),
        (2, 'b2'),
        (1, 'b1'),
      ]);
      repo.folders['b3'] =
          BrowseResponse(episodes: [_ep('e300', 3, 300, title: 'Ep. 300')]);
      await tryAdvanceContinueWatching(
          repo, _req('st-e300', season: 3, episode: 300));
      expect(repo.updates, isEmpty);
      expect(repo.deletes, ['st-e300']);
    });
  });

  group('badge e stagione corrente', () {
    test('un anime assoluto scrive «Ep. 350», non «S4 · E350»', () {
      expect(episodeBadge(4, 350), 'Ep. 350');
      expect(
          episodeBadge(4, 350,
              numbering: EpisodeNumbering.EPISODE_NUMBERING_ABSOLUTE),
          'Ep. 350');
      expect(
          episodeBadge(4, 350,
              numbering: EpisodeNumbering.EPISODE_NUMBERING_SEASONAL),
          'S4 · E350');
    });

    test('la stagione corrente è scelta dal numero dell\'episodio', () {
      final res = _series([
        (1, 's1'),
        (2, 's2'),
        (3, 's3'),
      ]);
      expect(seasonsOfDetails(res, currentSeasonNumber: 2)?.seasonIndex, 1);
      expect(seasonsOfDetails(res)?.seasonIndex, 0);
    });
  });
}
