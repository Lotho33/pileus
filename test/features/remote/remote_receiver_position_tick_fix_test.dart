import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show ReportRemoteStateResponse;
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/remote/remote_receiver.dart';

/// A server whose polls stay open (the real one holds them ~25 s) and never
/// answers: the only channel that brings the TV's playback to the phone is
/// `reportRemoteState`, so what it receives is what the phone can show.
class _FakeClient implements MediaGrpcClient {
  final reports = <RemotePlayerState>[];

  @override
  Future<PollRemoteResponse> pollRemote(PollRemoteRequest request) =>
      Completer<PollRemoteResponse>().future;

  @override
  Future<ReportRemoteStateResponse> reportRemoteState(
      RemotePlayerState state) async {
    reports.add(state);
    return ReportRemoteStateResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => getIt.reset());
  tearDown(() async => getIt.reset());

  // The player mounted on the TV, exactly as playback_screen/view.dart does
  // in initState (it is never re-attached when the app goes back).
  final control = RemotePlayerControl(
    state: () => RemotePlayerState(
      pluginId: 'plugin',
      mediaId: 'media-1',
      phase: RemotePlayerState_Phase.PLAYING,
      position: 600,
      duration: 3600,
    ),
    handle: (_) {},
  );

  testWidgets(
      'the 5 s position tick goes on after the app comes back to the '
      'foreground with the player still mounted', (tester) async {
    final client = _FakeClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
    final r = RemoteReceiver.instance;

    r.attachPlayer(control);
    r.start();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 5));
    }
    await tester.pump();
    // Control: while the app is on screen the phone does get the position.
    expect(client.reports, isNotEmpty);

    final before = client.reports.length;
    // Home on the TV remote, then Pileus opened again: the player is still
    // mounted, so attachPlayer() is not called a second time.
    r.stop();
    r.start();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 5));
    }
    await tester.pump();

    expect(client.reports.length - before, greaterThanOrEqualTo(2));
    expect(client.reports.last.mediaId, 'media-1');

    // No timer left behind: stop first, so detachPlayer()'s changed() is
    // already gated on the app not running.
    r.stop();
    r.detachPlayer(control);
  });
}
