// Regression (TV, popup episodio): con il server irraggiungibile `getStreams`
// fallisce e il `catchError` di `_loadAll` lo riduce a `StreamsResponse()`
// vuoto — indistinguibile da un episodio che non ha davvero sorgenti. Il
// popup risponde allora «Nessuna fonte disponibile.» (una risposta
// affermativa falsa) e non offre «Riprova»: il pulsante esiste solo nella
// ramifica `_timedOut`, proprio perché lì un vicolo cieco fu giudicato
// inaccettabile. L'unica uscita è chiudere e riaprire il popup.
// Shape dell'harness come `series_episode_popup_resume_fix_test.dart`.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/widgets/series_page_layout.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// Come l'harness esistente, con `getStreams` che fallisce come un server
/// spento (UNAVAILABLE immediato, non un timeout).
class _FakeRepo extends MediaRepository {
  _FakeRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  int streamCalls = 0;

  @override
  Future<BrowseResponse> browse(
          String pluginId, String parentId, String childId,
          {bool cache = false}) async =>
      BrowseResponse(episodes: [
        EpisodeInfo(
            id: 'ep-5', title: 'Episodio 5', episodeNumber: 5, seasonNumber: 1),
      ]);

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    streamCalls++;
    throw const GrpcError.unavailable('Error connecting: SocketException');
  }

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse();

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      const [];
}

final _item = CatalogItem(id: 'show', title: 'Serie', mediaType: 'series');
final _seasons = [
  SeasonInfo(
      number: 1, label: 'Stagione 1', directoryId: 's1', episodeCount: 1),
];

/// Monta la pagina serie e apre il popup dell'episodio.
Future<void> _openEpisodePopup(WidgetTester tester, _FakeRepo repo) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  final router = GoRouter(routes: [
    GoRoute(
      path: '/',
      builder: (_, __) => SeriesLayout(
          pluginId: 'p', item: _item, seasons: _seasons, series: null),
    ),
  ]);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  // Season browse → tile episodio.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.tap(find.text('Episodio 5'));
  // Popup aperto → getStreams/getDetails/Continue Watching arrivano.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  // Pre-esistente e estraneo a questo test: ScrollEdgeFade legge
  // maxScrollExtent della scroll view del popup sul primo frame, prima che
  // essa abbia applicato le dimensioni del contenuto
  // (details_common.dart _edges). flutter_test fallisce su qualunque
  // eccezione, va quindi scartata.
  final firstFrame = tester.takeException();
  if (firstFrame != null) {
    expect(firstFrame, isA<TypeError>());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'un server irraggiungibile non viene raccontato come '
      '«nessuna fonte disponibile»', (tester) async {
    final repo = _FakeRepo(await SharedPreferences.getInstance());
    await _openEpisodePopup(tester, repo);

    expect(repo.streamCalls, 1,
        reason: 'il popup non ha mai chiesto le sorgenti');
    expect(find.text('Nessuna fonte disponibile.'), findsNothing,
        reason: 'il server spento è stato raccontato come un episodio che '
            'non ha sorgenti: è una risposta affermativa falsa');
    expect(find.text('Operazione non riuscita: server non raggiungibile.'),
        findsOneWidget,
        reason: 'il motivo vero del fallimento non è mai detto all\'utente');
  });

  testWidgets('il popup in errore offre «Riprova» e le sorgenti la riscarica',
      (tester) async {
    final repo = _FakeRepo(await SharedPreferences.getInstance());
    await _openEpisodePopup(tester, repo);

    expect(find.text('Riprova'), findsOneWidget,
        reason: 'l\'unica uscita era chiudere e riaprire il popup');
    await tester.tap(find.text('Riprova'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(repo.streamCalls, greaterThan(1),
        reason: '«Riprova» non ha riscaricato le sorgenti');
  });
}
