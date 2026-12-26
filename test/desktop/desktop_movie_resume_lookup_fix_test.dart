// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/player/stream_warmer.dart';

/// A movie whose Continue Watching row is keyed by the **stream** id, the way
/// the player saves it (playback_screen/view.dart's `_cwId`), and whose source
/// GetStreams answers with — the pairing the shared findResumeEntry matches on.
const _movieCwRow = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'st-movie',
  parentID: '',
  title: 'Film',
  poster: '',
  progressTime: 600,
  totalTime: 1200,
);

final _movieDetails = DetailsResponse(
  item: CatalogItem(id: 'mv-movie', title: 'Film', mediaType: 'movie'),
);

/// Serves [rows] the way mycelium does: only the first [limit] of them, so a
/// caller that asks for the default 20 really does read a 20-row window.
class _MovieRepo extends MediaRepository {
  _MovieRepo(SharedPreferences prefs, this.rows)
      : super(prefs, AuthInterceptor());

  final List<ContinueWatchingItem> rows;
  int? cwLimit;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      _movieDetails;

  @override
  Future<List<ContinueWatchingItem>> getContinueWatching(
      {int limit = 20, String? parentId, String? pluginId}) async {
    cwLimit = limit;
    return rows.length <= limit ? rows : rows.sublist(0, limit);
  }

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: 'st-movie')]);
}

Future<_MovieRepo> _pumpMovie(
    WidgetTester tester, List<ContinueWatchingItem> rows) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await getIt.reset();
  final repo = _MovieRepo(await SharedPreferences.getInstance(), rows);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt
      .registerSingleton(StreamWarmer(warm: (_, __) {}, canWarm: (_) => false));
  addTearDown(getIt.reset);

  await tester.pumpWidget(const MaterialApp(
    home: DesktopDetailsScreen(pluginId: 'p', mediaId: 'mv-movie'),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
  return repo;
}

Finder get _resumeLabel => find.textContaining('Riprendi');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('a movie resumes from its Continue Watching stream id row',
      (tester) async {
    await _pumpMovie(tester, const [_movieCwRow]);

    // The desktop Play button used to compare the row's playable id with the
    // catalog id, so a stream-keyed row never matched and the movie restarted
    // from 0:00.
    expect(_resumeLabel, findsOneWidget);
    expect(find.text('Riproduci'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets(
      'a movie resume is looked up in the 100-row window, not the default 20',
      (tester) async {
    // Older entries first, this movie's 31st — inside the shared matcher's
    // window, outside a default-limit read.
    await _pumpMovie(tester, [
      for (var i = 0; i < 30; i++)
        ContinueWatchingItem(
          providerID: 'p',
          playableID: 'st-other-$i',
          parentID: '',
          title: 'Altro $i',
          poster: '',
          progressTime: 60,
          totalTime: 120,
        ),
      _movieCwRow,
    ]);

    expect(_resumeLabel, findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
  });
}
