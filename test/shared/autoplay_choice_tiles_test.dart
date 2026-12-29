// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/shared/widgets/settings/autoplay_choice_tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The two choices in the phone, web and computer settings.
void main() {
  testWidgets('picked from the menu, saved; the factory one clears it',
      (t) async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository(await SharedPreferences.getInstance(),
        AuthInterceptor()..setCredentials('jwt', 'p1'), (_, __) async {});
    // A narrow phone: the longest choice must fit beside the text.
    t.view.physicalSize = const Size(320, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
        MaterialApp(home: Scaffold(body: AutoplayChoiceTiles(settings: repo))));
    Future<void> pick(String from, String to) async {
      await t.tap(find.text(from).last);
      await t.pumpAndSettle();
      await t.tap(find.text(to).last);
      await t.pumpAndSettle();
    }

    await pick('No', 'Dopo 5 secondi');
    expect(repo.getSkipIntroSec(), 5);
    await pick('Automatico', 'Mai da solo');
    expect(repo.getNextEpisodeSec(), -1);
    await pick('Dopo 5 secondi', 'No');
    await pick('Mai da solo', 'Automatico');
    expect(repo.getSkipIntroSec(), isNull);
    expect(repo.getNextEpisodeSec(), isNull);
    await t.pump(const Duration(seconds: 2));
    expect(t.takeException(), isNull);
  });
}
