import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError, StatusCode;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart' show AuthGrpcClient;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/mobile/mobile_pairing_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted [AuthRepository] that keeps the pairing RPC in flight (the
/// returned future never completes until the test completes [gate]) — what a
/// server that accepts the connection but never answers does to the screen:
/// `_busy` stays true until the 20 s RPC deadline turns into an `AuthError`.
/// Same "subclass, don't mock" approach as the rest of the suite.
class _ScriptedPairingRepo extends AuthRepository {
  _ScriptedPairingRepo(super.prefs, super.client, super.interceptor);

  int authorizeDeviceCalls = 0;
  final Completer<DeviceSession> gate = Completer<DeviceSession>();

  @override
  Future<DeviceSession> authorizeDevice(String pin) {
    authorizeDeviceCalls++;
    return gate.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ScriptedPairingRepo repo;
  late AuthBloc bloc;

  // Built inside each test body, not in setUp: the gate's `Completer` has to
  // belong to the test's own zone, or completing it never resumes the bloc
  // handler and the pumpAndSettle that follows spins until its timeout.
  Future<void> registerFakes() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _ScriptedPairingRepo(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), AuthInterceptor()),
      AuthInterceptor(),
    );
    bloc = AuthBloc(repo);
    await getIt.reset();
    getIt.registerSingleton<AuthRepository>(repo);
    getIt.registerSingleton<AuthBloc>(bloc);
    // Not awaited: draining the bloc's queue can block on the still-pending
    // gate; close() cancels its timers synchronously.
    addTearDown(() {
      bloc.close();
    });
  }

  tearDown(() async {
    await getIt.reset();
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: MobilePairingScreen()));
    await tester.pump();
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), 'ABCD');
    await tester.tap(find.text('Conferma'));
    await tester.pump();
  }

  testWidgets(
      'a pairing RPC that never answers tells the user after a few seconds '
      'instead of leaving a silent 20 s spinner', (tester) async {
    await registerFakes();
    await pumpScreen(tester);

    await submit(tester);
    expect(repo.authorizeDeviceCalls, 1);
    // The spinner itself is intended; the defect is the silence that follows.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('non risponde'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    expect(find.textContaining('non risponde'), findsNothing);

    // Still pending past the hint threshold: the user gets told, and the
    // text points at the one escape the screen already offers.
    await tester.pump(const Duration(seconds: 4));
    expect(find.textContaining('non risponde'), findsOneWidget);
    expect(find.text('Cambia server'), findsOneWidget);

    // The hint is not permanent: it goes away with the real outcome.
    repo.gate.completeError(const GrpcError.deadlineExceeded('server appeso'));
    await tester.pumpAndSettle();
    expect(find.textContaining('non risponde'), findsNothing);
    expect(find.text('Server non raggiungibile. Controlla IP e porta.'),
        findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a pairing that fails quickly never shows the slow-server hint',
      (tester) async {
    await registerFakes();
    await pumpScreen(tester);

    await submit(tester);
    repo.gate
        .completeError(const GrpcError.custom(StatusCode.unavailable, 'gone'));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 30));
    expect(find.textContaining('non risponde'), findsNothing);
    expect(find.text('Server non raggiungibile. Controlla IP e porta.'),
        findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
