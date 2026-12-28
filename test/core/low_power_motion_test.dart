// "Hardware modesto" with the animations on: the rows still glide, nothing
// grows, fades or slides in.
import 'dart:io';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pileus/core/motion.dart';
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/router/app_router.dart';
import 'package:pileus/shared/sdui/blocks/card_carousel_block_view.dart';
import 'package:pileus/shared/sdui/sdui_block.dart';
import 'package:pileus/shared/utils/row_hold_pacer.dart';
import 'package:pileus/shared/widgets/pileus_spinner.dart';

void main() {
  setUp(() {
    RowHoldPacer.reset();
    uiAnimations = true;
    lowPowerUi = true;
  });
  tearDown(() => lowPowerUi = false);

  testWidgets('the focus moves without a zoom, the row glides', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    FocusNode? first;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CardCarouselBlockView(
          block: CardCarouselBlock(
            sectionId: 'row',
            pluginId: 'p',
            variant: SduiCardVariant.poster,
            isFirstSection: false,
            items: [
              for (var i = 0; i < 20; i++)
                SduiCardItem(id: 'i$i', title: 'T$i', imageUrl: ''),
            ],
          ),
          visibleCardsOverride: 5,
          interaction:
              CardCarouselInteraction(onFirstCardFocus: (n) => first = n),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    first!.requestFocus();
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('p_i1_1'));
    final size = tester.getRect(find.text('T1'));

    // Inside the row: one frame, and it is over.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.getRect(find.text('T1')), size);

    // At its edge the row glides, animations being on.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final from = tester.getTopLeft(card).dx;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final midway = tester.getTopLeft(card).dx;
    await tester.pumpAndSettle();
    expect(midway, inExclusiveRange(tester.getTopLeft(card).dx, from));
  });

  testWidgets('pages come in at once', (tester) async {
    final route = appRouter.configuration.routes
        .whereType<GoRoute>()
        .firstWhere((r) => r.path == '/profiles');
    late CustomTransitionPage<Object?> page;
    await tester.pumpWidget(MaterialApp.router(
        routerConfig: GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (context, state) {
            page = route.pageBuilder!(context, state)
                as CustomTransitionPage<Object?>;
            return const SizedBox();
          }),
    ])));
    expect(page.transitionDuration, Duration.zero);
    expect(page.reverseTransitionDuration, Duration.zero);
  });

  testWidgets('the spinner is there at once, not faded in', (tester) async {
    await tester.pumpWidget(const Directionality(
        textDirection: TextDirection.ltr, child: PileusSpinner(size: 30)));
    expect(tester.widget<Opacity>(find.byType(Opacity).first).opacity, 1);
  });

  // motionDuration knows nothing of Hardware modesto: it is for what scrolls.
  test('fades and zooms go through AppScale.motion', () {
    final scrolls = RegExp(
        r'ensureVisible|motionScrollTo|animateToPage|glideTo|lowPowerUi');
    // The phone's own: never on a weak box.
    const phone = {'lib/features/audio/presentation/audio_motion.dart'};
    final wrong = <String>[];
    for (final dir in ['lib/features', 'lib/shared']) {
      for (final f in Directory(dir).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (phone.contains(f.path)) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (!lines[i].contains('motionDuration(')) continue;
          final around = lines.sublist(i < 7 ? 0 : i - 7, i + 2).join('\n');
          if (!scrolls.hasMatch(around)) wrong.add('${f.path}:${i + 1}');
        }
      }
    }
    expect(wrong, isEmpty);
  });
}
