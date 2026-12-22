// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/theme/app_scale.dart';
import 'package:pileus/features/settings/bloc/settings_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/features/settings/presentation/preferences_screen.dart';
import 'package:pileus/shared/widgets/settings/settings_toggle_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preferenze → Interfaccia → "Animazioni (BETA)": flipping it moves the global
/// switch every animation reads, and the choice is kept for this device.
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
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: PreferencesScreen()));
    await t.pumpAndSettle();
  }

  /// The row is the last item of a long list, so the ListView has not built it
  /// yet: scroll to the end first (jumpTo — the switch is not what is under
  /// test here, and a zero-duration glide would not move it anyway).
  Future<SettingsToggleRow> animationsRow(WidgetTester t) async {
    final finder = find.byWidgetPredicate(_isAnimationsRow);
    for (var i = 0; i < 20 && finder.evaluate().isEmpty; i++) {
      final scrollable = find.descendant(
          of: find.byType(ListView), matching: find.byType(Scrollable));
      final position = t.state<ScrollableState>(scrollable).position;
      if (position.pixels >= position.maxScrollExtent) break;
      position.jumpTo(position.maxScrollExtent);
      await t.pump();
    }
    return t.widget<SettingsToggleRow>(finder);
  }

  testWidgets('the row is there, matching the stored state', (t) async {
    tvUi = true; // a TV build: off by default
    uiAnimations = false;
    await openPreferences(t);
    expect((await animationsRow(t)).value, isFalse);
    expect(find.text('INTERFACCIA'), findsOneWidget);
    expect(find.text('Animazioni (BETA)'), findsOneWidget);
  });

  testWidgets('flipping it off snaps the focus easing and is stored',
      (t) async {
    tvUi = false; // phone/desktop/web: on by default
    uiAnimations = true;
    await openPreferences(t);
    expect(AppScale.focusDuration, const Duration(milliseconds: 150));

    (await animationsRow(t)).onChanged(false);
    await t.pumpAndSettle();

    expect(uiAnimations, isFalse);
    expect(AppScale.focusDuration, Duration.zero);
    expect((await animationsRow(t)).value, isFalse);
    // Per-device storage: the same key the startup code reads back.
    expect(prefs.getBool('settings.uiAnimations'), isFalse);
    // Let the debounced profile-prefs push fire, as on a real device.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('flipping it back on restores the easing', (t) async {
    tvUi = false;
    // The row shows what is stored, which is what startup assigns to the
    // global: keep the two in step, as main_*.dart does.
    await prefs.setBool('settings.uiAnimations', false);
    uiAnimations = false;
    await openPreferences(t);
    expect((await animationsRow(t)).value, isFalse);

    (await animationsRow(t)).onChanged(true);
    await t.pumpAndSettle();

    expect(uiAnimations, isTrue);
    expect(AppScale.focusDuration, const Duration(milliseconds: 150));
    expect((await animationsRow(t)).value, isTrue);
    expect(prefs.getBool('settings.uiAnimations'), isTrue);
    await t.pump(const Duration(seconds: 1));
  });
}

bool _isAnimationsRow(Widget w) =>
    w is SettingsToggleRow && w.label == 'Animazioni (BETA)';
