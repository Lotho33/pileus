// A film whose plugin has no wide art left the desktop hero empty, while the
// TV shows its poster.
import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, DetailsResponse, MovieDetails;
import 'package:pileus/desktop/widgets/desktop_hero.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/shared/responsive.dart';

class _Repo extends Fake implements MediaRepository {
  // Lazy: made inside the test, whose clock then runs it.
  late final details = Completer<DetailsResponse>();
  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) =>
      details.future;
}

const _poster = 'https://plugin.example/poster.jpg';
const _wide = 'https://plugin.example/wide.jpg';

void main() {
  late _Repo repo;
  setUp(() async {
    await getIt.reset();
    getIt.registerSingleton<MediaRepository>(repo = _Repo());
  });
  tearDown(getIt.reset);

  List<String> shown(WidgetTester tester) => [
        for (final i in tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage)))
          i.imageUrl
      ];

  Future<void> mount(WidgetTester tester,
      {String type = 'movie', Map<String, String> extra = const {}}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DesktopHero(
            pluginId: 'p',
            item: CatalogItem(
                id: 'a',
                title: 'Film',
                mediaType: type,
                posterUrl: _poster,
                extra: extra.entries),
            height: 480.3,
            bp: Breakpoint.expanded,
          ),
        ),
      ),
    ));
  }

  testWidgets('no wide art: the poster, once the details say so too',
      (tester) async {
    await mount(tester);
    expect(shown(tester), isEmpty);
    repo.details.complete(DetailsResponse());
    await tester.pump();
    await tester.pump();
    expect(shown(tester), [_poster]);
    // The art ends on a whole pixel: no light line under a bright picture.
    final h = tester.getSize(find.byType(CachedNetworkImage)).height;
    expect(h, h.roundToDouble());
  });

  testWidgets('wide art in the details, or on the item: that one',
      (tester) async {
    await mount(tester);
    repo.details
        .complete(DetailsResponse(movie: MovieDetails(fanartUrl: _wide)));
    await tester.pump();
    await tester.pump();
    expect(shown(tester), [_wide]);
  });

  testWidgets('a match or a song keeps the flat band', (tester) async {
    repo.details.complete(DetailsResponse());
    for (final (type, extra) in [
      ('live', <String, String>{}),
      ('movie', {'sport_cat': 'calcio'}),
      ('music', <String, String>{}),
    ]) {
      await mount(tester, type: type, extra: extra);
      await tester.pump();
      await tester.pump();
      expect(shown(tester), isEmpty, reason: type);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
