import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart'
    show AuthGrpcClient, SetProfilePinResponse;
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/auth/presentation/widgets/profile_pin_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted [AuthRepository] that records every [AuthRepository.setProfilePin]
/// call and keeps the RPC "in flight" (the returned future never completes
/// until the test completes [gate]) — the exact state a slow TV network puts
/// the wizard in while `SetProfilePin` is still pending. Same "subclass, don't
/// mock" approach as the rest of the suite.
class _ScriptedPinRepo extends AuthRepository {
  _ScriptedPinRepo(super.prefs, super.client, super.interceptor);

  int setProfilePinCalls = 0;
  final Completer<SetProfilePinResponse> gate =
      Completer<SetProfilePinResponse>();

  @override
  Future<SetProfilePinResponse> setProfilePin(
    String profileId, {
    String currentPin = '',
    String newPin = '',
  }) async {
    setProfilePinCalls++;
    return gate.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late _ScriptedPinRepo repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    repo = _ScriptedPinRepo(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), AuthInterceptor()),
      AuthInterceptor(),
    );
    await getIt.reset();
    getIt.registerSingleton<AuthRepository>(repo);
  });

  tearDown(() async {
    await getIt.reset();
  });

  // The PIN wizard is driven entirely through the on-screen keyboard (a TV
  // has no physical keyboard), so the test taps the numeric keys and the
  // «Invio» key exactly like a remote would. Digits 1/3/5/7 are used because
  // 4 and 8 only ever appear in the client-side length error string.
  Future<void> typePin(WidgetTester tester, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(find.text(d));
      await tester.pump();
    }
  }

  Future<void> pressEnter(WidgetTester tester) async {
    await tester.tap(find.text('Invio'));
    await tester.pump();
  }

  Future<BuildContext> pumpHost(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        ctx = context;
        return const Scaffold(body: SizedBox.shrink());
      }),
    ));
    return ctx;
  }

  testWidgets(
      'remove mode: two «Invio» presses on the same step issue a single '
      'SetProfilePin RPC while the first is still in flight', (tester) async {
    final ctx = await pumpHost(tester);
    unawaited(showPinRemoveDialog(ctx, profileId: 'p1'));
    await tester.pumpAndSettle();

    await typePin(tester, '1357');
    await pressEnter(tester); // first «Invio» -> _submit(), RPC in flight
    expect(repo.setProfilePinCalls, 1);

    await pressEnter(tester); // second «Invio» on the same step
    await tester.pump();

    // Without the re-entry guard in _PinSetupDialogState._submit() this is 2.
    expect(repo.setProfilePinCalls, 1);
  });

  testWidgets(
      'change mode (current -> new -> confirm): two «Invio» presses on the '
      'confirm step issue a single SetProfilePin RPC while the first is still '
      'in flight', (tester) async {
    final ctx = await pumpHost(tester);
    unawaited(showPinSetupDialog(ctx, profileId: 'p1', hasExistingPin: true));
    await tester.pumpAndSettle();

    await typePin(tester, '1357');
    await pressEnter(tester); // current -> newPin
    await typePin(tester, '1357');
    await pressEnter(tester); // newPin -> confirm
    expect(repo.setProfilePinCalls, 0);

    await typePin(tester, '1357');
    await pressEnter(tester); // confirm -> _submit(), RPC in flight
    expect(repo.setProfilePinCalls, 1);

    await pressEnter(tester); // second «Invio» on the confirm step
    await tester.pump();

    // Without the re-entry guard in _PinSetupDialogState._submit() this is 2.
    expect(repo.setProfilePinCalls, 1);
  });
}
