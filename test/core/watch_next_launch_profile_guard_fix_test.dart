// Regression (TV "Watch Next" deep link): a card opened from the Android TV
// home row landed straight in the player on top of the profile picker, and
// burned the launch when the app was still pre-login.
//
// Two halves of the same hole:
//  1. `_HomeViewState.initState()` installs a handler on
//     MethodChannel('pileus/watchnext') and `dispose()` never removed it, so
//     after "Cambia profilo" — or a ProfileLockedEvent bouncing the app to
//     `/profiles` — a card opened from the launcher still ran
//     `WatchNext.resumePending`. `authGuardRedirect` lets `/player` through
//     whenever the (device-level, profile-independent) JWT is set, which is
//     exactly the state where no profile has been picked and no PIN entered.
//  2. `resumePending` consumed the native launch (`takeLaunch`) before
//     looking at where the app is, so the same residual listener also ate the
//     launch on `/profiles` / `/pairing`, losing the title for good.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/watch_next.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';

const _channel = 'pileus/watchnext';

const _item = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'ep1',
  parentID: '',
  title: 'Pilota',
  poster: '',
  progressTime: 10,
  totalTime: 100,
);

class _Marker extends StatelessWidget {
  const _Marker(this.tag);
  final String tag;

  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: Text(tag)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GoRouter router;
  var takeLaunchCalls = 0;

  Future<void> mountApp(WidgetTester tester, String start) async {
    router = GoRouter(
      initialLocation: start,
      routes: [
        GoRoute(
            path: '/profiles', builder: (_, __) => const _Marker('/profiles')),
        GoRoute(path: '/home', builder: (_, __) => const _Marker('/home')),
        GoRoute(
            path: '/player/:pluginId/:mediaId',
            builder: (_, __) => const _Marker('/player')),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
  }

  /// The native side announcing "a Watch Next card was opened".
  Future<void> launchCard(WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      _channel,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('launch')),
      null,
    );
    await tester.pump();
    await tester.pumpAndSettle();
  }

  setUp(() {
    takeLaunchCalls = 0;
    WatchNext.enabledOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channel), (call) async {
      if (call.method == 'takeLaunch') {
        takeLaunchCalls++;
        return WatchNext.uriFor(_item);
      }
      return null;
    });
  });

  tearDown(() {
    WatchNext.unlisten();
    WatchNext.enabledOverride = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channel), null);
  });

  testWidgets(
      'un deep link Watch Next non apre il player sopra il selettore '
      'profilo', (tester) async {
    await mountApp(tester, '/profiles');
    WatchNext.listen(
        () => WatchNext.resumePending(router, () => const [_item]));

    await launchCard(tester);

    expect(find.text('/player'), findsNothing);
    expect(find.text('/profiles'), findsOneWidget);
    // Neither consumed: it stays pending on the native side for when the user
    // has picked — and unlocked — a profile.
    expect(takeLaunchCalls, 0);
  });

  testWidgets('il lancio non viene bruciato prima del login', (tester) async {
    await mountApp(tester, '/pairing');
    WatchNext.listen(
        () => WatchNext.resumePending(router, () => const [_item]));

    await launchCard(tester);

    expect(takeLaunchCalls, 0);
    expect(find.text('/player'), findsNothing);
  });

  testWidgets('un listener attachato riceve il lancio, unlisten() lo toglie',
      (tester) async {
    await mountApp(tester, '/home');
    WatchNext.listen(
        () => WatchNext.resumePending(router, () => const [_item]));

    // Past PlayerLaunchGuard's/TapGuard's cooldown, so this is the only push
    // the shared statics could swallow.
    await tester.pump(const Duration(seconds: 2));
    await launchCard(tester);
    // Harness sanity: while the handler is attached the launch does reach
    // Dart and resumes the title.
    expect(takeLaunchCalls, 1);
    expect(find.text('/player'), findsOneWidget);

    // What _HomeViewState.dispose() now does.
    WatchNext.unlisten();
    takeLaunchCalls = 0;
    await launchCard(tester);

    expect(takeLaunchCalls, 0);
  });
}
