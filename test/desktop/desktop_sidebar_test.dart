// Il menu del computer: i plugin sotto la voce aperta, il fondo sempre a
// portata anche con molti plugin e una finestra bassa.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/core/utils/media_type.dart';
import 'package:pileus/desktop/widgets/desktop_nav_rail.dart';
import 'package:pileus/desktop/widgets/desktop_sidebar.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:shared_preferences/shared_preferences.dart';

PluginInfo _plugin(String id, [String? capability]) => PluginInfo(
    pluginId: id, name: 'Plugin $id', isReady: true, capabilities: [if (capability != null) capability]);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance());
  });

  Future<void> show(WidgetTester tester, List<PluginInfo> plugins,
      {bool extended = true,
      double height = 900,
      ValueChanged<String>? onPlugin,
      ValueChanged<MediaKind>? onKind}) async {
    tester.view.physicalSize = Size(1440, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: Row(children: [
      DesktopSidebar(
        extended: extended,
        onToggleExtended: () {},
        section: DesktopSection.home,
        onSection: (_) {},
        plugins: plugins,
        active: plugins.firstOrNull,
        onKind: onKind ?? (_) {},
        onPlugin: onPlugin ?? (_) {},
        onProfile: () {},
      ),
    ])));
    await tester.pump();
  }

  testWidgets(
      'solo le categorie che il server ha, i plugin sotto quella aperta',
      (tester) async {
    final music = _plugin('m', 'music');
    expect(PluginKinds.of(music), MediaKind.music);
    String? plugin;
    MediaKind? kind;
    await show(tester, [_plugin('a'), _plugin('b'), music],
        onPlugin: (id) => plugin = id, onKind: (k) => kind = k);
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Musica'), findsOneWidget);
    expect(find.text('Podcast'), findsNothing);
    // One music plugin, and not the kind open: no list of it.
    expect(find.text('Plugin m'), findsNothing);
    await tester.tap(find.text('Plugin b'));
    await tester.tap(find.text('Musica'));
    expect(plugin, 'b');
    expect(kind, MediaKind.music);
  });

  for (final extended in [true, false]) {
    testWidgets(
        'molti plugin in una finestra bassa (${extended ? 'largo' : 'icone'})',
        (tester) async {
      await show(tester, [for (var i = 0; i < 20; i++) _plugin('$i')],
          extended: extended, height: 560);
      expect(tester.takeException(), isNull);
      for (final icon in [
        Icons.settings_remote_outlined,
        Icons.settings_outlined,
        Icons.person_outline_rounded
      ]) {
        expect(tester.getRect(find.byIcon(icon)).bottom, lessThan(560));
      }
      await tester.scrollUntilVisible(find.byIcon(Icons.download_rounded), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.byIcon(Icons.download_rounded).hitTestable(), findsOneWidget);
    });
  }
}
