import 'dart:async';

import 'package:fixnum/fixnum.dart' show Int64;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/remote/remote_control_screen.dart';

/// A TV that refused: the server answers DENIED for a minute (the hold),
/// both in the target list and in the watched state.
class _FakeClient implements MediaGrpcClient {
  int lists = 0;
  int polls = 0;

  @override
  Future<ListRemoteTargetsResponse> listRemoteTargets() async {
    lists++;
    return ListRemoteTargetsResponse(lan: true, targets: [
      RemoteTarget(
          deviceId: 'tv',
          label: 'Living',
          // Before the refusal the TV has not answered yet; during the
          // hold the list keeps reporting DENIED.
          access: lists > 1
              ? RemoteAccess.REMOTE_ACCESS_DENIED
              : RemoteAccess.REMOTE_ACCESS_UNSPECIFIED),
    ]);
  }

  @override
  Future<WatchRemoteStateResponse> watchRemoteState(
      String targetDeviceId, Int64 afterVersion) {
    polls++;
    // The first long poll brings the refusal; the following ones stay
    // open, like the real server.
    return polls == 1
        ? Future.value(WatchRemoteStateResponse(
            online: true,
            access: RemoteAccess.REMOTE_ACCESS_DENIED,
            version: Int64.ONE))
        : Completer<WatchRemoteStateResponse>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => getIt.reset());
  tearDown(() async => getIt.reset());

  testWidgets('"Aggiorna" on a DENIED TV drops the retry countdown',
      (tester) async {
    getIt.registerSingleton<MediaGrpcClient>(_FakeClient());

    await tester.pumpWidget(const MaterialApp(home: RemoteControlScreen()));
    await tester.pumpAndSettle();

    // The refusal holds "Riprova" off for a minute.
    expect(find.text('La TV ha rifiutato'), findsOneWidget);
    expect(find.text('Puoi riprovare tra un minuto.'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Riprova'))
            .onPressed,
        isNull);

    // "Aggiorna" reselects the same TV while the server hold is active:
    // the countdown must survive the refresh.
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Puoi riprovare tra un minuto.'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Riprova'))
            .onPressed,
        isNull);

    // (The countdown's 60 s expiry can't be pumped here: _retryWaiting
    // reads the real DateTime.now(), which fake async doesn't advance.)

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
