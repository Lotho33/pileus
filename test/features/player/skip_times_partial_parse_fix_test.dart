import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/models/skip_interval.dart';

void main() {
  // One well-formed marker every case below expects to survive: plugins
  // routinely mix good and bad entries in extra['skip_times'], and the
  // documented contract is that only the bad ones get dropped.
  const valid =
      '{"skipType":"ed","interval":{"startTime":1300,"endTime":1390}}';

  test('one entry with startTime as a JSON string keeps the other markers', () {
    final intervals = parseSkipTimes(
        '[$valid, {"skipType":"op","interval":{"startTime":"60","endTime":"150"}}]');

    expect(intervals.map((i) => i.type), contains(SkipType.ed));
    expect(intervals.firstWhere((i) => i.type == SkipType.ed).start, 1300);
    // The string numbers are accepted rather than dropping the entry too.
    final op = intervals.where((i) => i.type == SkipType.op).toList();
    expect(op.map((i) => i.start), contains(60.0));
  });

  test('one entry without "interval" keeps the other markers', () {
    final intervals = parseSkipTimes(
        '[$valid, {"skipType":"op","startTime":60,"endTime":150}]');

    expect(intervals.length, 1);
    expect(intervals.single.type, SkipType.ed);
    expect(intervals.single.start, 1300);
    expect(intervals.single.end, 1390);
  });

  test('a non-object entry keeps the other markers', () {
    final intervals = parseSkipTimes('[$valid, "junk", null, 42]');

    expect(intervals.length, 1);
    expect(intervals.single.type, SkipType.ed);
  });

  test('unknown skipType and missing numbers are dropped individually', () {
    final intervals = parseSkipTimes(
        '[$valid, {"skipType":"credits","interval":{"startTime":1,"endTime":2}}, '
        '{"skipType":"op","interval":{"endTime":150}}]');

    expect(intervals.length, 1);
    expect(intervals.single.type, SkipType.ed);
  });

  test('a wholly malformed blob still yields no intervals', () {
    expect(parseSkipTimes('not json'), isEmpty);
    expect(parseSkipTimes('{"skipType":"ed"}'), isEmpty);
    expect(parseSkipTimes(''), isEmpty);
    expect(parseSkipTimes(null), isEmpty);
  });
}
