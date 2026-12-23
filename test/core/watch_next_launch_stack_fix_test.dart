// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/watch_next.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';

/// The row's channel (WatchNext._channel).
const _channel = MethodChannel('pileus/watchnext');

const _movieB = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'movieB',
  parentID: '',
  title: 'Film B',
  poster: '',
  progressTime: 30,
  totalTime: 3600,
);

/// Every player route torn down so far — a stacked player never gets here.
final _disposed = <String>[];

/// Stands in for PlaybackScreen: which title is on screen, and when its route
/// is really disposed (the engine and the heartbeat live for exactly that long).
class _FakePlayerScreen extends StatefulWidget {
  final String mediaId;

  const _FakePlayerScreen(this.mediaId);

  @override
  State<_FakePlayerScreen> createState() => _FakePlayerScreenState();
}

class _FakePlayerScreenState extends State<_FakePlayerScreen> {
  @override
  void dispose() {
    _disposed.add(widget.mediaId);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(child: Text('player:${widget.mediaId}')),
      );
}

/// Same route paths as core/router/app_router.dart, light pages.
GoRouter _router() => GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, __) => const Scaffold(body: Center(child: Text('home'))),
        ),
        GoRoute(
          path: '/player/:pluginId/:mediaId',
          builder: (_, s) => _FakePlayerScreen(s.pathParameters['mediaId']!),
        ),
      ],
    );

void main() {
  setUp(() {
    _disposed.clear();
    // The row only exists on an Android TV; the fake stands in for the gate.
    WatchNext.enabledOverride = true;
  });

  tearDown(() {
    WatchNext.enabledOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets(
      'a Watch Next card opened over a running player closes it instead of '
      'stacking a second one', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      // What MainActivity.onNewIntent leaves for the cold/warm start.
      if (call.method == 'takeLaunch') {
        return WatchNext.uriFor(_movieB);
      }
      return null;
    });

    final router = _router();
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    // Title A is playing: the stack the remote's Home button leaves behind
    // when a Watch Next card is picked from the system row.
    router.push('/player/p/movieA');
    await tester.pumpAndSettle();
    expect(find.text('player:movieA'), findsOneWidget);
    expect(_disposed, isEmpty);

    await WatchNext.resumePending(router, () => const [_movieB]);
    await tester.pumpAndSettle();

    expect(find.text('player:movieB'), findsOneWidget);
    // Title A must be gone, not sitting underneath (skipOffstage: false — an
    // offstage-covered route is still mounted): two engines and two
    // heartbeats fighting over the profile's playback lease on a 1 GB box.
    expect(find.text('player:movieA', skipOffstage: false), findsNothing);
    expect(_disposed, contains('movieA'));
    expect(
      router.routerDelegate.currentConfiguration.matches
          .map((m) => m.matchedLocation),
      ['/home', '/player/p/movieB'],
    );
  });
}
