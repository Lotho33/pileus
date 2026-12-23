// Regression test: the "Continue Watching" strip built every card it held,
// while the two sibling rows of the same home shell window theirs.
//
// _ContinueWatchingStrip is private (`part of '../home_screen.dart'`), so no
// widget test can pump it. Same shape as the last test in
// test/features/player/episode_prefetch_dispose_fix_test.dart: assert on the
// source, then run a faithful transcription of the arithmetic beside it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _cwFile =
    'lib/features/media/presentation/home_screen/continue_watching.dart';
const _fixedCarouselFile =
    'lib/shared/sdui/blocks/card_carousel_block_view/fixed_carousel.dart';
const _liveRowFile =
    'lib/shared/sdui/blocks/card_carousel_block_view/live_row.dart';

/// Body of the first `Widget build(BuildContext context)` inside [className],
/// braces matched and whitespace normalised, so the assertions below survive
/// reformatting.
String _buildBody(String src, String className) {
  final cls = src.indexOf('class $className');
  expect(cls, greaterThan(-1), reason: 'no class $className');
  final build = src.indexOf('Widget build(BuildContext context)', cls);
  expect(build, greaterThan(cls), reason: '$className: no build()');
  final open = src.indexOf('{', build);
  var depth = 0;
  for (var i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      if (--depth == 0) {
        return src.substring(open + 1, i).replaceAll(RegExp(r'\s+'), ' ');
      }
    }
  }
  throw StateError('unbalanced braces in $className.build()');
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('the CW strip windows its row, like the two carousels beside it', () {
    final body = _buildBody(_read(_cwFile), '_ContinueWatchingStripState');

    // The window itself, with the siblings' buffer size.
    expect(body, contains('const kBuf = 3'),
        reason: 'the CW strip has no render window: every one of the '
            'repository\'s 20 items is built and laid out');
    expect(
        body,
        contains(
            'winStart = (scrollIdx - kBuf).clamp(0, widget.items.length)'));
    expect(
        body,
        contains('winEnd = (scrollIdx + _visibleCards + kBuf)'
            '.clamp(0, widget.items.length)'));
    // The row's own loop has to start at the window, not at 0.
    expect(body, contains('for (var i = winStart; i < winEnd; i++)'),
        reason: 'build() still loops over every item');
    // …and the leading padding has to carry the skipped cards' width, or the
    // built ones would slide to the left edge instead of staying under the
    // window the tween scrolls through.
    expect(body, contains('EdgeInsets.only(left: _hPad + winOffX)'),
        reason: 'the window offset is not compensated by the row padding');
    expect(body, contains('if (i > winStart) SizedBox(width: _cardGap)'),
        reason: 'gaps are still keyed to index 0');
    expect(body, isNot(contains('for (int i = 0; i < widget.items.length;')));
  });

  test(
      'the two sibling rows carry the same window (the CW strip was the outlier)',
      () {
    for (final path in [_fixedCarouselFile, _liveRowFile]) {
      final body = _buildBody(_read(path), _splitClassName(path));
      expect(body, contains('const kBuf = 3'), reason: path);
      expect(body, contains('winStart'), reason: path);
      expect(body, contains('winEnd'), reason: path);
    }
  });

  // Faithful transcription of the two pieces of arithmetic that decide the
  // window: the _visibleCards getter and build()'s winStart/winEnd. Run over
  // a 1920px TV layout with the repository's own 20-item cap, for every index
  // single-step D-pad navigation can reach.
  test('the window keeps the focused card mounted at every index', () {
    const count = 20; // MediaRepository.getContinueWatching's limit
    const cardW = 320.0;
    const gap = 24.0;
    const step = cardW + gap;
    const avail = 1920.0 - 2 * 96.0; // screenW - catalogHPad * 2
    // ((_avail + _cardGap) / (_cardW + _cardGap)).floor().clamp(1, 999)
    final visible = ((avail + gap) / step).floor().clamp(1, 999);

    for (var focused = 0; focused < count; focused++) {
      final scrollIdx = focused.clamp(0, (count - visible).clamp(0, 9999));
      final winStart = (scrollIdx - 3).clamp(0, count);
      final winEnd = (scrollIdx + visible + 3).clamp(0, count);

      expect(winEnd - winStart, lessThan(count),
          reason: 'index $focused: the whole row is still built');
      // The focused card's FocusNode only stays attached while its card is in
      // the tree: windowing past it would drop focus and leave the hero
      // showing the previous item's metadata.
      expect(focused, inInclusiveRange(winStart, winEnd - 1),
          reason: 'index $focused: the window hides the focused card');

      // And it must land inside the visible band, not off the left edge.
      final x =
          winStart * step + (focused - winStart) * step - scrollIdx * step;
      expect(x, greaterThanOrEqualTo(0.0),
          reason: 'index $focused: focused card clipped off the left');
      expect(x + cardW, lessThanOrEqualTo((visible - 1) * step + cardW + 0.001),
          reason: 'index $focused: focused card past the last visible slot');
    }
  });
}

String _splitClassName(String path) =>
    path.contains('fixed_carousel') ? '_FixedCarouselView' : '_LiveRowView';
