import 'dart:convert';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/shared/utils/back_dispatch.dart';
import 'package:pileus/shared/widgets/settings/plugin_reorder_dialog.dart';

const _names = ['Alpha', 'Bravo', 'Charlie'];

List<PluginInfo> _plugins() => [
      for (final n in _names) PluginInfo(pluginId: n, name: n),
    ];

/// Row order as rendered, top to bottom.
List<String> _renderedOrder(WidgetTester tester) {
  final rows = <MapEntry<String, double>>[
    for (final n in _names) MapEntry(n, tester.getTopLeft(find.text(n)).dy),
  ]..sort((a, b) => a.value.compareTo(b.value));
  return [for (final r in rows) r.key];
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

void main() {
  testWidgets(
      'AUDIT reorder: Back while grabbed cancels the drag and leaves the '
      'dialog open', (tester) async {
    // The dedup window is Android-only (back_dispatch.dart), so the two-path
    // echo only exists under this override.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final proxy = _PlatformBackProxy();
    WidgetsBinding.instance.addObserver(proxy);
    addTearDown(() => WidgetsBinding.instance.removeObserver(proxy));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => PluginReorderDialog(plugins: _plugins()),
            ),
            child: const Text('apri'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle();
    await tester.pump(); // the post-frame requestFocus() on the list

    expect(find.text('Riordina plugin'), findsOneWidget);
    expect(_renderedOrder(tester), _names);

    // Grab the first row, then move it down one slot.
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(_renderedOrder(tester), ['Bravo', 'Alpha', 'Charlie']);

    // Back cancels the drag (goBack has no physical-key mapping in
    // flutter_test, so Escape drives the same handler).
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_renderedOrder(tester), _names,
        reason: 'Back while grabbed must restore the pre-grab order');

    // The very same press now arrives on the platform path: it must be seen
    // as the echo of the press the list already handled, so the Router must
    // not pop the dialog out from under the user.
    await _pressBackOnPlatformPath(tester);
    await tester.pumpAndSettle();
    expect(find.text('Riordina plugin'), findsOneWidget,
        reason: 'Back while grabbed must cancel the drag, not close the '
            'dialog and drop the user out of the reorder screen');

    // A later, deliberate Back still closes it: the gate must not swallow
    // every press, only the echo of this one.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 350)));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Riordina plugin'), findsNothing,
        reason: 'a deliberate second Back must still close the dialog');
  });
}
