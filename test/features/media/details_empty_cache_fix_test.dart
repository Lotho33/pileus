import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  // What getDetails answers: a DetailsResponse, or the error it throws.
  Object detailsAnswer = DetailsResponse(item: CatalogItem(id: 'm1'));
  final List<bool> detailsUrgent = [];
  int streamsCalls = 0;

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
      {bool urgent = false}) async {
    detailsUrgent.add(urgent);
    final a = detailsAnswer;
    if (a is DetailsResponse) return a;
    throw a;
  }

  @override
  Future<StreamsResponse> getStreams(StreamsRequest request) async {
    streamsCalls++;
    return StreamsResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late AuthInterceptor interceptor;
  late MediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    client = _FakeClient();
    getIt.registerSingleton<MediaGrpcClient>(client);
    interceptor = AuthInterceptor();
    repo = MediaRepository(await SharedPreferences.getInstance(), interceptor);
  });

  tearDown(() async => getIt.reset());

  test(
      'an empty details answer is not cached: urgent callers still reach '
      'the server', () async {
    // A plugin that isn't ready yet answers with a valid DetailsResponse
    // (item only, no details oneof) — the same pattern getStreams guards
    // against.

    // A background hero (non-urgent) reads it first, then the user opens
    // the details screen and retries.
    await repo.getDetails('movies', 'm1');
    await repo.getDetails('movies', 'm1', urgent: true);
    await repo.getDetails('movies', 'm1', urgent: true);

    // Without the fix the empty answer is cached for the whole TTL, so the
    // two urgent calls are served from cache and fire no RPC at all.
    expect(client.detailsUrgent, [false, true, true]);
    final r = await repo.getDetails('movies', 'm1');
    expect(r.hasMovie(), isFalse);
    expect(r.hasSeries(), isFalse);
  });

  test('a details answer WITH a payload is still cached', () async {
    client.detailsAnswer = DetailsResponse(
        item: CatalogItem(id: 'm1'), movie: MovieDetails(plot: 'p'));
    await repo.getDetails('movies', 'm1');
    final r = await repo.getDetails('movies', 'm1', urgent: true);
    expect(client.detailsUrgent, [false]); // urgent served from cache
    expect(r.hasMovie(), isTrue);
  });

  test('contrast: empty stream answers were never cached', () async {
    await repo.getStreams('movies', 'm1');
    await repo.getStreams('movies', 'm1');
    expect(client.streamsCalls, 2);
  });
}
