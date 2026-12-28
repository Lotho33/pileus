import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/audio/audio_queue.dart';
import 'package:pileus/features/audio/audio_track.dart';

AudioTrack t(String id) => AudioTrack(pluginId: 'p', id: id, title: id);
List<String> ids(AudioQueue q) => [for (final e in q.entries) e.track.id];

void main() {
  late AudioQueue q;
  setUp(() {
    q = AudioQueue(random: Random(3))
      ..set([for (final i in 'abcde'.split('')) t(i)], index: 1);
  });

  test('next and previous, with and without repeat', () {
    expect(q.current!.track.id, 'b');
    expect(q.next!.track.id, 'c');
    expect(q.previous!.track.id, 'a');
    q.moveTo(q.entries.last);
    expect(q.next, isNull);
    q.repeat = AudioRepeat.all;
    expect(q.next!.track.id, 'a');
    q.moveTo(q.entries.first);
    expect(q.previous!.track.id, 'e');
  });

  test('shuffle keeps the song playing and everything else, then undoes', () {
    q.setShuffle(true);
    expect(q.current!.track.id, 'b');
    expect(q.index, 0);
    expect(ids(q).toSet(), {'a', 'b', 'c', 'd', 'e'});
    q.moveTo(q.entries[2]);
    final playing = q.current;
    q.setShuffle(false);
    expect(ids(q), ['a', 'b', 'c', 'd', 'e']);
    expect(q.current, playing);
  });

  test('edits made while shuffled survive turning it off', () {
    q.setShuffle(true);
    q.playNext(t('x'));
    q.addAll([t('y')]);
    q.remove(q.entries.firstWhere((e) => e.track.id == 'd'));
    expect(q.next!.track.id, 'x');
    q.setShuffle(false);
    expect(ids(q), ['a', 'b', 'x', 'c', 'e', 'y']);
    expect(q.current!.track.id, 'b');
  });

  test('the same song twice is two places in the queue', () {
    q.set([t('a'), t('a'), t('b')]);
    expect(q.moveTo(q.entries[1]), isTrue);
    expect(q.index, 1);
    expect(q.next!.track.id, 'b');
  });

  test('removing and reordering around the current one', () {
    q.remove(q.entries.first);
    expect(q.current!.track.id, 'b');
    q.remove(q.current!);
    expect(q.current!.track.id, 'b');
    q.moveUpcoming(2, 0);
    expect(ids(q), ['b', 'e', 'c', 'd']);
  });

  test('empty list: nothing plays', () {
    q.set(const []);
    expect(q.current, isNull);
    expect(q.next, isNull);
    expect(q.upcoming, isEmpty);
    q.setShuffle(true);
    expect(q.shuffled, isFalse);
  });

  test('queued by hand: before the rest, in the order they were added', () {
    q.enqueue(t('x'));
    q.enqueue(t('y'));
    q.playNext(t('z'));
    expect(ids(q), ['a', 'b', 'z', 'x', 'y', 'c', 'd', 'e']);
    // Shuffling leaves them there.
    q.setShuffle(true);
    expect(ids(q).sublist(0, 4), ['b', 'z', 'x', 'y']);
    q.setShuffle(false);
    expect(ids(q), ['a', 'b', 'z', 'x', 'y', 'c', 'd', 'e']);
    // Once played, one is like the others.
    q.moveTo(q.next!);
    expect(q.current!.track.id, 'z');
    expect([for (final e in q.queued) e.track.id], ['x', 'y']);
    // A jump ahead, or back, takes them along.
    q.moveTo(q.entries.last);
    expect(q.current!.track.id, 'e');
    expect([for (final e in q.upcoming) e.track.id], ['x', 'y']);
    q.moveTo(q.previous!);
    expect(q.next!.track.id, 'x');
  });

  test('another album: what was queued by hand still comes first', () {
    q.enqueue(t('x'));
    q.set([t('1'), t('2'), t('3')], index: 1);
    expect(ids(q), ['1', '2', 'x', '3']);
    q.goOnWith([t('r')]);
    expect(ids(q), ['2', 'x', 'r']);
    q.clearQueued();
    expect(ids(q), ['2', 'r']);
    q.clear();
    expect(q.queued, isEmpty);
  });

  test('queued by hand once: again it is refused, or moves up', () {
    q.enqueue(t('x'));
    q.enqueue(t('y'));
    expect(q.enqueue(t('x')), isNull);
    q.playNext(t('y'));
    expect(ids(q), ['a', 'b', 'y', 'x', 'c', 'd', 'e']);
    // Heard, it can be asked for again.
    q.moveTo(q.next!);
    expect(q.enqueue(t('y')), isNotNull);
  });
}
