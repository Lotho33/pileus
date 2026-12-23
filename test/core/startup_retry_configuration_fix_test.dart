// Regression: the «Riprova» button of the «Avvio non riuscito» screen ran
// only `getIt.reset()` → `configureDependencies()` → `runApp(PileusApp)`, so
// the whole session came up with `tvUi` / `isAndroidTv` / `lowPowerUi` still
// at their perf_profile defaults and with no `AppLifecycleReactor` observer
// attached: pointer/mouse plugin settings instead of the D-pad page on a TV,
// no Watch Next, and a 30 s poll + libmpv heartbeat that never paused in the
// background. `applyStartupConfiguration()` is what both startup paths now run.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/app_lifecycle.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/main.dart' show applyStartupConfiguration;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await getIt.reset();
    tvUi = false;
    isAndroidTv = false;
    lowPowerUi = false;
  });

  tearDown(() {
    // attach() arms a periodic wake timer: drop the ref so nothing is left
    // pending when the test ends.
    AppLifecycleReactor.instance.detach();
    tvUi = false;
    isAndroidTv = false;
    lowPowerUi = false;
  });

  Future<SettingsRepository> lowPowerSettings() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = SettingsRepository(prefs, AuthInterceptor(), (_, __) async {});
    await repo.setLowPowerMode(true);
    getIt.registerSingleton<SettingsRepository>(repo);
    return repo;
  }

  testWidgets(
      'il setup dopo un avvio fallito riattacca il lifecycle e '
      'riapplica il profilo TV', (WidgetTester tester) async {
    await lowPowerSettings();

    // Nothing configured yet: the perf_profile defaults.
    expect(tvUi, isFalse);
    expect(lowPowerUi, isFalse);
    // No observer attached → an OS lifecycle event never reaches the reactor,
    // so the plugin poll and the player heartbeat keep running backgrounded.
    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(AppLifecycleReactor.instance.state.value, AppLifecycleState.resumed);

    await tester.runAsync(applyStartupConfiguration);

    expect(tvUi, isTrue);
    expect(lowPowerUi, isTrue);
    expect(PaintingBinding.instance.imageCache.maximumSizeBytes, 40 << 20);

    // Now the reactor is a WidgetsBindingObserver: the background event lands
    // on it (which is what pauses the poll / gates the heartbeat).
    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(AppLifecycleReactor.instance.state.value, AppLifecycleState.paused);
  });
}
