@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart' show AuthInterceptor;
import 'package:pileus/core/grpc/generated/media.pb.dart'
    show ResolveResponse, ResolveStreamEvent;
import 'package:pileus/features/media/data/media_repository.dart'
    show MediaRepository;
import 'package:pileus/features/player/bloc/playback_bloc.dart'
    show PlaybackBloc;
import 'package:pileus/features/settings/data/settings_repository.dart'
    show SettingsRepository;
import 'package:pileus/web/web_playback_screen.dart' show WebPlaybackScreen;

/// The player builds its `<video>` through an `HtmlElementView`, whose element
/// only exists inside the platform-view registry — hand it a real one instead
/// (dart:ui_web's test-only override), exactly like
/// language_switch_transition_fix_test.dart.
class _FakeRegistry extends ui_web.PlatformViewRegistry {
  _FakeRegistry(this.element);

  final Object element;

  @override
  Object getViewById(int viewId) => element;
}

/// The `globalThis.Hls` the web player reads (web/index.html loads hls.min.js
/// with a `<script>` tag): `Hls.isSupported()` plus a constructor whose
/// instances keep what the screen wired up, so the test can fire hls.js' own
/// events. A Dart closure converted with `.toJS` is a real JS function, so the
/// `new Hls(config)` behind `_Hls`'s factory gets back the object the closure
/// returns.
class _FakeHls {
  _FakeHls() {
    js = <String, JSAny?>{}.jsify() as JSObject;
    js['on'] = ((JSAny? event, JSAny? listener) {
      (listeners[(event! as JSString).toDart] ??= <JSFunction>[])
          .add(listener! as JSFunction);
    }).toJS;
    js['loadSource'] = ((JSAny? url) {
      loadedUrl = (url! as JSString).toDart;
    }).toJS;
    js['attachMedia'] = (() {}.toJS);
    js['destroy'] = (() {
      destroyed = true;
    }).toJS;
  }

  late final JSObject js;
  final listeners = <String, List<JSFunction>>{};
  String loadedUrl = '';
  bool destroyed = false;

  /// Fires one of hls.js' events on this instance the way hls.js does:
  /// `listener(event, data)`.
  void emit(String event, JSObject data) {
    for (final listener in List.of(listeners[event] ?? const <JSFunction>[])) {
      listener.callMethodVarArgs('call'.toJS, [null, null, data]);
    }
  }

  /// A fatal hls.js error as hls.js shapes it: `type`/`details`/`fatal` and,
  /// on a network error, the response it could read — `code: 0` is "no
  /// response at all" (CORS rejection, node down), the case the report is
  /// about.
  static JSObject fatalNetworkError({
    String type = 'networkError',
    String details = 'manifestLoadError',
    int code = 0,
  }) =>
      <String, JSAny?>{
        'type': type.toJS,
        'details': details.toJS,
        'fatal': true.toJS,
        'response':
            <String, JSAny?>{'code': code.toJS, 'text': ''.toJS}.jsify(),
      }.jsify() as JSObject;
}

/// The constructor function itself, plus every instance the screen built.
class _FakeHlsGlobal {
  final instances = <_FakeHls>[];
  late final JSFunction constructor = ((JSAny? config) {
    final h = _FakeHls();
    instances.add(h);
    return h.js;
  }).toJS as JSFunction;

  void install() {
    constructor['isSupported'] = (() => true.toJS).toJS;
    globalContext['Hls'] = constructor;
  }

  void uninstall() => globalContext.delete('Hls'.toJS);
}

/// Records every stream the player asked the server to resolve, and answers
/// each with an HLS URL (so `_attachSource` takes the hls.js branch).
class _FakeRepo implements MediaRepository {
  final resolved = <String>[];

  @override
  Stream<ResolveStreamEvent> resolveStream(
    String pluginId,
    String streamId, {
    double startPositionSec = 0,
    bool takeOver = false,
  }) {
    resolved.add(streamId);
    return Stream.fromIterable([
      ResolveStreamEvent(
          result: ResolveResponse(
              resolvedUrl: 'https://cdn.invalid/$streamId.m3u8')),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// Runs the player's async steps to completion — `tester.pump()` alone does
/// not flush every continuation of the bloc/screen chain (same helper as
/// language_switch_transition_fix_test.dart).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

/// Lets Metrics' own 2s debounced save fire: it is a static timer the bloc
/// arms on every recorded metric, and a test that ends with it still pending
/// fails the binding's "A Timer is still pending" invariant.
Future<void> _drain(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 3));

/// A live event opened on the first of its nodes, as the launch route
/// (live_event_layout.dart) passes it: the current node in `streamId`, every
/// node of the event in `liveSources`.
Widget _screen(List<String> nodes) => MaterialApp(
      home: WebPlaybackScreen(
        pluginId: 'p-live',
        mediaId: 'm-live',
        extra: {
          'isLive': true,
          'streamId': nodes.first,
          'liveSources': nodes,
          'liveSourceLabels': [for (final n in nodes) 'Node $n'],
          'livePluginId': 'p-live',
          'liveMediaId': 'm-live',
          'title': 'Evento live',
        },
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeHlsGlobal hls;
  late _FakeRepo repo;
  late web.HTMLVideoElement video;

  setUp(() async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
    final interceptor = AuthInterceptor();
    getIt.registerSingleton<AuthInterceptor>(interceptor);
    // _attachSource reads the buffer reserve from it before building Hls.
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    hls = _FakeHlsGlobal()..install();
    repo = _FakeRepo();
    getIt.registerSingleton<MediaRepository>(repo);
    video = web.document.createElement('video') as web.HTMLVideoElement;
    ui_web.debugOverridePlatformViewRegistry(_FakeRegistry(video));
    // The platform-view channel has no handler under the test binding, so the
    // HtmlElementView never completes — the mock keeps the screen from
    // queueing on it (same as the sibling test).
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            SystemChannels.platform_views, (call) async => null);
  });

  tearDown(() async {
    ui_web.debugOverridePlatformViewRegistry(null);
    hls.uninstall();
    await getIt.reset();
  });

  // The bloc is built inside the test body, not in setUp: its StreamController
  // is bound to the zone running the constructor, and a bloc built in setUp
  // schedules its emissions where the test's FakeAsync never flushes them —
  // the BlocListener would silently never run (see the sibling test's note).
  void registerBloc() =>
      getIt.registerSingleton<PlaybackBloc>(PlaybackBloc(repo));

  testWidgets(
      'live: un hlsError fatale passa al nodo di backup invece di '
      'fermarsi sulla schermata di errore', (tester) async {
    registerBloc();
    await tester.pumpWidget(_screen(const ['node-1', 'node-2']));
    await _settle(tester);

    expect(hls.instances.length, 1,
        reason: 'il live .m3u8 deve davvero essere passato a hls.js');
    expect(hls.instances.single.loadedUrl, endsWith('node-1.m3u8'));

    // The stream had opened (PlaybackReady → _onReady → _attachSource), so
    // this is the "already watching" fatal error the listener is about.
    hls.instances.single.emit('hlsError', _FakeHls.fatalNetworkError(code: 0));
    await tester.pump();
    await _settle(tester);

    expect(repo.resolved, contains('node-2'),
        reason: 'su un live con nodi di backup un errore fatale di hls.js '
            'deve provare il nodo successivo, come fa il listener native '
            "del <video>");
    expect(find.textContaining('Riproduzione interrotta'), findsNothing,
        reason: 'il failover live sostituisce la schermata di errore');
    expect(hls.instances.last.loadedUrl, endsWith('node-2.m3u8'),
        reason: 'il nodo di backup deve essere attaccato davvero');
    await _drain(tester);
  });

  testWidgets(
      "live: un hlsError fatale di un'istanza hls.js superata non sposta "
      'la riproduzione già avviata', (tester) async {
    registerBloc();
    await tester.pumpWidget(_screen(const ['node-1', 'node-2', 'node-3']));
    await _settle(tester);

    // node-1 dies for good → the player moves to node-2, which is now the
    // attached instance. node-1's Hls is destroyed but its listeners are
    // still reachable from here, exactly like a late error from an instance
    // an episode/source switch already replaced.
    hls.instances.first.emit('hlsError', _FakeHls.fatalNetworkError(code: 0));
    await _settle(tester);
    expect(hls.instances.length, 2,
        reason: 'il failover ha attaccato il secondo nodo');
    expect(repo.resolved, ['node-1', 'node-2']);

    final stale = hls.instances.first;
    stale.emit('hlsError', _FakeHls.fatalNetworkError(code: 0));
    await tester.pump();
    await _settle(tester);

    expect(repo.resolved, ['node-1', 'node-2'],
        reason: "un errore di un'istanza hls.js già sostituita non deve "
            'trascinare la riproduzione su un altro nodo');
    expect(hls.instances.length, 2,
        reason: 'nessuna nuova istanza hls.js va creata per un errore stanco');
    expect(find.textContaining('Riproduzione interrotta'), findsNothing,
        reason: "l'errore stanco non va sopra la riproduzione già avviata");
    await _drain(tester);
  });
}
