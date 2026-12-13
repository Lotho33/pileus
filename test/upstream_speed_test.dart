import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pileus/features/player/upstream_speed.dart';

void main() {
  group('endpointFor', () {
    test('proxy URL with a session', () {
      expect(
          UpstreamSpeedMonitor.endpointFor(
                  'https://srv.lan:8443/proxy/playlist.m3u8?url=x&uid=abc&sig=s')
              .toString(),
          'https://srv.lan:8443/proxy/upstream?uid=abc');
    });
    test('path prefix kept', () {
      expect(
          UpstreamSpeedMonitor.endpointFor(
                  'https://h/mycelium/proxy/playlist.m3u8?uid=u1')
              .toString(),
          'https://h/mycelium/proxy/upstream?uid=u1');
    });
    test('not a proxied session', () {
      expect(UpstreamSpeedMonitor.endpointFor('https://cdn/x.m3u8'), isNull);
      expect(
          UpstreamSpeedMonitor.endpointFor('https://h/proxy/p.m3u8'), isNull);
      expect(UpstreamSpeedMonitor.endpointFor('/data/film.mkv'), isNull);
    });
  });

  test('reports max_height, stops quietly on 404', () async {
    var calls = 0;
    var status = 200;
    final heights = <int>[];
    final m = UpstreamSpeedMonitor.forStream(
      'https://h/proxy/playlist.m3u8?uid=u',
      onMaxHeight: heights.add,
      active: () => true,
      interval: const Duration(milliseconds: 20),
      client: MockClient((req) async {
        calls++;
        expect(req.url.path, '/proxy/upstream');
        return http.Response('{"kbps":3300,"max_height":720}', status);
      }),
    )!;
    m.start();
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(heights, isNotEmpty);
    expect(heights.every((h) => h == 720), isTrue);
    status = 404;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final after = calls;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(calls, after, reason: 'no polling after a 404');
    m.stop();
  });

  test('inactive: no periodic polls, but a poke still asks', () async {
    var calls = 0;
    final m = UpstreamSpeedMonitor.forStream(
      'https://h/proxy/playlist.m3u8?uid=u',
      onMaxHeight: (_) {},
      active: () => false,
      interval: const Duration(milliseconds: 10),
      client: MockClient((_) async {
        calls++;
        return http.Response('{"kbps":0,"max_height":0}', 200);
      }),
    )!;
    m.start(); // the first one is forced
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(calls, 1);
    m.poke();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(calls, 2);
    m.stop();
  });

  group('AutoQualityLadder', () {
    final t0 = DateTime(2026, 12, 11, 12);
    test('down at once, up only after it held', () {
      final l = AutoQualityLadder(upAfter: const Duration(seconds: 25));
      expect(l.update(1080, t0), 1080);
      expect(l.update(480, t0.add(const Duration(seconds: 5))), 480);
      expect(l.update(1080, t0.add(const Duration(seconds: 10))), 480);
      expect(l.update(1080, t0.add(const Duration(seconds: 30))), 480);
      expect(l.update(1080, t0.add(const Duration(seconds: 36))), 1080);
    });
    test('a dip resets a pending raise', () {
      final l = AutoQualityLadder(upAfter: const Duration(seconds: 25));
      l.update(480, t0);
      l.update(720, t0.add(const Duration(seconds: 1)));
      l.update(480, t0.add(const Duration(seconds: 20)));
      expect(l.update(720, t0.add(const Duration(seconds: 30))), 480);
    });
    test('no advice lifts the cap only after it held', () {
      final l = AutoQualityLadder(upAfter: const Duration(seconds: 25));
      l.update(480, t0);
      expect(l.update(0, t0.add(const Duration(seconds: 5))), 480);
      expect(l.update(0, t0.add(const Duration(seconds: 31))), 0);
    });
    test('pick', () {
      expect(AutoQualityLadder.pick([360, 720, 1080], 720), 720);
      expect(AutoQualityLadder.pick([360, 720, 1080], 800), 720);
      expect(AutoQualityLadder.pick([720, 1080], 480), 720);
      expect(AutoQualityLadder.pick([360, 720, 1080], 0), 1080);
      expect(AutoQualityLadder.pick(const [], 720), isNull);
    });
  });
}
