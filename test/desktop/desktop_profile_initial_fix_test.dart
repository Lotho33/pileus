// Profiles with no picture were an empty square on the desktop: now the
// initial on the profile's own colour, as on the phone.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/desktop/desktop_profiles_screen.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/mobile/mobile_profiles_screen.dart';
import 'package:pileus/shared/widgets/profile_initial.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Auth extends Fake implements AuthBloc {
  @override
  AuthState get state => ProfileSelectionRequired([
        LocalProfile()
          ..profileId = '1'
          ..profileName = ' élodie',
        LocalProfile()
          ..profileId = '2'
          ..profileName = 'Bruno'
          ..avatarUrl = 'avatar://3',
      ]);
  @override
  Stream<AuthState> get stream => const Stream.empty();
  @override
  Future<void> close() async {}
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    getIt
      ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance())
      ..registerSingleton<AuthBloc>(_Auth());
  });
  tearDown(getIt.reset);

  Future<Gradient?> initialOn(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(
        home: BlocProvider<AuthBloc>.value(
            value: getIt<AuthBloc>(), child: page)));
    await tester.pump(const Duration(seconds: 1));
    // Only the one without a picture.
    expect(find.byType(ProfileInitial), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(ProfileInitial), matching: find.text('É')),
        findsOneWidget);
    final box = tester.widget<DecoratedBox>(find.descendant(
        of: find.byType(ProfileInitial), matching: find.byType(DecoratedBox)));
    return (box.decoration as BoxDecoration).gradient;
  }

  testWidgets('a profile without a picture shows its initial', (tester) async {
    final desktop = await initialOn(tester, const DesktopProfilesScreen());
    final phone = await initialOn(tester, const MobileProfilesScreen());
    expect(desktop, phone);
  });
}
