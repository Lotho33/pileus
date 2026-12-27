// Regression (impostazioni, testo di sistema al 200% su 320x568): le righe di
// Preferenze dimensionavano i loro figli alla loro larghezza naturale — la
// riga etichetta/valore di uno slider (`_sliderTile`) e la riga dei colori
// dei sottotitoli — quindi con la scala di sistema ingrandita il valore
// dello slider e i campioni colore uscivano dalla riga (RenderFlex
// overflowed on the right): il numero che l'utente sta regolando era tagliato.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_preferences_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Il font dell'app (DMSans, asset del repo): senza, flutter_test usa un
  // glyph largo ~2x e le misure in larghezza sono gonfiate.
  setUpAll(() async {
    final loader = FontLoader(AppTheme.bodyFont);
    for (final f in const [
      'DMSans-Regular',
      'DMSans-Medium',
      'DMSans-SemiBold',
      'DMSans-Bold',
    ]) {
      loader.addFont(rootBundle.load('assets/fonts/DMSans/$f.ttf'));
    }
    await loader.load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(prefs);
    final auth = AuthInterceptor()..setCredentials('jwt', 'p1');
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, auth, (_, __) async {}));
  });

  tearDown(() async => getIt.reset());

  testWidgets('Preferenze a 320x568 con testo al 200% non fa overflow',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Builder(
        builder: (ctx) => MediaQuery(
          data: MediaQuery.of(ctx)
              .copyWith(textScaler: const TextScaler.linear(2.0)),
          child: const MobilePreferencesScreen(),
        ),
      ),
    ));
    await tester.pump();

    final errs = <String>[];
    void drain() {
      for (;;) {
        final e = tester.takeException();
        if (e == null) break;
        final s = '$e';
        final where = RegExp(r'[A-Za-z_][\w/]*\.dart:\d+(?::\d+)?')
                .firstMatch(s)
                ?.group(0) ??
            '';
        errs.add('${s.split('\n').first.trim()} @$where');
      }
    }

    drain();
    // Le righe sotto la piega non sono costruite: senza scroll il test non
    // guarda metà della pagina.
    final scrollable = find.byType(Scrollable).first;
    for (var i = 0; i < 14; i++) {
      await tester.drag(scrollable, const Offset(0, -300));
      await tester.pump(const Duration(milliseconds: 50));
      drain();
    }

    expect(find.text('Preferenze'), findsOneWidget,
        reason: 'la schermata non è mai stata costruita');
    expect(errs, isEmpty,
        reason: 'le righe a larghezza fissa non contengono '
            'etichetta e valore a scala 200%');
  });
}
