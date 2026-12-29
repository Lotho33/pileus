// The halo of a logo over its picture: the cases of mycelium's
// internal/logometa/testdata/halo_cases.json, copied beside this file.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/core/widgets/logo_halo_rule.dart';
import 'package:pileus/features/media/presentation/widgets/home_hero_logo.dart';

double _d(Object? n) => (n! as num).toDouble();

void main() {
  final cases =
      jsonDecode(File('test/core/widgets/halo_cases.json').readAsStringSync())
          as Map<String, dynamic>;

  for (final c in (cases['halo'] as List).cast<Map<String, dynamic>>()) {
    test('halo: ${c['name']}', () {
      // Through the wire: 32-bit floats, as the server's answer has them.
      final m = LogoMeta.fromBuffer(LogoMeta(
        coverage: _d(c['coverage']),
        color: c['color'] as int,
        edges: [
          for (final e in (c['edges'] as List).cast<List>())
            LogoEdge(
                lumLow: _d(e[0]),
                lumMid: _d(e[1]),
                lumHigh: _d(e[2]),
                share: _d(e[3]),
                outline: _d(e[4])),
        ],
      ).writeToBuffer());
      final h = haloOver(m, [
        for (final b in (c['behind'] as List).cast<List>())
          (mean: _d(b[0]), high: _d(b[1])),
      ]);
      expect(h.kind.name, c['kind'] == '' ? 'none' : c['kind']);
      expect(h.strength, closeTo(_d(c['strength']), 0.011));
    });
  }

  test('a picture under a gradient', () {
    final under = (cases['under'] as List).cast<List>();
    expect(under, isNotEmpty);
    for (final u in under) {
      expect(underShade(_d(u[0]), _d(u[1])), closeTo(_d(u[2]), 0.0002),
          reason: '$u');
    }
  });

  test('the gradient of the home, as the contract has it', () {
    for (final (x, a) in [
      (0.0, .933),
      (.504, .667),
      (.917, .055),
      (1.0, 0.0),
      (1.5, 0.0)
    ]) {
      expect(homeShadeAt(x * 0.6), closeTo(a, 0.001));
    }
  });

  test('columns of the picture; nothing known without them', () {
    final m = LogoMeta(
        backdropMean: [.1, .2, .3, .3, .4, .5],
        backdropHigh: [.5, .6, .7, .4, .9, .8]);
    List<Behind> at(LogoMeta m, double w) =>
        behindLogo(m, width: w, opacity: (_) => 0);
    final full = at(m, 0.273);
    expect([for (final b in full) b.mean],
        [closeTo(.2, 1e-6), closeTo(.3, 1e-6), closeTo(.4, 1e-6)]);
    expect([for (final b in full) b.high],
        [closeTo(.5, 1e-6), closeTo(.9, 1e-6), closeTo(.8, 1e-6)]);
    // A narrow logo is all over the first column.
    expect(at(m, 0.09).last.mean, closeTo(.2, 1e-6));
    final unknown = at(LogoMeta(), 0.273).first;
    expect(unknown.mean, 0);
    expect(unknown.high, closeTo(1, 1e-6));
  });
}
