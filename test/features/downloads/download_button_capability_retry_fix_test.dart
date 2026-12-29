// «Scarica» stayed hidden for the whole life of a screen after a single
// failed ListPlugins: the capability self-check runs once from initState and
// its catch stored the same value as the definitive "this plugin can't
// download", so a cold start before the link is up (or a server restarting)
// hid the affordance until the user left and re-entered the screen — with
// nothing telling them the download had become available. A failed call is
// "I hadn't managed to ask", not "the plugin can't download": the state has
// to stay "not verified yet" and be asked again.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show ListDownloadsResponse, PluginInfo;
import 'package:pileus/features/downloads/bloc/download_options_cubit.dart'
    show DownloadTarget;
import 'package:pileus/features/downloads/presentation/download_button.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Same "subclass Fake, override only what's called" approach as
/// downloaded_index_has_rework_fix_test.dart.
class _FlakyMediaRepository extends Fake implements MediaRepository {
  /// How many of the first ListPlugins answers fail before the server is back.
  int failures = 0;
  List<PluginInfo> plugins = const [];
  int listPluginsCalls = 0;

  @override
  Future<List<PluginInfo>> listPlugins() async {
    listPluginsCalls++;
    if (listPluginsCalls <= failures) {
      throw const GrpcError.unavailable('Error connecting: SocketException');
    }
    return plugins;
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse(downloads: const []);
}

PluginInfo _plugin({bool downloadable = true}) => PluginInfo(
      pluginId: 'example.movie',
      name: 'Example',
      capabilities: [if (downloadable) 'download'],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FlakyMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton(await SharedPreferences.getInstance());
    getIt.registerSingleton(AuthInterceptor());
    repo = _FlakyMediaRepository();
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async => getIt.reset());

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: DownloadButton(
          pluginId: 'example.movie',
          target: DownloadTarget(mediaId: 'movie-1', streamId: ''),
        ),
      ),
    ));
  }

  /// Advances the fake clock second by second, so any backoff timer fires.
  Future<void> settle(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Finder download() => find.byIcon(Icons.download_rounded);

  testWidgets('a healthy first answer shows «Scarica» straight away',
      (tester) async {
    repo.plugins = [_plugin()];

    await mount(tester);
    await tester.pump();

    expect(download(), findsOneWidget);
    expect(repo.listPluginsCalls, 1);
  });

  testWidgets('one failed ListPlugins does not hide «Scarica» for good',
      (tester) async {
    // Cold start: the first answer fails, the server is back right after.
    repo.failures = 1;
    repo.plugins = [_plugin()];

    await mount(tester);
    await tester.pump();
    expect(download(), findsNothing,
        reason: 'nothing to render while the capability is unverified');

    await settle(tester, 5);
    expect(repo.listPluginsCalls, greaterThan(1));
    expect(download(), findsOneWidget);

    // The retry stops once the plugin answered.
    final calls = repo.listPluginsCalls;
    await settle(tester, 60);
    expect(repo.listPluginsCalls, calls);
  });

  testWidgets('a plugin without the capability is not asked again',
      (tester) async {
    repo.plugins = [_plugin(downloadable: false)];

    await mount(tester);
    await settle(tester, 30);

    expect(download(), findsNothing,
        reason: 'the contract still needs the "download" capability');
    expect(repo.listPluginsCalls, 1);
  });

  testWidgets('a server that never answers stops retrying', (tester) async {
    repo.failures = 1 << 20;

    await mount(tester);
    await settle(tester, 60);
    final calls = repo.listPluginsCalls;
    expect(calls, greaterThan(1), reason: 'it does retry at least once');
    expect(download(), findsNothing);

    await settle(tester, 300);
    expect(repo.listPluginsCalls, calls,
        reason: 'a bounded backoff, not a poll that never ends');
  });
}
