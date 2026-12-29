// «Cambia server» under the TV profiles: a single OK lost the pairing. It asks
// first, as in Impostazioni, with the focus on «Annulla».
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_event.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/presentation/profile_selection_screen.dart';

class _Auth extends Fake implements AuthBloc {
  final events = <AuthEvent>[];
  @override
  AuthState get state => ProfileSelectionRequired([
        LocalProfile()
          ..profileId = '1'
          ..profileName = 'Anna',
      ]);
  @override
  Stream<AuthState> get stream => const Stream.empty();
  @override
  void add(AuthEvent event) => events.add(event);
  @override
  Future<void> close() async {}
}

void main() {
  testWidgets('one OK only asks; Annulla has the focus', (tester) async {
    final auth = _Auth();
    getIt.registerSingleton<AuthBloc>(auth);
    addTearDown(getIt.reset);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(BlocProvider<AuthBloc>.value(
        value: auth, child: const MaterialApp(home: ProfileSelectionScreen())));
    Future<void> press(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    int asked() => auth.events.whereType<ChangeServerEvent>().length;
    await tester.pump(const Duration(milliseconds: 400));
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(asked(), 0);
    expect(find.text('Cambiare server?'), findsOneWidget);
    // A second OK by mistake: «Annulla».
    await press(LogicalKeyboardKey.select);
    expect(find.text('Cambiare server?'), findsNothing);
    expect(asked(), 0);
    // Back closes it too, and the focus is where it was.
    await press(LogicalKeyboardKey.select);
    expect(find.text('Cambiare server?'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('Cambiare server?'), findsNothing);
    // On purpose.
    await press(LogicalKeyboardKey.select);
    expect(find.text('Cambiare server?'), findsOneWidget);
    await press(LogicalKeyboardKey.arrowRight);
    // The test font is wide: the buttons may stand one under the other.
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.select);
    expect(asked(), 1);
  });
}
