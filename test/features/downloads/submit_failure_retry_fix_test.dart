// Regression test for the reported problem: after "Download non avviato"
// there was no way to retry and every choice was lost — the cubit stayed in
// DownloadOptionsSubmitFailed forever, the phone pane offered only "Chiudi"
// and the TV pane had no action at all (its auto-pop fires on Submitted
// only), and reopening the sheet/screen builds a fresh DownloadOptionsCubit
// so variant/audio/subtitles/schedule are back to their defaults.
//
// What is NOT part of this bug and stays as it is: a FAILED_PRECONDITION
// refusal (quota full, disk margin, not downloadable) is a deliberate dead
// end — download_options_state.dart's own doc says "no retry" and
// download_options_cubit_test.dart asserts it ("never retried"). Only the
// transient failures (server unreachable, timeout, connection dropped
// halfway) get the retry, and those are exactly the ones whose grpcMessage
// text already ends with "Riprova.".
import 'package:fixnum/fixnum.dart' show Int64;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CreateDownloadRequest,
        DownloadInfo,
        DownloadOptionsResponse,
        DownloadTrack,
        DownloadVariant,
        StreamSource,
        StreamsResponse;
import 'package:pileus/features/downloads/bloc/download_options_cubit.dart';
import 'package:pileus/features/downloads/bloc/download_options_state.dart';
import 'package:pileus/features/downloads/download_format.dart'
    show DownloadScheduleKind;
import 'package:pileus/features/downloads/presentation/download_options_sheet.dart';
import 'package:pileus/features/downloads/presentation/tv_download_options_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/shared/widgets/settings/settings_nav_row.dart';
import 'package:pileus/shared/widgets/settings/settings_toggle_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// _ScriptedMediaRepository — same "subclass, override only what's called"
/// approach as download_options_cubit_test.dart's. [failures] is how many of
/// the CreateDownload calls throw: 1 is the reported scenario (the first
/// attempt fails, a retry afterwards would succeed).
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor,
      {required this.createError});

  final Object? createError;
  final int failures = 1;
  final List<CreateDownloadRequest> createRequests = [];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async =>
      StreamsResponse(sources: [StreamSource(id: 's1', label: '1080p')]);

  @override
  Future<DownloadOptionsResponse> getDownloadOptions(
          String pluginId, String streamId) async =>
      DownloadOptionsResponse(
        available: true,
        variants: [
          DownloadVariant(
              id: 'v1', label: '1080p', estimatedBytes: Int64(1000)),
          DownloadVariant(
              id: 'v2', label: '720p', estimatedBytes: Int64(500)),
        ],
        audio: [
          DownloadTrack(
              id: 'a1', language: 'ita', isDefault: true,
              estimatedBytes: Int64(50)),
          // Non-default, so toggleAudio() on it really changes the selection.
          DownloadTrack(
              id: 'a2', language: 'eng', estimatedBytes: Int64(50)),
        ],
        // Language alone ('ita'), unlike the audio row's 'ita · 50 B', so a
        // widget test can tell the two apart with an exact-text finder.
        subtitles: [DownloadTrack(id: 't1', language: 'ita')],
        preferredHours: '02:00-06:00',
        serverFreeBytes: Int64(1000000),
      );

  @override
  Future<DownloadInfo> createDownload(CreateDownloadRequest request) async {
    createRequests.add(request);
    if (createError != null && createRequests.length <= failures) {
      throw createError!;
    }
    return DownloadInfo(downloadId: 'd1', status: 'queued');
  }
}

const _target = DownloadTarget(
  mediaId: 'ep1',
  streamId: 's1',
  parentId: 'series1',
  title: 'Episodio 1',
);

/// The message grpcMessage builds for a transport failure — it already tells
/// the user to retry, which is why the pane has to offer it.
const _unreachable = 'Impossibile raggiungere il server. Riprova.';

/// The picker is a lazily built ListView, so its last row ("Scarica") is not
/// in the tree until the list is scrolled down to it.
Future<void> _scrollToConfirm(WidgetTester tester) async {
  final confirm = find.widgetWithText(SettingsNavRow, 'Scarica');
  for (var i = 0; i < 10 && confirm.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(confirm);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late _ScriptedMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    getIt.registerSingleton<SharedPreferences>(prefs);
  });

  tearDown(() => getIt.reset());

  group('DownloadOptionsCubit — a failed submit can be retried', () {
    test('a transient failure is marked retryable and retryAfterFailure() '
        'hands the picker back with the choices intact', () async {
      repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
          createError: const GrpcError.unavailable('Error connecting: socket'));
      final cubit = DownloadOptionsCubit(repo, pluginId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');

      cubit.selectVariant('v2');
      cubit.toggleSubtitle('t1');
      cubit.setSchedulePreferredWindow();

      await cubit.confirmSingle(_target);

      expect(cubit.state, isA<DownloadOptionsSubmitFailed>());
      final failed = cubit.state as DownloadOptionsSubmitFailed;
      expect(failed.retryable, isTrue);
      expect(failed.message, _unreachable);

      cubit.retryAfterFailure();

      final ready = cubit.state as DownloadOptionsReady;
      expect(ready.selectedVariantId, 'v2');
      expect(ready.selectedSubtitleIds, {'t1'});
      expect(ready.scheduleKind, DownloadScheduleKind.preferredWindow);

      // The retry really sends what was kept, not the defaults.
      await cubit.confirmSingle(_target);
      expect(repo.createRequests.length, 2);
      expect(repo.createRequests.last.variantId, 'v2');
      expect(repo.createRequests.last.subtitleIds, ['t1']);
      expect(repo.createRequests.last.usePreferredHours, isTrue);
      expect(cubit.state, isA<DownloadOptionsSubmitted>());
    });

    test('a batch failure keeps the same choices for a re-confirm', () async {
      repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
          createError: const GrpcError.custom(
              StatusCode.deadlineExceeded, 'Deadline exceeded'));
      final cubit = DownloadOptionsCubit(repo, pluginId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');

      cubit.toggleAudio('a2');
      cubit.toggleSubtitle('t1');
      await cubit.confirmBatch([
        _target,
        const DownloadTarget(mediaId: 'ep2', streamId: 's2')
      ]);

      expect((cubit.state as DownloadOptionsSubmitFailed).retryable, isTrue);

      cubit.retryAfterFailure();
      final ready = cubit.state as DownloadOptionsReady;
      expect(ready.selectedAudioIds, {'a1', 'a2'}); // a1 pre-selected + a2
      expect(ready.selectedSubtitleIds, {'t1'});
    });

    test('CONTROL: FAILED_PRECONDITION stays the dead end it always was',
        () async {
      repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
          createError: const GrpcError.custom(
              StatusCode.failedPrecondition, 'spazio insufficiente'));
      final cubit = DownloadOptionsCubit(repo, pluginId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');

      await cubit.confirmSingle(_target);

      final failed = cubit.state as DownloadOptionsSubmitFailed;
      expect(failed.message, 'spazio insufficiente');
      expect(failed.retryable, isFalse);
      expect(repo.createRequests.length, 1);
    });
  });

  testWidgets('sheet: a transient submit failure offers "Riprova" and keeps '
      'the choices instead of only "Chiudi"', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
        createError: const GrpcError.unavailable('Error connecting: socket'));
    getIt.registerSingleton<MediaRepository>(repo);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showDownloadOptionsSheet(
              context,
              pluginId: 'p1',
              preferredSourceLabel: '',
              target: _target,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle(); // sheet opens, options load → Ready

    const subtitleChip = 'ita';
    const windowChip = 'Fascia consigliata (02:00-06:00)';
    await tester.tap(find.widgetWithText(FilterChip, subtitleChip));
    await tester.tap(find.widgetWithText(ChoiceChip, windowChip));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Scarica'));
    await tester.pumpAndSettle(); // CreateDownload throws

    expect(find.text('Download non avviato'), findsOneWidget);
    final retry = find.widgetWithText(FilledButton, 'Riprova');
    expect(retry, findsOneWidget);

    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.text('Download non avviato'), findsNothing);
    // Back in the picker with what the user had chosen still selected.
    expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, subtitleChip))
            .selected,
        isTrue);
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, windowChip))
            .selected,
        isTrue);
  });

  testWidgets('TV: a transient submit failure shows a focusable "Riprova" '
      'row that puts the picker back', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
        createError: const GrpcError.unavailable('Error connecting: socket'));
    getIt.registerSingleton<MediaRepository>(repo);

    await tester.pumpWidget(const MaterialApp(
      home: TvDownloadOptionsScreen(pluginId: 'p1', target: _target),
    ));
    await tester.pumpAndSettle(); // target GetStreams + options load → Ready

    await tester.tap(find.widgetWithText(SettingsToggleRow, 'ita'));
    await tester.pumpAndSettle();

    final confirm = find.widgetWithText(SettingsNavRow, 'Scarica');
    await _scrollToConfirm(tester);
    await tester.tap(confirm);
    await tester.pumpAndSettle(); // CreateDownload throws

    expect(find.text('Download non avviato'), findsOneWidget);
    final retry = find.widgetWithText(SettingsNavRow, 'Riprova');
    expect(retry, findsOneWidget);

    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.text('Download non avviato'), findsNothing);
    expect(
        tester
            .widget<SettingsToggleRow>(
                find.widgetWithText(SettingsToggleRow, 'ita'))
            .value,
        isTrue);
  });

  testWidgets('TV CONTROL: a FAILED_PRECONDITION refusal still has no action',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor(),
        createError: const GrpcError.custom(
            StatusCode.failedPrecondition, 'spazio insufficiente'));
    getIt.registerSingleton<MediaRepository>(repo);

    await tester.pumpWidget(const MaterialApp(
      home: TvDownloadOptionsScreen(pluginId: 'p1', target: _target),
    ));
    await tester.pumpAndSettle();

    final confirm = find.widgetWithText(SettingsNavRow, 'Scarica');
    await _scrollToConfirm(tester);
    await tester.tap(confirm);
    await tester.pumpAndSettle();

    expect(find.text('Download non avviato'), findsOneWidget);
    expect(find.text('spazio insufficiente'), findsOneWidget);
    expect(find.widgetWithText(SettingsNavRow, 'Riprova'), findsNothing);
  });
}