// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/shared/widgets/music_details_view.dart';

void main() {
  final item = CatalogItem(id: 's', title: 'Brano', mediaType: 'music');
  final details = DetailsResponse(
    item: item,
    music: MusicDetails(
        artist: 'Artista',
        album: 'Album',
        released: '1997-05-01',
        duration: '4:06'),
  );

  for (final size in const [Size(390, 844), Size(844, 390), Size(1440, 900)]) {
    testWidgets('title, artist and facts fit at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MusicDetailsView(pluginId: 'p', item: item, details: details),
        ),
      ));
      expect(find.text('Brano'), findsOneWidget);
      expect(find.text('Artista'), findsOneWidget);
      expect(find.text('Album  ·  1997  ·  4:06'), findsOneWidget);
      expect(find.text('Ascolta'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  test('no details yet: no facts, the card picture as cover', () {
    expect(musicFacts(null), '');
    expect(musicCoverOf(CatalogItem(posterUrl: 'u'), null), 'u');
  });
}
