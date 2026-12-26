import 'dart:async';

import 'package:fixnum/fixnum.dart' show Int64;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/remote/remote_control_screen.dart';

/// A TV playing a film, watched by the phone: the server holds every long
/// poll open (~25 s in the real one, up to the RPC's 35 s deadline) and only
/// answers when there is something new. Here the polls after the first never
/// answer, so an unbounded wait hangs forever.
class _FakeClient implements MediaGrpcClient {
  int polls = 0;
  int stops = 0;

  final state = RemotePlayerState(
    pluginId: 'plugin',
    mediaId: 'media-1',
    title: 'Un film',
    phase: RemotePlayerState_Phase.PLAYING,
    position: 600,
    duration: 3600,
  );

  @override
  Future<ListRemoteTargetsResponse> listRemoteTargets() async =>
      ListRemoteTargetsResponse(lan: true, targets: [
        RemoteTarget(deviceId: 'tv', label: 'Living', state: state),
      ]);

  @override
  Future<WatchRemoteStateResponse> watchRemoteState(
      String targetDeviceId, Int64 afterVersion) {
    polls++;
    // The screen's first poll answers at once with the state; every other
    // one stays open, like the real server's hold.
    if (polls == 1) {
      return Future.value(WatchRemoteStateResponse(
          online: true, state: state, version: Int64.ONE));
    }
    return Completer<WatchRemoteStateResponse>().future;
  }

  @override
  Future<SendRemoteCommandResponse> sendRemoteCommand(
      String targetDeviceId, RemoteCommand command) async {
    if (command.action == RemoteAction.REMOTE_STOP) stops++;
    return SendRemoteCommandResponse(delivered: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => getIt.reset());
  tearDown(() async => getIt.reset());

  /// Mounts the screen on the phone, with the film already playing on the TV,
  /// and returns the [extra] of the /player route it pushed (null: none yet).
  Future<(_FakeClient, List<Map<String, dynamic>?> Function())> pumpRemote(
      WidgetTester tester) async {
    final client = _FakeClient();
    final pushed = <Map<String, dynamic>?>[];
    getIt.registerSingleton<MediaGrpcClient>(client);
    // Tall surface: the chips sit under the TV's transport controls.
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp.router(
      routerConfig: GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const RemoteControlScreen()),
        GoRoute(
            path: '/player/:pluginId/:mediaId',
            builder: (_, s) {
              pushed.add(s.extra as Map<String, dynamic>?);
              return const SizedBox.shrink();
            }),
      ]),
    ));
    // initState → _refresh → _select → the first (answered) poll.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return (client, () => pushed);
  }

  final chip = find.widgetWithText(ActionChip, 'Guarda qui');

  testWidgets(
      '"Guarda qui" hands the film over at its 5 s cap, not when the '
      'server finally answers', (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final (_, extras) = await pumpRemote(tester);

    expect(find.text('Guarda qui'), findsOneWidget);
    tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump();

    // The TV never reports idle: the phone must not sit on the button for
    // the whole hold (25-35 s), it moves on at the 5 s cap.
    await tester.pump(const Duration(seconds: 4));
    expect(extras(), isEmpty);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(extras(), hasLength(1));
    expect(extras().first?['takeOver'], true);
    expect(extras().first?['streamId'], 'media-1');
  });

  testWidgets('"Guarda qui" stops the TV once and cannot be tapped twice',
      (tester) async {
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final (client, _) = await pumpRemote(tester);

    final polls = client.polls; // the screen's watch is parked on one
    tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump();

    // While it waits the chip is off: the phone answers the press instead of
    // looking dead.
    expect(tester.widget<ActionChip>(chip).onPressed, isNull);

    // A second press must not send REMOTE_STOP again nor open another poll.
    await tester.tap(chip);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();

    expect(client.stops, 1);
    // (the wait's own poll is the only one added on top of the screen's)
    expect(client.polls, polls + 1);
  });
}
