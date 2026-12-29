import 'dart:ui' as ui;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/widgets/haloed_logo.dart';
import 'package:pileus/core/widgets/smart_logo.dart';

/// An image already in memory: it answers at once.
class _InMemory extends ImageProvider<_InMemory> {
  final ui.Image image;
  const _InMemory(this.image);
  @override
  Future<_InMemory> obtainKey(ImageConfiguration _) =>
      SynchronousFuture<_InMemory>(this);
  @override
  ImageStreamCompleter loadImage(_InMemory key, ImageDecoderCallback _) =>
      OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: image.clone())));
}

void main() {
  tearDown(() => lowPowerUi = false);

  // Two black blocks at the ends of a 200x50 logo, nothing in the middle.
  Future<ui.Image> logo() {
    final rec = ui.PictureRecorder();
    final black = Paint()..color = const Color(0xFF000000);
    Canvas(rec)
      ..drawRect(const Rect.fromLTWH(10, 10, 40, 30), black)
      ..drawRect(const Rect.fromLTWH(150, 10, 40, 30), black);
    return rec.endRecording().toImage(200, 50);
  }

  for (final modest in [false, true]) {
    testWidgets('light around the shape and nowhere else, modesto: $modest',
        (tester) async {
      lowPowerUi = modest;
      final image = (await tester.runAsync(logo))!;
      final key = GlobalKey();
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: key,
            child: ColoredBox(
              color: const Color(0xFF181528),
              child: HaloedLogo(
                image: _InMemory(image),
                halo: (kind: LogoHaloKind.light, strength: 1),
                size: const Size(200, 50),
                alignment: Alignment.centerLeft,
                fallback: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ));
      // The very first frame: logo and halo are both there.
      final box =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final px = (await tester.runAsync(() async => (await box.toImage())
          .toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      int red(int x, int y) => px.getUint8((y * 200 + x) * 4);
      expect(red(30, 25), lessThan(0x10), reason: 'the logo stays black');
      expect(red(9, 25), greaterThan(0x50), reason: 'light beside it');
      expect(red(100, 25), closeTo(0x18, 2), reason: 'no plate between');
      expect(find.byType(ImageFiltered), findsNothing);
    });
  }
}
