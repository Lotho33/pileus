import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt, rebuildGrpcClients;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Regression: rebuildGrpcClients used to `await` each unregister before
// re-registering the replacement. Every await yields the event loop, so a
// concurrent getIt<T>() that landed mid-swap — the 30s catalog poll, the PIN
// dialogs, the SettingsRepository callback — hit a container where
// AuthGrpcClient/MediaGrpcClient/AuthRepository/MediaRepository was already
// unregistered but not yet re-registered, and threw "not registered" instead
// of resolving. The swap must not leave the container observably empty.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerLazySingleton<SharedPreferences>(() => prefs);
    getIt.registerLazySingleton<AuthInterceptor>(() => AuthInterceptor());
    // Pre-register the four types so rebuildGrpcClients has something to
    // swap. The factories are never invoked by this test.
    getIt.registerLazySingleton<AuthGrpcClient>(
        () => throw StateError('AuthGrpcClient is not resolved here'));
    getIt.registerLazySingleton<MediaGrpcClient>(
        () => throw StateError('MediaGrpcClient is not resolved here'));
    getIt.registerLazySingleton<AuthRepository>(
        () => throw StateError('AuthRepository is not resolved here'));
    getIt.registerLazySingleton<MediaRepository>(
        () => throw StateError('MediaRepository is not resolved here'));
  });

  tearDown(() async {
    await getIt.reset();
  });

  test('the DI container is never empty while rebuildGrpcClients swaps',
      () async {
    // Call without awaiting: on the buggy code the swap suspends at the first
    // `await unregister(...)` — which has already dropped AuthGrpcClient but
    // not re-registered it — handing the event loop to any concurrent caller.
    final swap = rebuildGrpcClients('127.0.0.1');
    final allStillRegistered = getIt.isRegistered<AuthGrpcClient>() &&
        getIt.isRegistered<MediaGrpcClient>() &&
        getIt.isRegistered<AuthRepository>() &&
        getIt.isRegistered<MediaRepository>();
    await swap;
    expect(allStillRegistered, isTrue,
        reason: 'a concurrent getIt<T>() must always resolve during the swap');
  });
}
