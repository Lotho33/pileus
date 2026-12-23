import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/core/grpc/generated/media.pb.dart' as pb
    show ContinueWatchingItem;
import 'package:pileus/features/media/bloc/continue_watching_bloc.dart';
import 'package:pileus/features/media/bloc/continue_watching_event.dart';
import 'package:pileus/features/media/bloc/continue_watching_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A removal the user confirmed must not be undone by a load whose server
/// answer predates the DeleteProgress still in flight. On TV the home fires
/// three reloads after leaving the player (home_view._onNav), so a removal
/// confirmed in those seconds is followed by a load anyway.
class _FakeClient implements MediaGrpcClient {
  final List<Completer<ContinueWatchingResponse>> gets = [];
  final List<Completer<DeleteProgressResponse>> deletes = [];
  int deleteCalls = 0;

  @override
  Future<ContinueWatchingResponse> getContinueWatching(
      ContinueWatchingRequest request) {
    final c = Completer<ContinueWatchingResponse>();
    gets.add(c);
    return c.future;
  }

  @override
  Future<DeleteProgressResponse> deleteProgress(DeleteProgressRequest request) {
    deleteCalls++;
    final c = Completer<DeleteProgressResponse>();
    deletes.add(c);
    return c.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late MediaRepository repo;

  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    repo = MediaRepository(prefs, interceptor);
  }

  tearDown(() async => getIt.reset());

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 10));

  ContinueWatchingResponse row(List<String> ids) =>
      ContinueWatchingResponse(items: [
        for (final id in ids)
          pb.ContinueWatchingItem(pluginId: 'a', mediaId: id, title: id),
      ]);

  List<String> ids(ContinueWatchingState s) =>
      (s as ContinueWatchingLoaded).items.map((i) => i.playableID).toList();

  /// The row on screen: both cards, loaded and settled.
  Future<({ContinueWatchingBloc bloc, List<ContinueWatchingState> states})>
      seededRow() async {
    final bloc = ContinueWatchingBloc(repo);
    final states = <ContinueWatchingState>[];
    bloc.stream.listen(states.add);
    bloc.add(const LoadContinueWatchingEvent());
    await settle();
    client.gets.last.complete(row(['a1', 'a2']));
    await settle();
    expect(ids(bloc.state), ['a1', 'a2']);
    return (bloc: bloc, states: states);
  }

  bool resurrected(List<ContinueWatchingState> states) => states.any((s) =>
      s is ContinueWatchingLoaded && s.items.any((i) => i.playableID == 'a1'));

  test('a load already in flight cannot bring the removed card back', () async {
    await start();
    final seeded = await seededRow();
    final bloc = seeded.bloc;
    final states = seeded.states;

    // The home reloads: the request is out, the server has not answered.
    bloc.add(const LoadContinueWatchingEvent());
    await settle();
    expect(client.gets, hasLength(2));

    // The user holds the card and confirms "Rimuovi": the card goes at once,
    // the delete is still in flight.
    bloc.add(const RemoveContinueWatchingEvent('a', 'a1'));
    await settle();
    expect(client.deletes, hasLength(1));
    expect(ids(bloc.state), ['a2']);
    final mark = states.length;

    // The stale answer lands: the server list predates the delete.
    client.gets.last.complete(row(['a1', 'a2']));
    await settle();
    expect(resurrected(states.sublist(mark)), isFalse,
        reason: 'the removal was undone by the reload');
    expect(ids(bloc.state), ['a2']);

    // The delete succeeds: nothing resurrects the card afterwards.
    client.deletes.last.complete(DeleteProgressResponse());
    await settle();
    expect(client.deleteCalls, 1);
    expect(resurrected(states.sublist(mark)), isFalse);
    expect(ids(bloc.state), ['a2']);
    await bloc.close();
  });

  test('a reload while the delete is still in flight keeps the card out',
      () async {
    await start();
    final seeded = await seededRow();
    final bloc = seeded.bloc;
    final states = seeded.states;

    // Slow delete (held) and, seconds later, the home's 4000 ms reload.
    bloc.add(const RemoveContinueWatchingEvent('a', 'a1'));
    await settle();
    expect(client.deletes, hasLength(1));
    bloc.add(const LoadContinueWatchingEvent());
    await settle();
    expect(ids(bloc.state), ['a2']);
    final mark = states.length;

    // The server has not committed the delete yet.
    client.gets.last.complete(row(['a1', 'a2']));
    await settle();
    expect(resurrected(states.sublist(mark)), isFalse,
        reason: 'the removal was undone by the reload');
    expect(ids(bloc.state), ['a2']);

    client.deletes.last.complete(DeleteProgressResponse());
    await settle();
    expect(resurrected(states.sublist(mark)), isFalse);
    expect(ids(bloc.state), ['a2']);
    await bloc.close();
  });

  test('once the removal has settled a later load follows the server again',
      () async {
    await start();
    final seeded = await seededRow();
    final bloc = seeded.bloc;

    bloc.add(const RemoveContinueWatchingEvent('a', 'a1'));
    await settle();
    client.deletes.last.complete(DeleteProgressResponse());
    await settle();
    expect(ids(bloc.state), ['a2']);

    // Title watched again: the row is back on the server, and the row here
    // must show it (the filter is only for removals still in flight).
    bloc.add(const LoadContinueWatchingEvent());
    await settle();
    client.gets.last.complete(row(['a1', 'a2']));
    await settle();
    expect(ids(bloc.state), ['a1', 'a2']);
    await bloc.close();
  });
}
