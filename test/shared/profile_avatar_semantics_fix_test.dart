// The avatars offered when creating a profile or changing its picture are only
// drawings: a screen reader stopped on ten buttons saying nothing. The
// profiles themselves always told their name; kept here so they still do.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/db/models/local_profile.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/desktop/desktop_profiles_screen.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/presentation/profile_selection_screen.dart';
import 'package:pileus/mobile/mobile_profiles_screen.dart';
import 'package:pileus/shared/widgets/avatar_picker_dialog.dart';
import 'package:pileus/shared/widgets/default_avatars.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Auth extends Fake implements AuthBloc {
  @override
  AuthState get state => ProfileSelectionRequired([
        LocalProfile()
          ..profileId = '1'
          ..profileName = 'Anna'
          ..avatarUrl = 'avatar://3',
        LocalProfile()
          ..profileId = '2'
          ..profileName = 'Bruno'
          ..pinProtected = true,
      ]);
  @override
  Stream<AuthState> get stream => const Stream.empty();
  @override
  Future<void> close() async {}
}

/// Every node a screen reader stops on: its label, "!" if it says nothing
/// though it can be tapped, "[b]" when it is announced as a button.
List<String> spoken(WidgetTester tester) {
  final out = <String>[];
  void walk(SemanticsNode n) {
    final d = n.getSemanticsData();
    final tap = d.hasAction(SemanticsAction.tap);
    if (d.label.isNotEmpty || d.tooltip.isNotEmpty || tap) {
      out.add('${d.label}${d.tooltip.isEmpty ? '' : '<${d.tooltip}>'}'
              '${tap ? ' [tap]' : ''}${d.flagsCollection.isButton ? ' [b]' : ''}'
          .replaceAll('\n', '|'));
    }
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  var root = tester.getSemantics(find.byType(Navigator).first);
  while (root.parent != null) {
    root = root.parent!;
  }
  walk(root);
  return out;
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

  Future<List<String>> read(WidgetTester tester, Widget page, Size size) async {
    final h = tester.ensureSemantics();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        home: BlocProvider<AuthBloc>.value(
            value: getIt<AuthBloc>(), child: page)));
    await tester.pump(const Duration(seconds: 1));
    final r = spoken(tester);
    h.dispose();
    return r;
  }

  void bothNamed(List<String> said) {
    for (final name in ['Anna', 'Bruno']) {
      expect(said, contains(matches('$name.*\\[tap\\]')));
    }
  }

  testWidgets('the profiles say their name on the phone', (t) async {
    bothNamed(
        await read(t, const MobileProfilesScreen(), const Size(414, 894)));
  });
  testWidgets('the profiles say their name on the desktop', (t) async {
    bothNamed(
        await read(t, const DesktopProfilesScreen(), const Size(1280, 800)));
  });
  testWidgets('the profiles say their name on the TV', (t) async {
    bothNamed(
        await read(t, const ProfileSelectionScreen(), const Size(1280, 720)));
  });

  testWidgets('every avatar to choose from has a name of its own', (t) async {
    final h = t.ensureSemantics();
    await t.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => TextButton(
                onPressed: () => showAvatarPicker(c,
                    title: 'Avatar di Anna', initialName: 'Anna'),
                child: const Text('apri')))));
    await t.tap(find.text('apri'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final buttons = spoken(t).where((s) => s.endsWith('[tap] [b]')).toList();
    expect(buttons.where((s) => s.startsWith(' ')), isEmpty);
    expect(buttons, contains('Iniziale del nome [tap] [b]'));
    expect(buttons, contains('Razzo [tap] [b]'));
    // The initial, the drawings, "Annulla".
    expect(buttons.toSet(), hasLength(kDefaultAvatars.length + 2));
    h.dispose();
  });
}
