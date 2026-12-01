// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:pileus/mobile/mobile_preferences_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phone Preferenze: the page builds (a build error shows as a grey page in
/// release), with no "Resa fluida" outside the web.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(prefs);
    final auth = AuthInterceptor()..setCredentials('jwt', 'p1');
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, auth, (_, __) async {}));
  });

  testWidgets('builds without errors', (t) async {
    await t.pumpWidget(const MaterialApp(home: MobilePreferencesScreen()));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Preferenze'), findsOneWidget);
    expect(find.text('Resa fluida'), findsNothing);
  });
}
