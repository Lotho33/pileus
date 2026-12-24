import 'dart:convert';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/bloc/profile_management_state.dart';
import 'package:pileus/features/settings/presentation/profile_settings_screen.dart';
import 'package:pileus/shared/widgets/error_retry_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Impostazioni → Profilo when the active profile is gone from the local
/// cache: the screen used to keep the spinner up forever, because the
/// builder's `isLoading: state is! ProfileMgmtLoaded` treats every
/// non-loaded state — ProfileMgmtError included — as "still loading", and
/// its child branch rendered SizedBox.shrink() for all of them.
///
/// Real AuthRepository over seeded prefs, same harness as
/// profile_management_cubit_test.dart: getLocalProfiles()/getStoredSession()
/// are plain SharedPreferences reads, so the "profile deleted from another
/// device" case is just a cache that no longer holds the id.
AuthRepository _buildRepo(SharedPreferences prefs) => AuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), AuthInterceptor()),
      AuthInterceptor(),
    );

Future<void> _seedProfiles(SharedPreferences prefs, List<String> ids) async {
  final list = ids
      .map((id) => (LocalProfile()
            ..profileId = id
            ..profileName = 'Profile $id')
          .toJson())
      .toList();
  await prefs.setString('local_profiles', jsonEncode(list));
}

Future<void> _seedSession(SharedPreferences prefs,
    {String? lastActiveProfileId}) {
  final session = DeviceSession()
    ..deviceId = 'd1'
    ..deviceJwt = 'jwt'
    ..isAuthorized = true
    ..lastActiveProfileId = lastActiveProfileId;
  return DeviceSession.writeTo(prefs, session);
}

/// ProfileSettingsScreen.build reads exactly one thing off AuthBloc:
/// `state`'s activeProfileId (everything else is the ProfileManagementCubit
/// it then creates). Stubbing the getter is enough — running the real
/// AppStartedEvent handler to reach AuthenticatedState would drag in
/// MediaRepository/PluginBloc/ContinueWatchingBloc off getIt.
class _StubAuthBloc extends AuthBloc {
  _StubAuthBloc(this.activeProfileId) : super(getIt<AuthRepository>());

  final String activeProfileId;

  @override
  AuthState get state =>
      AuthenticatedState(jwt: 'jwt', activeProfileId: activeProfileId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late AuthRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    repo = _buildRepo(prefs);
    // The cubit resolves AuthRepository from getIt per call, and the screen
    // gets the cubit itself from getIt — production's injection.dart wiring.
    getIt.registerLazySingleton<AuthRepository>(() => repo);
    getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
  });

  tearDown(() async => getIt.reset());

  Future<void> mount(WidgetTester tester,
      {String activeProfileId = 'p1'}) async {
    final bloc = _StubAuthBloc(activeProfileId);
    addTearDown(bloc.close);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
      value: bloc,
      child: const MaterialApp(home: ProfileSettingsScreen()),
    ));
  }

  test(
      'an active profile id that is no longer in the local cache reaches '
      'ProfileMgmtError — the state the builder has no branch for', () async {
    // The profile was deleted from another device (or syncProfilesFromServer
    // rewrote the cache without it) while lastActiveProfileId still points
    // at it: 'p1' is loaded but only 'p2' is cached.
    await _seedProfiles(prefs, ['p2']);
    await _seedSession(prefs, lastActiveProfileId: 'p1');
    final cubit = ProfileManagementCubit();
    addTearDown(cubit.close);

    await cubit.load('p1');

    expect(cubit.state, const ProfileMgmtError('Profilo non trovato'));
  });

  testWidgets(
      'ProfileMgmtError renders an error view with the message and a retry '
      'button instead of an endless spinner', (tester) async {
    await _seedProfiles(prefs, ['p2']);
    await _seedSession(prefs, lastActiveProfileId: 'p1');
    await mount(tester);

    // No pumpAndSettle: before the fix the spinner never stops animating, so
    // settling would time out — and that is exactly the point being tested.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    // Still no form...
    expect(find.text('Nome'), findsNothing);
    expect(find.text('Elimina profilo'), findsNothing);
    // ...but the screen is no longer a dead end: the error is on screen,
    // permanently, with a way to retry. (Scoped to the error view so the
    // transient red SnackBar carrying the same text can't satisfy it.)
    expect(find.byType(ErrorRetryView), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(ErrorRetryView),
            matching: find.text('Profilo non trovato')),
        findsOneWidget);
    expect(find.text('Riprova'), findsOneWidget);
    // The header stays, so Back is still there — but it is no longer the
    // only way out.
    expect(find.text('Profilo'), findsOneWidget);
  });

  testWidgets(
      'the retry button reloads: the form appears once the profile '
      'is back in the cache', (tester) async {
    await _seedProfiles(prefs, ['p2']);
    await _seedSession(prefs, lastActiveProfileId: 'p1');
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ErrorRetryView), findsOneWidget);

    // Whatever brought the profile back (a re-sync, the other device's
    // deletion undone) — pressing Riprova has to pick it up.
    await _seedProfiles(prefs, ['p1', 'p2']);
    await tester.tap(find.text('Riprova'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(ErrorRetryView), findsNothing);
    expect(find.text('Nome'), findsOneWidget);
    expect(find.text('Profile p1'), findsOneWidget);
  });
}
