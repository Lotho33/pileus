// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/bloc/settings_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/features/settings/presentation/preferences_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// TV Preferenze: several Left/Right presses before the next frame (a held
/// D-pad, two quick taps) must each count — the step has to be taken from the
/// live value, not from the one the build captured.
void main() {
  late SettingsRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(prefs);
    final auth = AuthInterceptor()..setCredentials('jwt', 'p1');
    repo = SettingsRepository(prefs, auth, (_, __) async {});
    await repo.cacheProfilePrefsBlob('p1',
        '{"v":1,"subtitles":{"fontSize":32,"bgEnabled":true,"bottomPadding":80}}');
    getIt.registerSingleton<SettingsRepository>(repo);
    getIt.registerFactory<SettingsCubit>(
        () => SettingsCubit(getIt<SettingsRepository>()));
  });

  Future<void> openPreferences(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(home: PreferencesScreen()));
    await t.pumpAndSettle();
  }

  Future<void> pastPlayback(WidgetTester t) async {
    for (var i = 0; i < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
  }

  testWidgets('two right presses in one frame step Dimensione twice',
      (t) async {
    await openPreferences(t);
    await pastPlayback(t);
    expect(find.text('32'), findsOneWidget);
    // The language row takes focus first, then the two of «Riproduzione».
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(find.text('32'), findsOneWidget);

    // No pump() between them: what a D-pad repeat / a double tap looks like.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();

    expect(find.text('36'), findsOneWidget, reason: 'both presses counted');
    expect(repo.getSubtitleFontSize(), 36.0, reason: 'both presses saved');
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('control: one press per frame reaches the same value', (t) async {
    await openPreferences(t);
    await pastPlayback(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.text('36'), findsOneWidget);
    expect(repo.getSubtitleFontSize(), 36.0);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('two right presses in one frame step Posizione verticale twice',
      (t) async {
    await openPreferences(t);
    await pastPlayback(t);
    expect(repo.getSubtitleBottomPadding(), 80);
    // Dimensione, colore, Sfondo, then Posizione verticale.
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
    }
    expect(repo.getSubtitleBottomPadding(), 80);

    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();

    expect(find.text('100'), findsOneWidget, reason: 'both presses counted');
    expect(repo.getSubtitleBottomPadding(), 100.0,
        reason: 'both presses saved');
    await t.pump(const Duration(seconds: 1));
  });
}
