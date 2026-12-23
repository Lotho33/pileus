// One Android TV Back press on MediaDetailsPopup closed *two* screens: the
// bottom bar's raw Focus.onKeyEvent called Navigator.pop() on escape/goBack
// (also on KeyRepeatEvent) without going through the consumeBackEvent() gate,
// so the very same press arriving on the platform path (Activity.onBackPressed
// → System.popRoute → main.dart's didPopRoute) was not seen as an echo and
// popped the route underneath too — /details dropped the user back to /home.
// The gate now spends the press on the bar, and a held Back no longer repeats.
import 'dart:convert';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, DetailsResponse;
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/media/presentation/widgets/media_details_popup.dart';
import 'package:pileus/shared/utils/back_dispatch.dart';

/// The popup only needs GetDetails to resolve.
class _FakeRepo implements MediaRepository {
  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(item: CatalogItem(id: 'm-1', title: 'Dune'));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The second path one physical Back press takes on Android TV:
/// `Activity.onBackPressed` → `System.popRoute` → `didPopRoute`. Mirrors
/// lib/main.dart's own observer, which lets the Router pop only when no
/// key-path handler already acted on this same press.
class _PlatformBackProxy extends WidgetsBindingObserver {
  @override
  Future<bool> didPopRoute() async => !consumeBackEvent();
}

Future<void> _pressBackOnPlatformPath(WidgetTester tester) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
    SystemChannels.navigation.name,
    ByteData.sublistView(
        Uint8List.fromList(utf8.encode('{"method":"popRoute"}'))),
    null,
  );
}

/// ScrollEdgeFade is unhappy on the frames before the popup's scroll view has
/// a size: it reads `ScrollPosition.maxScrollExtent` while it is still null,
/// and its fade `Column` overflows. Both are pre-existing warts of
/// details_common.dart in a widget test, not what this test is about, so they
/// are drained; anything else is asserted on.
void _drainLayoutWart(WidgetTester tester) {
  for (var i = 0; i < 4; i++) {
    final dynamic e = tester.takeException();
    if (e == null) return;
    expect(
      e is TypeError ||
          (e is FlutterError &&
              e.message.startsWith('A RenderFlex overflowed')) ||
          // flutter_test folds a second un-taken exception into this string.
          (e is String && e.startsWith('Multiple exceptions')),
      isTrue,
      reason: 'unexpected exception while opening the popup: $e',
    );
  }
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  _drainLayoutWart(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'AUDIT details popup: one Back closes the popup, not the page below',
      (tester) async {
    // A TV surface: the popup's insets/paddings are scaled off the screen
    // height and overflow the 800x600 default.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // The dedup window is Android-only (back_dispatch.dart), so the two-path
    // echo only exists under this override.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    await getIt.reset();
    getIt.registerSingleton<MediaRepository>(_FakeRepo());
    addTearDown(() => getIt.reset());

    final proxy = _PlatformBackProxy();
    WidgetsBinding.instance.addObserver(proxy);
    addTearDown(() => WidgetsBinding.instance.removeObserver(proxy));

    // /details with the "Dettagli" popup open on top of it.
    await tester.pumpWidget(MaterialApp(
      initialRoute: '/',
      routes: {
        '/': (_) => const Scaffold(body: Center(child: Text('HOME'))),
        '/details': (_) =>
            const Scaffold(body: Center(child: Text('DETTAGLI'))),
      },
    ));
    Navigator.of(tester.element(find.text('HOME'))).pushNamed('/details');
    await tester.pumpAndSettle();
    showDialog<void>(
      context: tester.element(find.text('DETTAGLI')),
      builder: (_) => MediaDetailsPopup(
        pluginId: 'plugin-1',
        item: CatalogItem(id: 'm-1', title: 'Dune'),
      ),
    );
    _drainLayoutWart(tester);
    await _pump(tester); // the fake GetDetails resolves, content mounts
    await _pump(tester);
    await tester.pumpAndSettle();
    _drainLayoutWart(tester);
    await _pump(tester); // the post-frame requestFocus() on the bottom bar
    expect(find.text('CHIUDI'), findsOneWidget);

    // Back: goBack has no physical-key mapping in flutter_test, so Escape
    // drives the same handler.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('CHIUDI'), findsNothing,
        reason: 'one Back must close the popup');

    // The very same press now arrives on the platform path: it must be seen as
    // the echo of the press the bar already handled, so it must not pop the
    // route underneath as well.
    await _pressBackOnPlatformPath(tester);
    await tester.pumpAndSettle();
    expect(find.text('DETTAGLI'), findsOneWidget,
        reason: 'one Back must not also close /details');

    // A later, deliberate Back still pops: the gate must only swallow the echo
    // of this press, not every press.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 350)));
    await _pressBackOnPlatformPath(tester);
    await tester.pumpAndSettle();
    expect(find.text('HOME'), findsOneWidget,
        reason: 'a deliberate second Back must still pop /details');
  });
}
