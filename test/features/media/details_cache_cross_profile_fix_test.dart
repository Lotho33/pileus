import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeClient implements MediaGrpcClient {
  // What getDetails answers right now: a DetailsResponse, or a Future the
  // test completes by hand to hold a call in flight.
  Object detailsAnswer = DetailsResponse(item: CatalogItem(id: 'm1'));
  final List<DetailsRequest> detailsRequests = [];
  final List<BrowseRequest> browseRequests = [];

  @override
  Future<BrowseResponse> browse(BrowseRequest request) async {
    browseRequests.add(request);
    return BrowseResponse(items: [CatalogItem(id: 'm1')]);
  }

  @override
  Future<DetailsResponse> getDetails(DetailsRequest request,
      {bool urgent = false}) async {
    detailsRequests.add(request);
    final a = detailsAnswer;
    if (a is Future<DetailsResponse>) return a;
    return a as DetailsResponse;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Details answers are per profile: a plugin orders/labels by the profile's
/// own language and plugin settings (the same reason getStreams is keyed by
/// profile). _detailsCache/_detailsInFlight were keyed `plugin|media` only,
/// and the profile switch (AuthBloc._onSelectProfile → setCredentials +
/// _resetHomePrefetchBlocs) rebuilds neither the client (so
/// _checkSessionClient clears nothing) nor the repository, leaving the
/// previous profile's plot/poster/vote on screen for the whole 5-minute TTL.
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

  DetailsResponse answer(String plot) => DetailsResponse(
      item: CatalogItem(id: 'm1', title: 'Titolo'),
      movie: MovieDetails(plot: plot));

  test(
      'a details read after a profile switch does not serve the other '
      'profile\'s cached answer', () async {
    client.detailsAnswer = answer('Trama di Titolo di A');
    final a = await repo.getDetails('movies', 'm1');
    expect(a.movie.plot, 'Trama di Titolo di A');
    expect(client.detailsRequests.length, 1);

    // Profile B, minutes later: same repository and same interceptor object,
    // exactly as AuthBloc.setCredentials updates it in place on a switch.
    interceptor.setCredentials('jwt-b', 'bella');
    client.detailsAnswer = answer('Trama di Titolo di B');

    final b = await repo.getDetails('movies', 'm1');
    expect(client.detailsRequests.length, 2,
        reason: 'B must not be served from A\'s details cache');
    expect(b.movie.plot, 'Trama di Titolo di B');
  });

  test(
      'a call in flight when the profile changes is not handed to the next '
      'profile', () async {
    final gate = Completer<DetailsResponse>();
    client.detailsAnswer = gate.future;

    // Background hero for profile A parks in the RequestGate queue.
    final aFuture = repo.getDetails('movies', 'm1');

    interceptor.setCredentials('jwt-b', 'bella');
    client.detailsAnswer = answer('Trama di Titolo di B');
    final bFuture = repo.getDetails('movies', 'm1');

    gate.complete(answer('Trama di Titolo di A'));
    expect((await aFuture).movie.plot, 'Trama di Titolo di A');
    final b = await bFuture;

    expect(client.detailsRequests.length, 2,
        reason: 'B must not join A\'s in-flight call');
    expect(b.movie.plot, 'Trama di Titolo di B');
  });

  test('contrast: browse(..., cache: true) is already profile-scoped',
      () async {
    await repo.browse('movies', 'root', 'movies', cache: true);
    interceptor.setCredentials('jwt-b', 'bella');
    await repo.browse('movies', 'root', 'movies', cache: true);
    expect(client.browseRequests.length, 2);
  });
}
