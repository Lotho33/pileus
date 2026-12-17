import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/utils/image_sizing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const jf = 'https://jf.example/Items/ed65eb435fc537f16f5a2c263856d25b';

  group('Jellyfin image width', () {
    test('poster gets the smallest ladder width covering the target', () {
      expect(posterSrc('$jf/Images/Primary?api_key=k', 300),
          '$jf/Images/Primary?api_key=k&maxWidth=360');
      expect(posterSrc('$jf/Images/Primary', 5000),
          '$jf/Images/Primary?maxWidth=960');
    });

    test('backdrop uses the backdrop ladder', () {
      expect(backdropSrc('$jf/Images/Backdrop?api_key=k', 1600),
          '$jf/Images/Backdrop?api_key=k&maxWidth=1920');
    });

    test('an explicit width from the plugin is kept', () {
      const url = '$jf/Images/Primary?fillWidth=200&api_key=k';
      expect(posterSrc(url, 300), url);
    });

    test('logos and other hosts are untouched', () {
      expect(posterSrc('$jf/Images/Logo?api_key=k', 300),
          '$jf/Images/Logo?api_key=k');
      expect(posterSrc('https://cdn.example/poster.jpg', 300),
          'https://cdn.example/poster.jpg');
    });
  });

  test('TMDB backdrops stop at w1280, never original', () {
    expect(backdropSrc('https://image.tmdb.org/t/p/original/a.jpg', 1920),
        'https://image.tmdb.org/t/p/w1280/a.jpg');
    expect(backdropSrc('https://image.tmdb.org/t/p/original/a.jpg', 700),
        'https://image.tmdb.org/t/p/w780/a.jpg');
  });

  group('/img proxy', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await DeviceSession.writeTo(
          prefs, DeviceSession()..grpcHost = '10.0.0.5');
      if (getIt.isRegistered<SharedPreferences>()) {
        getIt.unregister<SharedPreferences>();
      }
      getIt.registerSingleton<SharedPreferences>(prefs);
    });
    tearDown(() => getIt.unregister<SharedPreferences>());

    test('detail pages go direct, except on a TV or in hardware modesto', () {
      const url = 'https://cdn.example/img/b.jpg';
      expect(backdropSrc(url, 1280), url);
      addTearDown(() {
        tvUi = false;
        lowPowerUi = false;
      });
      tvUi = true;
      expect(backdropSrc(url, 1280), endsWith('&w=1280'));
      expect(posterSrc(url, 300), endsWith('&w=360'));
      tvUi = false;
      lowPowerUi = true;
      expect(posterSrc(url, 300), startsWith('http://10.0.0.5:8000/img?u='));
      // TMDB keeps its own ladder.
      expect(backdropSrc('https://image.tmdb.org/t/p/original/a.jpg', 1920),
          'https://image.tmdb.org/t/p/w1280/a.jpg');
    });

    test('a plugin image goes through the proxy', () {
      expect(posterSrc('https://cdn.example/img/p.jpg', 300, proxy: true),
          startsWith('http://10.0.0.5:8000/img?u='));
    });

    test('the proxy is asked for a ladder width, none past the ladder', () {
      expect(posterSrc('https://cdn.example/img/p.jpg', 300, proxy: true),
          endsWith('&w=360'));
      expect(posterSrc('https://cdn.example/img/p.jpg', 360, proxy: true),
          endsWith('&w=360'));
      expect(backdropSrc('https://cdn.example/img/b.jpg', 1920, proxy: true),
          isNot(contains('&w=')));
    });

    test('a mycelium image under another base is not wrapped again', () {
      const versus = 'https://media.example/img/versus?h=aA&a=bB';
      expect(posterSrc(versus, 300, proxy: true), versus);
      const img = 'http://other:8000/img?u=aHR0cA';
      expect(backdropSrc(img, 1280, proxy: true), img);
    });
  });
}
