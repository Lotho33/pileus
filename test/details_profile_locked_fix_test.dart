// Regression (desktop + telefono, Details): un profilo bloccato da PIN
// lasciava la pagina Details su spinner infinito. Entrambe le schermate
// costruiscono il loro DetailsBloc a mano passingendo solo
// `onSessionExpired`; `DetailsBloc._onLoadDetails`, su `isProfileLocked(e)`,
// chiama il callback (assente → no-op) e poi `return` senza emettere alcuno
// stato. `MediaRepository.getDetails` — a differenza di updateProgress,
// removeFromContinueWatching e fetchContinueWatching — non passa l'errore da
// `_handledProfileLock`, quindi al bloc arriva grezzo: la pagina restava su
// `CircularProgressIndicator` per sempre, senza messaggio e senza rimbalzo
// sul selettore profili col dialog PIN. Solo la factory DI (`injection.dart`)
// cabla `onProfileLocked`, come già sistemato per la Home
// (`mobile_home_profile_locked_fix_test.dart`).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show ClientChannel, GrpcError, StatusCode;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart'
    hide ContinueWatchingItem;
import 'package:pileus/desktop/desktop_details_screen.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/mobile/mobile_details_screen.dart';

/// Ogni `getDetails` risponde come il server su un profilo protetto da PIN
/// il cui lease è stato revocato (identico a `errProfileLocked`, vedi
/// `grpc_errors.dart`'s `isProfileLocked`).
class _LockedDetailsRepo extends MediaRepository {
  _LockedDetailsRepo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  int detailsCalls = 0;

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
      {bool urgent = false, bool fresh = false}) {
    detailsCalls++;
    throw const GrpcError.custom(StatusCode.permissionDenied,
        'profilo protetto da PIN: inserisci il PIN per usarlo');
  }
}

/// Serve solo a `AuthBloc._onProfileLocked`, che rimbalza al selettore con
/// l'elenco dei profili locali (stesso approccio di `auth_bloc_test.dart`'s
/// `_ScriptedAuthRepository`: sottoclasse, niente mock package).
class _ProfilesAuthRepository extends AuthRepository {
  _ProfilesAuthRepository(super.prefs, super.client, super.interceptor);

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => [
        LocalProfile()
          ..profileId = 'p1'
          ..profileName = 'Farm'
          ..pinProtected = true,
      ];
}

/// Monta una Details screen reale con il repository bloccato e un AuthBloc
/// vivo, come fa la produzione (`dispatchProfileLocked` legge entrambi da
/// `getIt`). AuthBloc va costruito qui, nel corpo del test: uno Stato
/// subscribed fuori dalla zona fake-async non processa mai i suoi eventi.
Future<_LockedDetailsRepo> _mountDetails(WidgetTester tester, Widget screen,
    {Size size = const Size(1600, 1200)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final interceptor = AuthInterceptor()..setCredentials('jwt', 'p1');
  final repo = _LockedDetailsRepo(prefs);

  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerSingleton<MediaRepository>(repo);
  getIt.registerSingleton<AuthInterceptor>(interceptor);
  getIt.registerSingleton<AuthBloc>(
      AuthBloc(_ProfilesAuthRepository(
          prefs,
          AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
          interceptor)),
      dispose: (b) => b.close());
  addTearDown(getIt.reset);

  await tester.pumpWidget(MaterialApp.router(
    routerConfig: GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => screen),
    ]),
  ));
  // Il LoadDetailsEvent risponde PROFILE_LOCKED e AuthBloc processa
  // l'evento. Niente pumpAndSettle: la pagina ha animazioni che non si
  // fermano mai.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return repo;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'PROFILE_LOCKED su Details (desktop) rimbalza al selettore profili '
      'col PIN (AuthBloc avvisato)', (tester) async {
    final repo = await _mountDetails(
        tester, const DesktopDetailsScreen(pluginId: 'p', mediaId: 'm1'));

    expect(repo.detailsCalls, 1, reason: 'la richiesta non è mai partita');
    expect(getIt<AuthBloc>().state, isA<ProfileSelectionRequired>(),
        reason: 'il profilo bloccato non è mai segnalato ad AuthBloc: '
            'nessun rimbalzo al selettore, la pagina gira a vuoto');
    expect(
        (getIt<AuthBloc>().state as ProfileSelectionRequired)
            .openPinForProfileId,
        'p1');
  });

  testWidgets(
      'PROFILE_LOCKED su Details (telefono) rimbalza al selettore profili '
      'col PIN (AuthBloc avvisato)', (tester) async {
    final repo = await _mountDetails(
        tester, const MobileDetailsScreen(pluginId: 'p', mediaId: 'm1'),
        size: const Size(414, 894));

    expect(repo.detailsCalls, 1, reason: 'la richiesta non è mai partita');
    expect(getIt<AuthBloc>().state, isA<ProfileSelectionRequired>(),
        reason: 'il profilo bloccato non è mai segnalato ad AuthBloc: '
            'nessun rimbalzo al selettore, la pagina gira a vuoto');
    expect(
        (getIt<AuthBloc>().state as ProfileSelectionRequired)
            .openPinForProfileId,
        'p1');
  });
}
