// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/features/settings/bloc/settings_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/features/settings/presentation/preferences_screen.dart';
import 'package:pileus/shared/widgets/settings/settings_toggle_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preferenze with the remote: ↓ gave the focus to the switch inside a row, so
/// the list stopped at the switch and the last row stayed half out of the
/// screen, its explanation unreadable (Android TV emulator, 12/2026).
void main() {
  late SharedPreferences prefs;
  late bool savedAnimations;
  late bool savedTv;

  setUp(() async {
    savedAnimations = uiAnimations;
    savedTv = tvUi;
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(prefs);
    final auth = AuthInterceptor()..setCredentials('jwt', 'p1');
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, auth, (_, __) async {}));
    getIt.registerFactory<SettingsCubit>(
        () => SettingsCubit(getIt<SettingsRepository>()));
  });

  tearDown(() {
    uiAnimations = savedAnimations;
    tvUi = savedTv;
  });

  Future<void> openPreferences(WidgetTester t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: PreferencesScreen()));
    await t.pumpAndSettle();
  }

  testWidgets('↓ to the end: the last row is all on the screen', (t) async {
    tvUi = true;
    await openPreferences(t);
    for (var i = 0; i < 20; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      // Every row on the way too, and the focus is the row's.
      final focus = FocusManager.instance.primaryFocus!;
      expect(focus.context!.findAncestorWidgetOfExactType<Switch>(), isNull);
      expect(focus.rect.bottom, lessThanOrEqualTo(540.01));
    }
    final last = t.getRect(find.byType(SettingsToggleRow).last);
    expect(FocusManager.instance.primaryFocus!.rect, last);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
