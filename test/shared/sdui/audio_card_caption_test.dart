// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';
import 'package:pileus/shared/sdui/sdui_parser.dart';

/// The TV search: a song and its album say which they are under a whole
/// cover; films stay as they were.
void main() {
  CatalogItem item(String id, String type, {bool dir = false}) => CatalogItem(
      id: id,
      title: 'Un gol',
      mediaType: type,
      isDir: dir,
      extra: {
        if (dir) 'kind': 'album',
        dir ? 'plot' : 'artist': 'Una banda dal nome davvero molto lungo',
      }.entries);

  for (final size in const [Size(1920, 1080), Size(960, 540)]) {
    testWidgets('on ${size.width}', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CardCarouselBlockView(
            block: CardCarouselBlock(
              sectionId: 's',
              pluginId: 'p',
              variant: SduiCardVariant.poster,
              isFirstSection: false,
              items: [
                item('a', 'music', dir: true),
                item('b', 'music'),
                item('c', 'movie'),
              ].map(sduiCardItemFromCatalogItem).toList(),
            ),
            interaction: const CardCarouselInteraction(),
            visibleCardsOverride: 7,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Album · Una banda'), findsOneWidget);
      expect(find.textContaining('Brano · Una banda'), findsOneWidget);
      expect(
          find.bySemanticsLabel(RegExp('^Un gol, Album · ')), findsOneWidget);
      expect(find.bySemanticsLabel('Un gol'), findsOneWidget);
      semantics.dispose();
    });
  }
}
