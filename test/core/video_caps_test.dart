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
}
