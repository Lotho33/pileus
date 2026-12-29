// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/desktop/desktop_settings_pane.dart';
import 'package:pileus/features/auth/bloc/auth_bloc.dart';
import 'package:pileus/features/auth/bloc/auth_state.dart';
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/settings/bloc/profile_management_cubit.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';

/// Impostazioni → Riproduzione: dragging «Riserva di riproduzione» used to
/// call _s.setVodBufferSec (a SharedPreferences.setInt, i.e. a disk write on
/// desktop/linux) on every pointer move of the gesture, even when the value
/// rounded to 5 s had not changed. One second of drag = dozens of writes for
/// a handful of distinct values.

class _CountingSettingsRepo extends SettingsRepository {
  _CountingSettingsRepo(SharedPreferences prefs)
      : super(prefs, AuthInterceptor(), (_, __) async {});

  final List<int> vodWrites = [];
  final List<int> liveWrites = [];

  @override
  Future<void> setVodBufferSec(int v) {
    vodWrites.add(v);
    return super.setVodBufferSec(v);
  }

  @override
  Future<void> setLiveBufferSec(int v) {
    liveWrites.add(v);
    return super.setLiveBufferSec(v);
  }
}

AuthRepository _buildRepo(SharedPreferences prefs) => AuthRepository(
      prefs,
      AuthGrpcClient(ClientChannel('localhost', port: 0), AuthInterceptor()),
      AuthInterceptor(),
    );

/// Stubbing AuthBloc's state avoids running the real AppStartedEvent handler;
/// the playback section is the pane's default section, so no nav tap is needed.
class _StubAuthBloc extends AuthBloc {
  _StubAuthBloc(this.activeProfileId) : super(getIt<AuthRepository>());

  final String activeProfileId;

  @override
  AuthState get state =>
      AuthenticatedState(jwt: 'jwt', activeProfileId: activeProfileId);
}

Future<_CountingSettingsRepo> _pumpPlaybackSection(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // The section nav is a fixed 220 px column and the test font is wider than
  // the real one: at scale 1 the nav labels overflow the Row.
  tester.platformDispatcher.textScaleFactorTestValue = 0.6;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await getIt.reset();
  getIt.registerSingleton<SharedPreferences>(prefs);
  getIt.registerLazySingleton<AuthRepository>(() => _buildRepo(prefs));
  getIt.registerFactory<ProfileManagementCubit>(ProfileManagementCubit.new);
  final repo = _CountingSettingsRepo(prefs);
  getIt.registerSingleton<SettingsRepository>(repo);
  addTearDown(getIt.reset);

  final bloc = _StubAuthBloc('p1');
  addTearDown(bloc.close);
  await tester.pumpWidget(BlocProvider<AuthBloc>.value(
    value: bloc,
    child: const MaterialApp(
      home: Scaffold(body: DesktopSettingsPane()),
    ),
  ));
  await tester.pump();
  return repo;
}

/// Finds the «Riserva di riproduzione (live)»/«Riserva di riproduzione» slider
/// by walking the widgets: _SliderRow is private, so the Slider is located by
/// the label next to it in the same column.
Finder _sliderForRow(String label) {
  final columns = find.byType(Column);
  for (final el in columns.evaluate()) {
    final texts = el.widget as Column;
    final hasLabel = texts.children
        .whereType<Row>()
        .any((r) => r.children.whereType<Text>().any((t) => t.data == label));
    if (hasLabel) {
      final slider = texts.children.whereType<Slider>().toList();
      if (slider.length == 1) {
        return find.byWidget(slider.first);
      }
    }
  }
  throw StateError('slider for "$label" not found');
}

Future<void> _dragSlider(WidgetTester tester, Finder slider, int steps,
    {double from = 0.1, double to = 0.9}) async {
  final box = tester.getRect(slider);
  final y = box.center.dy;
  final gesture =
      await tester.startGesture(Offset(box.left + box.width * from, y));
  for (var i = 1; i <= steps; i++) {
    final t = from + (to - from) * i / steps;
    await gesture.moveTo(Offset(box.left + box.width * t, y));
    await tester.pump();
  }
  await gesture.up();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'trascinando «Riserva di riproduzione» si scrive solo quando il '
      'valore arrotondato cambia', (tester) async {
    final repo = await _pumpPlaybackSection(tester);

    await _dragSlider(tester, _sliderForRow('Riserva di riproduzione'), 40);

    final writes = repo.vodWrites;
    final distinct = writes.toSet().toList();
    expect(writes, isNotEmpty, reason: 'the drag never reached the slider');
    // One write per distinct value: no redundant write per pointer event.
    expect(writes.length, distinct.length,
        reason: 'writes=$writes distinct=$distinct');
  });

  testWidgets(
      'trascinando «Riserva di riproduzione (live)» si scrive solo quando il '
      'valore cambia', (tester) async {
    final repo = await _pumpPlaybackSection(tester);

    // A slow, precise drag: many pointer events, few distinct integer values.
    await _dragSlider(
        tester, _sliderForRow('Riserva di riproduzione (live)'), 40,
        from: 0.45, to: 0.55);

    final writes = repo.liveWrites;
    final distinct = writes.toSet().toList();
    expect(writes, isNotEmpty, reason: 'the drag never reached the slider');
    expect(writes.length, distinct.length,
        reason: 'writes=$writes distinct=$distinct');
  });
}
