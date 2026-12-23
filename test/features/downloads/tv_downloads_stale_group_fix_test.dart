// Regression test for the reported problem on the TV "Download" page: the
// series the user opened is cached in `_ViewState._open` and never
// reconciled with the polled list. When the server drops that series — its
// last episode deleted here, or on another device — the header keeps the
// series title next to the "Nessun download" body, and the first Back press
// is spent re-closing a group that no longer exists instead of leaving the
// page.
//
// Why the first Back was consumed — and why consumeBackEvent() stays as it
// is:
//
//  consumeBackEvent() (lib/shared/utils/back_dispatch.dart) is the one-shot
//  gate: one physical Back/Esc press is granted to exactly one handler, so
//  the same press cannot close a group *and* pop the route *and* be echoed
//  by Android's second path. Removing it would make "Back acts twice", so
//  the fix must not touch it.
//
//  The press in this scenario is granted and then spent on the wrong thing.
//  The header arrow (TvBackButton, lib/shared/widgets/tv_back_button.dart)
//  is itself a TvFocusable whose onEsc is `_back` directly — no nested
//  consumeBackEvent() — so the gate hands this press to `_back()`. `_back()`
//  then reads a stale `_open` (the series the poll removed) and uses the
//  press to "close the series": setState(() => _open = null), no pop. One
//  press = one action, so that same press is already spent for the other
//  Back paths too (main.dart's didPopRoute / endWebBackPress see the flag
//  taken and report "handled, don't pop"): the page stays open, the header
//  just quietly changes back to "Download", and the user has to press Back
//  again — outside the 300 ms dedup window, or that second press is itself
//  swallowed as the echo of the first.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/presentation/tv_downloads_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/shared/widgets/settings/settings_header.dart';
import 'package:pileus/shared/widgets/settings/settings_nav_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted [MediaRepository] — same "subclass, override only what's called"
/// approach as batch_resolve_failure_fix_test.dart's. [downloads] is what
/// the poll reports; emptying it is the "the server dropped the series".
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor);

  List<DownloadInfo> downloads = [_serie()];

  @override
  Future<ListDownloadsResponse> listDownloads() async =>
      ListDownloadsResponse(downloads: downloads);
}

DownloadInfo _serie() => DownloadInfo(
      downloadId: 'd1',
      pluginId: 'p1',
      parentId: 'series1',
      mediaId: 'ep1',
      title: 'Alpha S01E01',
      seriesTitle: 'Serie Alpha',
      seasonNumber: 1,
      episodeNumber: 1,
      status: 'completed',
    );

/// The page pushed under GoRouter, exactly as the app routes it, so that
/// `context.pop()` has a route below it to return to.
Future<GoRouter> _pumpPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
          path: '/',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('root')))),
      GoRoute(
          path: '/downloads', builder: (_, __) => const TvDownloadsScreen()),
    ],
  );
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  router.push('/downloads');
  // No pumpAndSettle past this point: the page polls every 3 s and would
  // keep scheduling frames forever.
  await tester.pumpAndSettle();
  return router;
}

/// Real time, outside the gate's 300 ms window: the last press of the
/// previous test left a timestamp in back_dispatch.dart's module state.
Future<void> _outsideDedupWindow(WidgetTester tester) => tester
    .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 350)));

/// The header arrow is the autofocus target and the only Back handler on
/// this page that is not pre-consumed by a nested gate (see the file
/// comment); focusing it makes the Back press reach `_back()` deterministically.
Future<void> _focusHeaderBack(WidgetTester tester) async {
  tester
      .widget<SettingsHeader>(find.byType(SettingsHeader))
      .focusNode
      .requestFocus();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ScriptedMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
    getIt.registerSingleton<SharedPreferences>(prefs);
  });

  tearDown(() async {
    getIt.reset();
  });

  testWidgets('the header drops a series the poll removed', (tester) async {
    await _pumpPage(tester);
    expect(find.widgetWithText(SettingsNavRow, 'Serie Alpha'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsNavRow, 'Serie Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Serie Alpha'), findsOneWidget); // the header title

    // The last episode is gone server-side; the 3 s poll reports it.
    repo.downloads = [];
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(find.text('Nessun download'), findsOneWidget);
    // The title must not keep naming a series that is no longer on screen.
    expect(find.text('Serie Alpha'), findsNothing);
    expect(find.text('Download'), findsOneWidget);
  });

  testWidgets('the first Back leaves the page once the open series is gone',
      (tester) async {
    await _pumpPage(tester);
    await tester.tap(find.widgetWithText(SettingsNavRow, 'Serie Alpha'));
    await tester.pumpAndSettle();

    repo.downloads = [];
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('Nessun download'), findsOneWidget);

    await _focusHeaderBack(tester);
    await _outsideDedupWindow(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600)); // pop transition

    // Before the fix this press only re-closed the phantom series: the page
    // was still open and a *second* press was needed to leave it.
    expect(find.text('root'), findsOneWidget);
  });

  testWidgets(
      'CONTROL: with the series still on the server Back closes it first',
      (tester) async {
    await _pumpPage(tester);
    await tester.tap(find.widgetWithText(SettingsNavRow, 'Serie Alpha'));
    await tester.pumpAndSettle();

    await _focusHeaderBack(tester);
    await _outsideDedupWindow(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    // Still on the page, back on the list of series (unchanged behaviour).
    expect(find.text('root'), findsNothing);
    expect(find.text('Download'), findsOneWidget);
    expect(find.widgetWithText(SettingsNavRow, 'Serie Alpha'), findsOneWidget);
  });
}
