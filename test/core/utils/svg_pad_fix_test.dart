// L'utente: i loghi dei plugin «leggermente tagliati da tutti i lati». Alcuni
// disegni arrivano al bordo del loro riquadro.
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/utils/svg_pad.dart';
import 'package:pileus/features/media/presentation/widgets/plugin_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('aria su ogni lato, da dovunque parta il disegno', () {
    expect(padSvg('<svg viewBox="10 11 50 50" fill="none"><path/></svg>', 0.1),
        '<svg viewBox="5.0 6.0 60.0 60.0" fill="none"><path/></svg>');
    expect(padSvg("<svg viewBox='0,0,100,50'/>", 0.1),
        '<svg viewBox="-10.0 -10.0 120.0 70.0"/>');
  });

  test('senza viewBox contano le misure; ciò che non si legge resta', () {
    expect(padSvg('<svg width="20px" height="20"/>', 0.1),
        contains('viewBox="-2.0 -2.0 24.0 24.0"'));
    expect(padSvg('<svg><path/></svg>', 0.1), '<svg><path/></svg>');
    expect(padSvg('<svg viewBox="0 0 x 5"/>', 0.1), '<svg viewBox="0 0 x 5"/>');
  });

  testWidgets('il logo di un plugin ha la sua aria e tiene lo stesso posto',
      (tester) async {
    await getIt.reset();
    SharedPreferences.setMockInitialValues({
      'pluginicon:logo': '<svg xmlns="http://www.w3.org/2000/svg" '
          'viewBox="0 0 100 100"><path d="M0 0H100V100H0Z"/></svg>',
    });
    getIt.registerSingleton(await SharedPreferences.getInstance());
    addTearDown(getIt.reset);
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
          child:
              PluginIcon(pluginId: 'logo', size: 40, color: Color(0xFFFFFFFF))),
    ));
    final pic = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect((pic.bytesLoader as SvgStringLoader).provideSvg(null),
        contains('viewBox="-8.0 -8.0 116.0 116.0"'));
    expect(tester.getSize(find.byType(PluginIcon)), const Size(40, 40));
  });
}
