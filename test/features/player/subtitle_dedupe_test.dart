import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/engine/subtitle_dedupe.dart';

void main() {
  test('a cue stacked by repeated seeks shows once', () {
    const cue = 'che durasse mille anni,\nnon fu più una certezza.';
    expect(dedupeSubtitleLines([List.filled(8, cue).join('\n'), '']),
        ['che durasse mille anni,', 'non fu più una certezza.']);
  });

  test('two overlapping cues, each duplicated, keep their order', () {
    expect(dedupeSubtitleLines(['A\nB\nC\nA\nB\nC']), ['A', 'B', 'C']);
  });

  test('a partial repeat keeps every line once', () {
    expect(dedupeSubtitleLines(['A\nB\nA']), ['A', 'B']);
  });

  test('normal subtitles are untouched', () {
    expect(dedupeSubtitleLines(['Ciao,\ncome stai?', '']),
        ['Ciao,', 'come stai?']);
    expect(dedupeSubtitleLines(['', '']), isEmpty);
  });
}
