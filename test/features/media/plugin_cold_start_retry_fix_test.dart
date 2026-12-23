import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_event.dart';
import 'package:pileus/features/media/bloc/plugin_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Cold start with the server unreachable AND no snapshot on disk: PluginBloc
/// emits PluginError and stops there, so the home stays on the error screen
/// for the whole session even once the server is back — the from-disk branch
/// right above it arms both the poll and the 10 s offline retry instead.
class _FakeClient implements MediaGrpcClient {
  Object plugins = const GrpcError.unavailable();
  int calls = 0;

  @override
  Future<PluginListResponse> listPlugins() async {
    calls++;
    final p = plugins;
    if (p is PluginListResponse) return p;
    throw p;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late AuthInterceptor interceptor;
  late SharedPreferences prefs;
  late MediaRepository repo;

  // Empty prefs on purpose: no __plugins_snapshot__ row, i.e. the first ever
  // launch (or right after «Cambia server») with nothing to fall back on.
  Future<void> start() async {
    SharedPreferences.setMockInitialValues(const {});
    prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    repo = MediaRepository(prefs, interceptor);
  }

  tearDown(() async => getIt.reset());

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  test(
      'cold start, no snapshot: the error screen clears once the server is '
      'back, without pressing "Riprova"', () async {
    await start();
    final bloc = PluginBloc(repo);
    bloc.add(const LoadPluginsEvent());
    await settle();
    expect(bloc.state, isA<PluginError>());
    final afterFailure = client.calls;

    // NAS back on the network. Nobody taps anything: the bloc has to retry
    // on its own (_offlineRetry is 10 s, the poll 30 s).
    client.plugins = PluginListResponse(plugins: [
      PluginInfo(pluginId: 'a', name: 'A'),
    ]);
    await Future<void>.delayed(const Duration(seconds: 11));

    expect(client.calls, greaterThan(afterFailure),
        reason: 'no retry was armed after PluginError');
    expect(bloc.state, isA<PluginsLoaded>());
    expect((bloc.state as PluginsLoaded).plugins.single.pluginId, 'a');
    await bloc.close();
  });

  test('a changed certificate is still not retried', () async {
    await start();
    client.plugins =
        StateError('HandshakeException: CERTIFICATE_VERIFY_FAILED');
    final bloc = PluginBloc(repo);
    bloc.add(const LoadPluginsEvent());
    await settle();
    expect(bloc.state, isA<PluginError>());
    expect((bloc.state as PluginError).certMismatch, isTrue);
    final afterFailure = client.calls;

    client.plugins = PluginListResponse(plugins: [
      PluginInfo(pluginId: 'a', name: 'A'),
    ]);
    await Future<void>.delayed(const Duration(seconds: 11));

    // Only the error screen can say what to do about a new fingerprint.
    expect(bloc.state, isA<PluginError>());
    expect(client.calls, afterFailure);
    await bloc.close();
  });
}
