import 'dart:io';
import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/core/utils/media_type.dart';
import 'package:pileus/mobile/widgets/kind_selector.dart';

void main() {
  setUpAll(() async {
    Future<ByteData> read(String p) async =>
        ByteData.sublistView(await File(p).readAsBytes());
    final text = FontLoader('DMSans');
    for (final f in Directory('assets/fonts/DMSans').listSync()) {
      if (f.path.endsWith('.ttf')) text.addFont(read(f.path));
    }
    await text.load();
    final root = Platform.environment['FLUTTER_ROOT'];
    final icons = File('$root/bin/cache/artifacts/material_fonts/'
        'MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(read(icons.path))).load();
    }
  });

  for (final (width, scale) in [(360.0, 1.0), (411.0, 1.0), (320.0, 1.6)]) {
    testWidgets('the kinds are centred and all have an icon ($width, x$scale)',
        (tester) async {
      tester.view.physicalSize = Size(width, 120);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(
            key: key,
            child: Scaffold(
              body: KindSelector(
                plugins: const {
                  MediaKind.standard: ['a'],
                  MediaKind.music: ['b', 'c'],
                  MediaKind.podcast: ['d', 'e'],
                },
                active: MediaKind.standard,
                onSelect: (_) {},
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final chips = find.byType(ChoiceChip);
      expect(chips, findsNWidgets(3));
      final left = tester.getRect(chips.first).left;
      final right = width - tester.getRect(chips.last).right;
      expect(left, closeTo(right, 0.5));
      expect(left, greaterThanOrEqualTo(15.5));
      expect(find.byIcon(Icons.movie_rounded), findsOneWidget);
      expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
      expect(find.byIcon(Icons.podcasts_rounded), findsOneWidget);
      final shot = Platform.environment['KIND_SHOT'];
      if (shot != null) {
        await tester.runAsync(() async {
          final img = await (key.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage(pixelRatio: 3);
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          File('$shot-$width.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }
    });
  }
}
