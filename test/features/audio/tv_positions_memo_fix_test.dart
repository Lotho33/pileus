import 'dart:convert';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_history.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/presentation/tv/tv_audio_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Lo store che conta le righe lette e che lascia scrivere dietro le spalle
/// di [AudioHistory]: ogni lettura era un `jsonDecode` dell'intera mappa
/// delle posizioni, fatto una volta per riga della lista.
class _SpyPrefs implements SharedPreferences {
  final Map<String, Object> store = {};
  int reads = 0;

  @override
  String? getString(String key) {
    reads++;
    return store[key] as String?;
  }

  @override
  Future<bool> setString(String key, String value) {
    store[key] = value;
    return Future<bool>.value(true);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _length = Duration(seconds: 600);

AudioTrack episode(String id) => AudioTrack(
    pluginId: 'pod',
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

  test('40 episodi decodificano la mappa una sola volta', () {
    for (var i = 0; i < AudioHistory.maxPositions; i++) {
      AudioHistory.savePosition(
          episode('old$i'), const Duration(seconds: 30), _length);
    }
    final rows = [for (var i = 0; i < 40; i++) episode('e$i')];
    for (final t in rows) {
      AudioHistory.savePosition(t, const Duration(seconds: 60), _length);
    }
    final first = AudioHistory.positions('pod');
    for (final t in rows) {
      expect(AudioHistory.positions('pod')[t.id]!.position.inSeconds, 60);
      expect(AudioHistory.positions('pod'), same(first),
          reason: 'la mappa decodificata si riusa tra le righe, '
              'non si riscrive a ogni riga');
    }
  });

  test('la mappa in memoria si aggiorna dopo un salvataggio', () {
    AudioHistory.savePosition(
        episode('e1'), const Duration(seconds: 60), _length);
    expect(AudioHistory.positions('pod')['e1']!.position.inSeconds, 60);
    AudioHistory.savePosition(
        episode('e1'), const Duration(seconds: 120), _length);
    expect(AudioHistory.positions('pod')['e1']!.position.inSeconds, 120);
  });

  test('una riga cambiata fuori da AudioHistory si vede', () {
    AudioHistory.savePosition(
        episode('e1'), const Duration(seconds: 60), _length);
    expect(AudioHistory.positions('pod').keys, ['e1']);
    prefs.store['audio_positions:anna:pod'] = jsonEncode({
      'e2': [90, 600]
    });
    expect(AudioHistory.positions('pod').keys, ['e2']);
  });

  test('un altro profilo non vede le posizioni salvate dall\'altro', () {
    AudioHistory.savePosition(
        episode('e1'), const Duration(seconds: 60), _length);
    expect(AudioHistory.positions('pod').keys, ['e1']);
    auth.setCredentials('jwt', 'bafo');
    expect(AudioHistory.positions('pod'), isEmpty);
  });

  testWidgets('le righe TV degli episodi mostrano il punto salvato',
      (tester) async {
    AudioHistory.savePosition(
        episode('fine'), const Duration(seconds: 590), _length);
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
          body: TvTrackList(
        tracks: [episode('fine'), episode('metà')],
        onOpen: (_) {},
      )),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Ascoltato'), findsOneWidget);
  });
}
