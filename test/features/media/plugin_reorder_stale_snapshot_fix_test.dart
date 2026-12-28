// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Also re-exports package:bloc (Bloc, BlocBase, BlocObserver).
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/features/media/bloc/plugin_bloc.dart';
import 'package:pileus/features/media/bloc/plugin_event.dart';
import 'package:pileus/features/media/bloc/plugin_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/shared/widgets/settings/plugin_reorder_dialog.dart';

const _names = ['Alpha', 'Bravo', 'Charlie'];

List<PluginInfo> _plugins(List<String> names) =>
    [for (final n in names) PluginInfo(pluginId: n, name: n)];

/// Row order as rendered inside the dialog, top to bottom.
List<String> _dialogOrder(WidgetTester tester, List<String> names) {
  final rows = <MapEntry<String, double>>[
    for (final n in names) MapEntry(n, tester.getTopLeft(find.text(n)).dy),
  ]..sort((a, b) => a.value.compareTo(b.value));
  return [for (final r in rows) r.key];
}

class _FakeRepo implements MediaRepository {
  /// Every order the server was asked to persist, in write order.
  final List<List<String>> savedOrders = [];

  /// What the server answers today. Changed mid-test to mimic the 30 s poll
  /// coming back with a different list.
  List<PluginInfo> server;

  _FakeRepo(this.server);

  @override
  Future<List<PluginInfo>> listPlugins() async => List.of(server);

  @override
  Future<List<PluginInfo>?> cachedPlugins() async => null;

  @override
  Future<void> savePluginOrder(List<String> pluginIds) async =>
      savedOrders.add(List.of(pluginIds));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unused: ${invocation.memberName}');
}

class _QuietObserver extends BlocObserver {}

class _ErrorObserver extends BlocObserver {
  final List<Object> errors = [];

  @override
  void onError(BlocBase<dynamic> bloc, Object error, StackTrace stackTrace) {
    errors.add(error);
    super.onError(bloc, error, stackTrace);
  }
}

/// Opens the reorder dialog exactly the way
/// settings_plugins_screen.dart does — `PluginReorderDialog(plugins:
/// state.plugins)` inside a `BlocProvider.value` — after a first
/// [RefreshPluginsEvent] has filled the state (the same handler the 30 s
/// poll timer fires; going through the event instead of the timer keeps the
/// test free of a pending periodic Timer).
Future<PluginBloc> _openDialog(WidgetTester tester, _FakeRepo repo) async {
  final bloc = PluginBloc(repo);
  await tester.pumpWidget(MaterialApp(
    home: BlocProvider.value(
      value: bloc,
      child: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => BlocProvider.value(
                value: bloc,
                child: PluginReorderDialog(
                    plugins: (bloc.state as PluginsLoaded).plugins),
              ),
            ),
            child: const Text('apri'),
          ),
        ),
      ),
    ),
  ));
  bloc.add(const RefreshPluginsEvent());
  await tester.pumpAndSettle();
  await tester.tap(find.text('apri'));
  await tester.pumpAndSettle();
  await tester.pump(); // the post-frame requestFocus() on the list
  expect(find.text('Riordina plugin'), findsOneWidget);
  return bloc;
}

Future<void> _grabFirstAndStepDown(WidgetTester tester, int steps) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.select); // grab row 0
  await tester.pumpAndSettle();
  for (var i = 0; i < steps; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
  }
}

void main() {
  late _ErrorObserver observer;

  setUp(() {
    observer = _ErrorObserver();
    Bloc.observer = observer;
  });
  tearDown(() => Bloc.observer = _QuietObserver());

  testWidgets(
      'AUDIT reorder: drop with no concurrent refresh saves the order the '
      'dialog shows', (tester) async {
    final repo = _FakeRepo(_plugins(_names));
    await _openDialog(tester, repo);

    await _grabFirstAndStepDown(tester, 2);
    expect(_dialogOrder(tester, _names), ['Bravo', 'Charlie', 'Alpha']);

    await tester.sendKeyEvent(LogicalKeyboardKey.select); // drop
    await tester.pumpAndSettle();

    expect(repo.savedOrders, [
      ['Bravo', 'Charlie', 'Alpha'],
    ]);
  });

  testWidgets(
      'AUDIT reorder: the 30 s poll landing while the dialog is open must not '
      'make the drop move a DIFFERENT plugin', (tester) async {
    final repo = _FakeRepo(_plugins(_names));
    final bloc = await _openDialog(tester, repo);

    // The user is reading the list; the poll comes back with a different
    // order (another device reordered, a plugin went offline and back).
    repo.server = _plugins(['Charlie', 'Alpha', 'Bravo']);
    bloc.add(const RefreshPluginsEvent());
    await tester.pumpAndSettle();
    // The dialog is still on the snapshot it opened with.
    expect(_dialogOrder(tester, _names), _names);

    await _grabFirstAndStepDown(tester, 2);
    expect(_dialogOrder(tester, _names), ['Bravo', 'Charlie', 'Alpha']);

    await tester.sendKeyEvent(LogicalKeyboardKey.select); // drop
    await tester.pumpAndSettle();

    expect(_dialogOrder(tester, _names), ['Bravo', 'Charlie', 'Alpha']);
    expect(
        repo.savedOrders,
        [
          ['Bravo', 'Charlie', 'Alpha'],
        ],
        reason: 'the drop must persist the order the dialog is showing; '
            're-applying its indices to the refreshed list moves the wrong plugin');
    expect(observer.errors, isEmpty);
  });

  testWidgets(
      'AUDIT reorder: a plugin disappearing server-side while the dialog is '
      'open must not throw RangeError out of the event handler',
      (tester) async {
    final repo = _FakeRepo(_plugins(_names));
    final bloc = await _openDialog(tester, repo);

    // Charlie goes away while the dialog is open.
    repo.server = _plugins(['Alpha', 'Bravo']);
    bloc.add(const RefreshPluginsEvent());
    await tester.pumpAndSettle();
    expect(_dialogOrder(tester, _names), _names);

    await _grabFirstAndStepDown(tester, 2);
    expect(_dialogOrder(tester, _names), ['Bravo', 'Charlie', 'Alpha']);

    await tester.sendKeyEvent(LogicalKeyboardKey.select); // drop
    await tester.pumpAndSettle();

    expect(observer.errors.whereType<RangeError>(), isEmpty,
        reason: 'removeAt/insert ran on a list shorter than the dialog\'s');
    expect(
        repo.savedOrders,
        [
          ['Bravo', 'Alpha'],
        ],
        reason: 'the vanished plugin is skipped instead of losing the whole '
            'reorder to an unhandled exception');
  });
}
