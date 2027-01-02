// Regression: no mycelium implements GetPluginSettings, so the page of every
// plugin ended in «Impostazioni non caricate», with a «Riprova» that could
// never work. A server that doesn't know the call has no settings to give;
// any other failure stays one.
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show GetPluginSettingsResponse, MediaGrpcClient;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  _FakeClient(this.error);
  final GrpcError error;

  @override
  Future<GetPluginSettingsResponse> getPluginSettings(
          String pluginId, String profileId) async =>
      throw error;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<MediaRepository> repoFailingWith(GrpcError error) async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt.registerSingleton<MediaGrpcClient>(_FakeClient(error));
    return MediaRepository(
        await SharedPreferences.getInstance(), AuthInterceptor());
  }

  tearDown(getIt.reset);

  test('a server without the call: no settings', () async {
    final repo = await repoFailingWith(
        const GrpcError.unimplemented('unknown method GetPluginSettings'));
    expect(await repo.getPluginSettings('p1', ''), isEmpty);
  });

  test('a server that does not answer: still an error', () async {
    final repo = await repoFailingWith(const GrpcError.unavailable('down'));
    await expectLater(
        repo.getPluginSettings('p1', ''),
        throwsA(isA<GrpcError>()
            .having((e) => e.code, 'code', StatusCode.unavailable)));
  });
}
