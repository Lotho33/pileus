// The web binding decodes each image once: the engine's own path decodes it
// twice and then resizes it.
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/web/web_image_binding.dart';

class _Codec implements ui.Codec {
  _Codec(this._image, {this.frameCount = 1});
  final ui.Image _image;
  int decodes = 0;

  @override
  final int frameCount;
  @override
  int get repetitionCount => 0;
  @override
  Future<ui.FrameInfo> getNextFrame() async {
    decodes++;
    return _Frame(_image);
  }

  @override
  void dispose() {}
}

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  Duration get duration => Duration.zero;
  @override
  final ui.Image image;
}

Future<ui.Image> _image(int w, int h) {
  final r = ui.PictureRecorder();
  ui.Canvas(r).drawPaint(ui.Paint()..color = const ui.Color(0xFF336699));
  return r.endRecording().toImage(w, h);
}

ui.TargetImageSizeCallback _width(int w) =>
    (_, __) => ui.TargetImageSize(width: w);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a poster close to the asked size is decoded once and kept',
      (tester) async {
    await tester.runAsync(() async {
      final inner = _Codec(await _image(342, 513));
      final codec = await stillImageCodec(inner, _width(248));
      final a = (await codec.getNextFrame()).image;
      a.dispose();
      final b = (await codec.getNextFrame()).image;
      expect((b.width, b.height), (342, 513));
      expect(inner.decodes, 1);
    });
  });

  testWidgets('an image far larger than asked is shrunk, never enlarged',
      (tester) async {
    await tester.runAsync(() async {
      final big =
          await stillImageCodec(_Codec(await _image(1000, 1500)), _width(248));
      final a = (await big.getNextFrame()).image;
      expect((a.width, a.height), (248, 372));
      final px = await a.toByteData();
      expect(px!.getUint32(0), 0x336699FF);

      final small =
          await stillImageCodec(_Codec(await _image(100, 150)), _width(248));
      expect((await small.getNextFrame()).image.width, 100);
    });
  });

  testWidgets('an animated image keeps its own codec', (tester) async {
    await tester.runAsync(() async {
      final gif = _Codec(await _image(10, 10), frameCount: 3);
      expect(await stillImageCodec(gif, _width(5)), same(gif));
    });
  });
}
