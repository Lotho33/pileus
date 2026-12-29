// Regression test for the podcast episode notes lost at every restart:
// AudioTrack carries `notes` (read from the catalog card's `plot` and sent
// back to the server by `toItem`), but `toJson` never wrote it and `fromJson`
// never read it, so the downloads and the "recently played" rows came back
// from the disk without a plot -- and the player, the TV page and the routes
// show the notes only when they are not empty.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show CatalogItem;
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _plot = 'Un episodio con la sua trama, lunga e visibile.';

CatalogItem _episode() => CatalogItem(
      id: 'e1',
      title: 'Episodio 1',
      mediaType: 'podcast',
      showId: 'show1',
      extra: const [
        MapEntry('kind', 'episode'),
        MapEntry('show_title', 'Il podcast'),
        MapEntry('plot', _plot),
        MapEntry('duration', '200'),
        MapEntry('air_date', '2026-01-02'),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance())
      ..registerSingleton<AuthInterceptor>(
          AuthInterceptor()..setCredentials('jwt', 'anna'));
  });

  tearDown(() async {
    await getIt.reset();
  });

  test('la trama dell\'episodio entra nel JSON e torna al riavvio', () {
    final t = AudioTrack.fromItem('pod', _episode());
    expect(t.notes, _plot);

    final json = jsonEncode(t.toJson());
    expect(json, contains(_plot));

    final back = AudioTrack.fromJson('pod', jsonDecode(json));
    expect(back, isNotNull);
    expect(back!.notes, _plot);
    expect(back.title, t.title);
    expect(back.subtitle, t.subtitle);
    expect(back.showId, t.showId);
    expect(back.airDate, t.airDate);
    expect(back.duration, t.duration);
  });

  test('una trama non voluta non aggiunge la chiave al JSON', () {
    const t = AudioTrack(pluginId: 'yt', id: 's1', title: 'Canzone');
    expect(jsonEncode(t.toJson()), isNot(contains('plot')));
    expect(AudioTrack.fromJson('yt', t.toJson())?.notes, '');
  });

  test('«Ascoltati di recente» tiene la trama di ogni episodio', () {
    AudioHistory.addRecent(AudioTrack.fromItem('pod', _episode()));

    final raw = getIt<SharedPreferences>().getString('audio_recent:anna:pod');
    expect(raw, isNotNull);
    expect(raw, contains(_plot));

    final rows = jsonDecode(raw!) as List;
    expect(AudioTrack.fromJson('pod', rows.first)?.notes, _plot);
  });
}
