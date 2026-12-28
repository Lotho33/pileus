import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/video_caps.dart';

void main() {
  tearDown(() => VideoCaps.header = null);

  test('header format', () {
    expect(VideoCaps.format(hdr: true, hevc: true, maxHeight: 2160),
        'hdr=1;hevc=1;h=2160');
    expect(VideoCaps.format(hdr: false, hevc: false, maxHeight: 0),
        'hdr=0;hevc=0');
    expect(
        VideoCaps.format(
            hdr: false, hevc: true, maxHeight: 1080, audio: ['aac', 'ac3']),
        'hdr=0;hevc=1;h=1080;a=aac,ac3');
  });

  test('every call carries x-client-caps once known, nothing before', () {
    final i = AuthInterceptor();
    expect(i.debugMetadataForTests.containsKey('x-client-caps'), isFalse);
    VideoCaps.header = 'hdr=0;hevc=1;h=1080';
    expect(i.debugMetadataForTests['x-client-caps'], 'hdr=0;hevc=1;h=1080');
  });

  group('browser', () {
    String? caps(bool Function(String) plays,
            {String ua = 'Mozilla/5.0 (X11; Linux x86_64) Chrome/124.0',
            bool hdr = false,
            int h = 1080}) =>
        VideoCaps.fromBrowser(
            userAgent: ua, plays: plays, hdrScreen: hdr, screenHeight: h);

    test('only AAC and no HEVC: says so, the server converts the rest', () {
      expect(
          caps((m) => m.contains('mp4a.40.2"')), 'hdr=0;hevc=0;h=1080;a=aac');
    });

    test('an iPad: HEVC, HDR and Dolby, the short side of its screen', () {
      expect(caps((_) => true, hdr: true, h: 1640),
          'hdr=1;hevc=1;h=1640;a=aac,ac3,eac3,mp3');
    });

    test('an HDR screen is no use without HEVC', () {
      expect(caps((m) => !m.contains('hvc1'), hdr: true),
          startsWith('hdr=0;hevc=0'));
    });

    test('a screen lower than 1080 still takes a 1080p film', () {
      expect(caps((_) => false, h: 768), 'hdr=0;hevc=0;h=1080;a=aac');
    });

    test("a TV's browser says nothing, as before", () {
      for (final tv in ['(Web0S; Linux/SmartTV)', '(SMART-TV; Tizen 7.0)']) {
        expect(caps((_) => true, ua: 'Mozilla/5.0 $tv'), isNull);
      }
    });
  });
}
