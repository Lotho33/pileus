// The TV menu's pill: Video · Musica · Podcast above the plugins.
import 'dart:io';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_controller.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/media/plugin_kinds.dart';
import 'package:pileus/features/media/presentation/widgets/plugin_nav.dart';

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _ok = LogicalKeyboardKey.select;

PluginInfo _plugin(String name, [String? kind]) => PluginInfo(
    pluginId: name.toLowerCase(),
    name: name,
    reachable: true,
    capabilities: [if (kind != null) kind],
    catalogs: [CatalogDef(id: 'c', name: 'c', type: 'movie')]);

List<PluginInfo> _videos(int n) =>
    [for (var i = 1; i <= n; i++) _plugin('Video $i')];

const _track = AudioTrack(pluginId: 'canzoni', id: 't', title: 'Brano');

class _Menu {
  _Menu(this.tester, this.plugins, {this.scale = 1});
  final WidgetTester tester;
  List<PluginInfo> plugins;
  final double scale;
  late var nodes = [for (final _ in plugins) FocusNode()];
  final open = ValueNotifier(false);
  int selected = 0, closed = 0;
  final picked = <String>[];

  Future<void> show() async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await pump();
    await reopen();
  }

  Future<void> pump() => tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: MediaQuery(
          data: MediaQueryData(
              size: const Size(960, 540), textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 230,
                height: 540,
                child: PluginNav(
                  plugins: plugins,
                  selectedIndex: selected,
                  pluginFocusNodes: nodes,
                  onPluginSelected: (i) {
                    selected = i;
                    picked.add(plugins[i].name);
                    open.value = false;
                  },
                  onPluginFocused: (_) {},
                  onClose: () {
                    closed++;
                    open.value = false;
                  },
                  open: open,
                ),
              ),
            ),
          ),
        ),
      ));

  // As the home does.
  Future<void> reopen() async {
    await pump();
    open.value = true;
    nodes[selected].requestFocus();
    await tester.pumpAndSettle();
  }

  Future<void> press(LogicalKeyboardKey key, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
  }

  Future<void> hold(LogicalKeyboardKey key, Duration time) async {
    await tester.sendKeyDownEvent(key);
    await tester.pump(const Duration(milliseconds: 400));
    for (var t = Duration.zero;
        t < time;
        t += const Duration(milliseconds: 50)) {
      await tester.sendKeyRepeatEvent(key);
      await tester.pump(const Duration(milliseconds: 50));
      onHeldStep?.call();
    }
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
  }

  VoidCallback? onHeldStep;

  /// The text of what has the focus; "pill" for the pill.
  String get focused {
    final c = FocusManager.instance.primaryFocus!.context! as Element;
    final texts = <String>[];
    void visit(Element e) {
      if (e.widget case Text(:final data?)) texts.add(data);
      e.visitChildren(visit);
    }

    visit(c);
    return texts.first == 'Video' ? 'pill' : texts.first;
  }

  bool shows(String name) => find.text(name).evaluate().isNotEmpty;
}

void main() {
  setUpAll(() async {
    final text = FontLoader('DMSans');
    for (final f in Directory('assets/fonts/DMSans').listSync()) {
      if (f.path.endsWith('.ttf')) {
        text.addFont(File(f.path)
            .readAsBytes()
            .then((b) => ByteData.sublistView(Uint8List.fromList(b))));
      }
    }
    await text.load();
  });
  setUp(PluginKinds.resetForTest);

  final three = [
    _plugin('Film'),
    _plugin('Canzoni', 'music'),
    _plugin('Serie'),
    _plugin('Radio', 'music'),
    _plugin('Puntate', 'podcast'),
  ];

  testWidgets('one kind: no pill, the menu as it was', (tester) async {
    final m = _Menu(tester, _videos(8));
    await m.show();
    expect(m.shows('Video'), isFalse);
    expect(m.focused, 'Video 1');
    await m.press(_up);
    expect(m.focused, 'Video 1');
    await m.press(_down, 8);
    expect(m.focused, 'La mia lista');
    await m.press(_down, 3);
    expect(m.focused, 'Impostazioni');
    await m.press(_up, 3);
    expect(m.focused, 'Video 8');
    await m.press(_right);
    expect(m.closed, 1);
  });

  testWidgets('two kinds, one with a single plugin; none for the third',
      (tester) async {
    final m = _Menu(tester, [..._videos(2), _plugin('Canzoni', 'music')]);
    await m.show();
    expect(m.shows('Podcast'), isFalse);
    expect(m.shows('Canzoni'), isFalse);
    await m.press(_up);
    expect(m.focused, 'pill');
    await m.press(_right);
    expect(m.shows('Canzoni'), isTrue);
    expect(m.shows('Video 1'), isFalse);
    await m.press(_down);
    expect(m.focused, 'Canzoni');
    await m.press(_down);
    expect(m.focused, 'La mia lista');
    await m.press(_up, 2);
    expect(m.focused, 'pill');
  });

  testWidgets('three kinds: ←/→ change the list and open nothing',
      (tester) async {
    final m = _Menu(tester, three);
    await m.show();
    await m.press(_up);
    await m.press(_left);
    expect(m.focused, 'pill');
    expect(m.shows('Film') && m.shows('Serie'), isTrue);
    await m.press(_right, 2);
    expect(m.shows('Puntate'), isTrue);
    await m.press(_right, 3); // the last one: it doesn't close the menu
    await m.press(_up);
    expect(m.focused, 'pill');
    expect(m.shows('Puntate'), isTrue);
    expect((m.closed, m.picked.length), (0, 0));
    await m.press(LogicalKeyboardKey.escape);
    expect((m.closed, m.picked.length), (1, 0));
    // Opened again: the open plugin and its kind.
    await m.reopen();
    expect(m.focused, 'Film');
    expect(m.shows('Puntate'), isFalse);
  });

  testWidgets('↓ and OK: the open one, the last used, the first',
      (tester) async {
    final m = _Menu(tester, three);
    await m.show();
    await m.press(_down);
    await m.press(_up, 2);
    await m.press(_right);
    await m.press(_ok);
    expect(m.focused, 'Canzoni', reason: 'none used yet: the first');
    expect(m.picked, isEmpty, reason: 'the pill opens nothing');
    await m.press(_down);
    await m.press(_ok);
    expect(m.picked, ['Radio']);
    await m.reopen();
    expect(m.focused, 'Radio', reason: 'the open one, and its kind');
    await m.press(_up, 2);
    await m.press(_down);
    expect(m.focused, 'Radio', reason: 'the open one, not the first');
    await m.press(_up, 2);
    await m.press(_left);
    await m.press(_down);
    await m.press(_ok);
    expect(m.picked.last, 'Film');
    await m.reopen();
    await m.press(_up);
    await m.press(_right);
    await m.press(_down);
    expect(m.focused, 'Radio', reason: 'the last used of its kind');
  });

  testWidgets('20 plugins: a held arrow skips none, the focus stays in view',
      (tester) async {
    final m = _Menu(tester, [..._videos(20), _plugin('Canzoni', 'music')]);
    await m.show();
    final seen = <String>[]; // from the first repeat on
    m.onHeldStep = () {
      final at = m.focused;
      if (seen.isEmpty || seen.last != at) seen.add(at);
      if (at != 'pill') expect(find.text(at).hitTestable(), findsOneWidget);
    };
    await m.hold(_down, const Duration(seconds: 4));
    expect(seen, [
      for (var i = 3; i <= 20; i++) 'Video $i',
      'La mia lista',
      'Calendario',
      'Impostazioni'
    ]);
    expect(find.text('Impostazioni').hitTestable(), findsOneWidget);
    seen.clear();
    await m.hold(_up, const Duration(seconds: 4));
    expect(seen.last, 'pill');
    expect(seen.length, 22);
    // Held on the pill: one kind, and the menu stays.
    await m.hold(_right, const Duration(seconds: 1));
    expect((m.focused, m.closed), ('pill', 0));
    expect(m.shows('Canzoni'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hidden or moved by a refresh: the focus is never lost',
      (tester) async {
    final m = _Menu(tester, three);
    await m.show();
    await m.press(_down);
    expect(m.focused, 'Serie');
    // Same places, other plugins: the third is now a music one.
    m.plugins = [three[0], three[2], three[1], three[3], three[4]];
    await m.pump();
    await tester.pumpAndSettle();
    expect(m.focused, 'Film');
    // The music and podcast ones hidden: the pill goes with them.
    await m.press(_up);
    m.plugins = [three[0], three[2], ..._videos(3)];
    await m.pump();
    await tester.pumpAndSettle();
    expect(m.shows('Musica'), isFalse);
    expect(m.focused, 'Film');
  });

  // Which edges say there is more.
  (bool, bool) more(WidgetTester tester) {
    bool on(String key) =>
        tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity == 1;
    return (on('more-above'), on('more-below'));
  }

  testWidgets('more rows above or below: told, never over the focused one',
      (tester) async {
    final m = _Menu(tester, [..._videos(9), _plugin('Canzoni', 'music')]);
    await m.show();
    expect(more(tester), (false, true));
    Rect sign(String key) => tester.getRect(find.byKey(ValueKey(key)));
    void clear() {
      final row = tester.getRect(find
          .ancestor(
              of: find.text(m.focused),
              matching: find.byType(AnimatedContainer))
          .first);
      final (up, down) = more(tester);
      if (up) expect(row.overlaps(sign('more-above')), isFalse);
      if (down) expect(row.overlaps(sign('more-below')), isFalse);
    }

    for (var i = 1; i < 9; i++) {
      await m.press(_down);
      clear();
      if (i == 6) expect(more(tester), (true, true));
    }
    expect(more(tester), (true, false));
    for (var i = 1; i < 9; i++) {
      await m.press(_up);
      clear();
    }
    expect(more(tester), (false, true));
    await m.press(_up);
    await m.press(_right);
    expect(more(tester), (false, false));
  });

  // The white fill: its left edge and its right one.
  (double, double) fill(WidgetTester tester) {
    final clip = find.descendant(
        of: find.byType(PluginNav), matching: find.byType(ClipRRect));
    final box = tester.renderObject<RenderBox>(clip);
    final r = tester.widget<ClipRRect>(clip).clipper!.getClip(box.size);
    return (
      box.localToGlobal(Offset(r.left, 0)).dx,
      box.localToGlobal(Offset(r.right, 0)).dx
    );
  }

  void fillOn(WidgetTester tester, String label) {
    final (left, right) = fill(tester);
    for (final other in ['Video', 'Musica', 'Podcast']) {
      if (find.text(other).evaluate().isEmpty) continue;
      final x = tester.getCenter(find.text(other).first).dx;
      expect(x > left && x < right, other == label, reason: other);
    }
  }

  testWidgets('the fill glides, quick presses go straight to the last',
      (tester) async {
    final m = _Menu(tester, three);
    await m.show();
    await m.press(_up);
    fillOn(tester, 'Video');
    final start = fill(tester).$1;
    await tester.sendKeyEvent(_right);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    final mid = fill(tester).$1;
    expect(mid, greaterThan(start));
    expect(find.text('Canzoni'), findsOneWidget, reason: 'at once');
    final x = tester.getTopLeft(find.text('Canzoni')).dx;
    await tester.sendKeyEvent(_right);
    await tester.pump();
    expect(fill(tester).$1, moreOrLessEquals(mid, epsilon: 0.01));
    await tester.pump(const Duration(milliseconds: 180));
    fillOn(tester, 'Podcast');
    // The keys don't wait: ← then ↓ within the same frame.
    await tester.sendKeyEvent(_left);
    await tester.sendKeyEvent(_down);
    await tester.pump();
    expect(m.focused, 'Canzoni');
    expect(tester.getTopLeft(find.text('Canzoni')).dx, lessThan(x),
        reason: 'back from the left');
    await tester.pumpAndSettle();
    fillOn(tester, 'Musica');
  });

  for (final (name, off) in [
    ('Hardware modesto', () => lowPowerUi = true),
    ('no animations', () => uiAnimations = false),
  ]) {
    testWidgets('$name: at once, the signs stay', (tester) async {
      addTearDown(() {
        lowPowerUi = false;
        uiAnimations = true;
      });
      off();
      final m = _Menu(tester, [
        ..._videos(9),
        _plugin('Canzoni', 'music'),
        _plugin('Puntate', 'podcast')
      ]);
      await m.show();
      expect(more(tester), (false, true));
      await m.press(_up);
      await tester.sendKeyEvent(_right);
      await tester.pump();
      fillOn(tester, 'Musica');
      expect(tester.hasRunningAnimations, isFalse);
    });
  }

  testWidgets('only videos and podcasts', (tester) async {
    final m = _Menu(tester, [three[0], three[4]]);
    await m.show();
    expect(m.shows('Musica'), isFalse);
    await m.press(_up);
    await m.press(_right);
    fillOn(tester, 'Podcast');
    expect(m.shows('Puntate'), isTrue);
  });

  for (final onRow in [true, false]) {
    testWidgets('the last music plugin goes, menu open (on its row: $onRow)',
        (tester) async {
      final m = _Menu(tester, [three[0], three[1], three[4]]);
      if (onRow) m.selected = 1; // the open one
      await m.show();
      if (!onRow) {
        await m.press(_up);
        await m.press(_right);
      }
      // As the home: one plugin less, all the nodes new.
      for (final n in m.nodes) {
        n.dispose();
      }
      m.selected = 0;
      m.plugins = [three[0], three[4]];
      m.nodes = [FocusNode(), FocusNode()];
      await m.pump();
      await tester.pumpAndSettle();
      expect(m.shows('Musica'), isFalse);
      fillOn(tester, 'Video');
      expect(m.focused, onRow ? 'Film' : 'pill');
    });
  }

  testWidgets('"In riproduzione" comes and goes with the menu open',
      (tester) async {
    final now = AudioController.instance.nowPlaying;
    addTearDown(() => now.value = (null, ''));
    final m = _Menu(tester, [..._videos(5), _plugin('Canzoni', 'music')]);
    await m.show();
    await m.press(_down, 4);
    expect(more(tester), (false, false));
    now.value = (_track, '');
    await tester.pumpAndSettle();
    expect(find.text('In riproduzione'), findsOneWidget);
    expect(more(tester), (true, false));
    expect(find.text('Video 5').hitTestable(), findsOneWidget);
    await m.press(_up, 4);
    expect(more(tester), (false, true));
    now.value = (null, '');
    await tester.pumpAndSettle();
    expect(more(tester), (false, false));
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('the words of the pill are whole (text x$scale)',
        (tester) async {
      final m = _Menu(tester, three, scale: scale);
      await m.show();
      expect(tester.takeException(), isNull);
      for (final label in ['Video', 'Musica', 'Podcast']) {
        final p = tester.renderObject<RenderParagraph>(find.text(label).first);
        expect(p.didExceedMaxLines, isFalse);
        expect(p.size.width, greaterThanOrEqualTo(p.getMaxIntrinsicWidth(99)));
        final r = tester.getRect(find.text(label).first);
        expect(r.left > 0 && r.right < 230, isTrue, reason: '$label $r');
      }
      final icons = find.byIcon(Icons.podcasts_rounded).evaluate().isNotEmpty;
      expect(icons, scale == 1, reason: 'icons go before the words shrink');
    });
  }
}
