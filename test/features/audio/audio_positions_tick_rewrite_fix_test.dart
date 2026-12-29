import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Lo store che conta le scritture: ogni `setString` è una riscrittura
/// dell'intero storico delle posizioni, non della sola riga salvata.
class _SpyPrefs implements SharedPreferences {
  final Map<String, String> store = {};
  int writes = 0;

  @override
  String? getString(String key) => store[key];

  @override
  Future<bool> setString(String key, String value) {
    writes++;
    store[key] = value;
    return Future<bool>.value(true);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _length = Duration(seconds: 600);
final _t0 = DateTime(2026, 12, 29, 10);

AudioTrack episode(String pluginId, String id) => AudioTrack(
    pluginId: pluginId,
    id: id,
    title: 'Puntata $id',
    mediaType: 'podcast',
    showId: 'show',
    duration: _length);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final auth = AuthInterceptor();
  late _SpyPrefs prefs;

  setUp(() async {
    await getIt.reset();
    prefs = _SpyPrefs();
    auth.setCredentials('jwt', 'anna');
    getIt
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<AuthInterceptor>(auth);
  });

  test('i 16 tick da 15 s riscrivono lo storico 4 volte, non 16', () {
    // Lo storico pieno: ogni scrittura ne copre l'intero.
    prefs.store['audio_positions:anna:one'] = jsonEncode({
      for (var i = 0; i < AudioHistory.maxPositions; i++)
        'old$i': [30, 600, 1767000000000 + i],
    });
    // Il timer di audio_controller: un tick ogni 15 s con il telefono in
    // tasca, sempre la stessa puntata.
    for (var i = 0; i < 16; i++) {
      AudioHistory.savePosition(
          episode('one', 'e1'), Duration(seconds: 60 + 15 * i), _length,
          savedAt: _t0.add(Duration(seconds: 15 * i)));
    }
    expect(prefs.writes, 4,
        reason: 'una scrittura ogni ${AudioHistory.saveGap.inSeconds} s, '
            'non una per tick del heartbeat');
    expect(prefs.store['audio_positions:anna:one']!.length, greaterThan(9000),
        reason: 'la scrittura resta l\'intero storico: si conta quante volte');
  });

  test('il punto raggiunto si legge prima di essere scritto', () {
    AudioHistory.savePosition(
        episode('two', 'e1'), const Duration(seconds: 60), _length,
        savedAt: _t0);
    AudioHistory.savePosition(
        episode('two', 'e1'), const Duration(seconds: 75), _length,
        savedAt: _t0.add(const Duration(seconds: 15)));
    expect(prefs.writes, 1);
    expect(AudioHistory.positions('two')['e1']!.position.inSeconds, 75,
        reason: 'quanto resta in memoria vale quanto quanto è scritto');
  });

  test('una puntata ascoltata fino in fondo va a store subito', () {
    AudioHistory.savePosition(
        episode('three', 'e1'), const Duration(seconds: 30), _length,
        savedAt: _t0);
    AudioHistory.savePosition(episode('three', 'e1'), _length, _length,
        savedAt: _t0.add(const Duration(seconds: 15)));
    expect(prefs.writes, 2,
        reason: 'finita: non si aspetta l\'intervallo, è lo stato definitivo');
    final saved =
        jsonDecode(prefs.store['audio_positions:anna:three']!)['e1'] as List;
    expect(saved.take(2), [600, 600]);
  });
}
