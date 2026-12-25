// Regression (Android TV system "Watch Next" row): leaving a profile never
// emptied the row the system home keeps.
//
// WatchNext.sync is the only thing that talks to the native half, and its
// only call site is ContinueWatchingBloc.onChange — i.e. a sync goes out only
// when a row is *loaded*. AuthBloc._resetHomePrefetchBlocs (logout, session
// expiry, profile switch, change server, forget device, profile locked)
// closes the bloc and sends nothing, so WatchNext.kt's own "gone from
// Continue Watching (… other profile)" delete never runs: on a shared TV the
// home keeps showing whoever watched last, until the next profile's first
// load happens to replace it.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/watch_next.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/continue_watching_event.dart';
import 'package:pileus/features/media/bloc/continue_watching_state.dart';
import 'package:pileus/features/media/data/continue_watching_item.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = 'pileus/watchnext';

const _episode = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'ep1',
  parentID: 'show',
  title: 'Pilota',
  showTitle: 'La serie',
  poster: '',
  progressTime: 10,
  totalTime: 100,
  seasonNumber: 1,
  episodeNumber: 1,
);
const _movie = ContinueWatchingItem(
  providerID: 'p',
  playableID: 'm1',
  parentID: '',
  title: 'Film',
  poster: '',
  progressTime: 60,
  totalTime: 2700,
);

/// Continue Watching as profile A left it. The disk snapshot stays empty
/// (mock prefs), so the load's only source is this list — exactly the row
/// that was mirrored into the system home.
class _SeededMediaRepository extends MediaRepository {
  _SeededMediaRepository(super.prefs, super.interceptor);

  /// What the profile watched. Distinct per test: WatchNext.sync deliberately
  /// does not resend an unchanged list, and `_lastKeys` outlives a test.
  List<ContinueWatchingItem> items = const [_episode, _movie];

  @override
  Future<List<ContinueWatchingItem>?> fetchContinueWatching(
          {int limit = 20, String? parentId, String? pluginId}) async =>
      items;

  @override
  void releasePlayback() {}
}

/// Only what AuthBloc's leave-the-profile handlers actually reach: the
/// LockProfile RPC (never allowed to block a logout) and the local cache.
class _ScriptedAuthRepository extends AuthRepository {
  _ScriptedAuthRepository(super.prefs, super.client, super.interceptor);

  @override
  Future<void> lockProfile(String profileId,
      {bool forgetDevice = false}) async {}

  @override
  Future<DeviceSession?> getStoredSession() async => DeviceSession()
    ..isAuthorized = true
    ..deviceJwt = 'jwt-device'
    ..lastActiveProfileId = 'anna';

  @override
  Future<List<LocalProfile>> getLocalProfiles() async => [
        LocalProfile()
          ..profileId = 'anna'
          ..profileName = 'Anna',
        LocalProfile()
          ..profileId = 'bella'
          ..profileName = 'Bella',
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late AuthInterceptor interceptor;
  late _SeededMediaRepository mediaRepo;
  final syncs = <List<Map<String, Object?>>>[];

  /// What the native side received, newest last.
  List<String> titlesOf(int i) => [for (final m in syncs[i]) '${m['title']}'];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    syncs.clear();
    WatchNext.enabledOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channel), (call) async {
      if (call.method == 'sync') {
        final args = call.arguments as Map<Object?, Object?>;
        // The codec hands the arguments back re-decoded.
        syncs.add([
          for (final e in args['items'] as List<Object?>)
            Map<String, Object?>.from(e as Map<Object?, Object?>),
        ]);
      }
      return null;
    });

    interceptor = AuthInterceptor();
    interceptor.setCredentials('jwt-device', 'anna');
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    mediaRepo = _SeededMediaRepository(prefs, interceptor);
    // _lockActiveProfile (logout/change server/…) reads the repository
    // straight off getIt, as production does.
    getIt.registerLazySingleton<MediaRepository>(() => mediaRepo);
    // Lazy, same as injection.dart: _resetHomePrefetchBlocs resets both.
    getIt.registerLazySingleton<PluginBloc>(() => PluginBloc(mediaRepo),
        dispose: (b) => b.close());
    getIt.registerLazySingleton<ContinueWatchingBloc>(
        () => ContinueWatchingBloc(mediaRepo),
        dispose: (b) => b.close());
  });

  tearDown(() async {
    WatchNext.enabledOverride = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(_channel), null);
    await getIt.reset();
  });

  /// Profile A's home loads its row: the system home gets its cards.
  Future<void> loadProfileARow(List<String> expectedTitles) async {
    final cw = getIt<ContinueWatchingBloc>();
    final loaded = cw.stream.firstWhere((s) => s is ContinueWatchingLoaded);
    cw.add(const LoadContinueWatchingEvent());
    await loaded;
    await Future<void>.delayed(Duration.zero);
    expect(syncs, hasLength(1), reason: 'the load mirrors the row');
    expect(titlesOf(0), expectedTitles);
  }

  AuthBloc buildAuthBloc() => AuthBloc(_ScriptedAuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
      interceptor));

  test('il logout svuota la riga "Continua a guardare" della TV', () async {
    await loadProfileARow(['La serie', 'Film']);

    final auth = buildAuthBloc();
    addTearDown(auth.close);
    final left = auth.stream.firstWhere((s) => s is DevicePairingRequired);
    auth.add(const LogoutEvent());
    await left;
    await Future<void>.delayed(Duration.zero);

    // Harness sanity: the logout really went through _resetHomePrefetchBlocs.
    expect(auth.state, isA<DevicePairingRequired>());
    // The system row holds no card of the profile that just logged out: a
    // sync with an empty list is what makes WatchNext.kt delete them.
    expect(syncs, hasLength(2), reason: 'leaving must empty the system row');
    expect(titlesOf(1), isEmpty);
  });

  test('il cambio profilo svuota la riga del profilo precedente', () async {
    // A different list: WatchNext.sync skips a list identical to the last one
    // it sent, and its `_lastKeys` survives the bloc reset.
    mediaRepo.items = const [_movie];
    await loadProfileARow(['Film']);

    final auth = buildAuthBloc();
    addTearDown(auth.close);
    final entered = auth.stream.firstWhere((s) => s is AuthenticatedState);
    auth.add(const SelectProfileEvent('bella'));
    await entered;
    await Future<void>.delayed(Duration.zero);

    expect(auth.state, isA<AuthenticatedState>());
    expect(syncs, hasLength(2),
        reason: 'Bella must not inherit Anna\'s cards on the TV home');
    expect(titlesOf(1), isEmpty);
  });
}
