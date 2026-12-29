// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart' show LogoEdge;
import 'package:pileus/core/perf_profile.dart';
import 'package:pileus/core/widgets/logo_halo_rule.dart';
import 'package:pileus/core/widgets/smart_logo.dart';
import 'package:pileus/features/media/presentation/widgets/home_hero_logo.dart';

LogoMeta _meta(double lum, {double? picture}) => LogoMeta(
      width: 400,
      height: 100,
      coverage: 0.3,
      halo: lum < 0.1 ? 'light' : '',
      edges: [
        for (var i = 0; i < 3; i++)
          LogoEdge(lumLow: lum, lumMid: lum, lumHigh: lum, share: 0.33),
      ],
      backdropMean: picture == null ? null : List.filled(6, picture),
      backdropHigh: picture == null ? null : List.filled(6, picture),
    );

CatalogItem _item(LogoMeta? meta, {String fanart = 'https://x/f.jpg'}) =>
    CatalogItem(
      id: 'a',
      logoUrl: 'https://x/logo.png',
      logoMeta: meta,
      extra: {'fanart_url': fanart}.entries,
    );

void main() {
  tearDown(() => lowPowerUi = false);

  Future<RuledHalo?> show(WidgetTester tester, CatalogItem item,
      {bool fresh = true}) async {
    if (fresh) await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: HomeHeroLogo(
          item: item,
          maxWidth: 200,
          maxHeight: 80,
          fallback: const SizedBox.shrink(),
          debugImage: (tint) => Container(
              key: const Key('copy'), width: 200, height: 50, color: tint),
        ),
      ),
    ));
    return tester.widget<SmartLogo>(find.byType(SmartLogo)).halo;
  }

  final copies = find.byKey(const Key('copy'));

  testWidgets('white: no halo; black: a light one', (tester) async {
    expect(await show(tester, _item(_meta(1, picture: 0.2))), kNoHalo);
    expect(copies, findsOneWidget);
    expect(find.byType(ImageFiltered), findsNothing);
    final black = await show(tester, _item(_meta(0, picture: 0)));
    expect(black, (kind: LogoHaloKind.light, strength: 1.0));
  });

  testWidgets('hardware modesto: the picture is not behind the logo',
      (tester) async {
    lowPowerUi = true;
    final black = await show(tester, _item(_meta(0, picture: 1)));
    expect(black, (kind: LogoHaloKind.light, strength: 1.0));
    expect(await show(tester, _item(_meta(1))), kNoHalo);
    expect(copies, findsOneWidget);
  });

  testWidgets('without edges the old rule decides', (tester) async {
    expect(await show(tester, _item(LogoMeta(width: 4, height: 1))), isNull);
    expect(await show(tester, _item(null)), isNull);
    expect(find.byType(ImageFiltered), findsOneWidget);
  });

  testWidgets('a measurement that lands while it is on screen changes nothing',
      (tester) async {
    await show(tester, _item(null));
    expect(await show(tester, _item(_meta(1)), fresh: false), isNull);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(await show(tester, _item(_meta(1))), kNoHalo);
  });

  testWidgets('a first frame without a size decides nothing', (tester) async {
    Future<void> at(Size screen) => tester.pumpWidget(MediaQuery(
          data: MediaQueryData(size: screen),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: HomeHeroLogo(
              item: _item(_meta(0, picture: 0)),
              maxWidth: screen.width * 0.273,
              maxHeight: screen.height * 0.14,
              fallback: const SizedBox.shrink(),
              debugImage: (_) => const SizedBox(),
            ),
          ),
        ));
    await at(Size.zero);
    expect(tester.takeException(), isNull);
    await at(const Size(960, 540));
    expect(tester.widget<SmartLogo>(find.byType(SmartLogo)).halo,
        (kind: LogoHaloKind.light, strength: 1.0));
  });
}
