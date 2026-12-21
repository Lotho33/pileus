import 'package:fixnum/fixnum.dart' show Int64;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show
        CreateDownloadsRequest,
        CreateDownloadsResponse,
        DownloadOptionsResponse,
        DownloadTrack,
        DownloadVariant,
        StreamSource,
        StreamsResponse;
import 'package:pileus/features/downloads/bloc/download_options_cubit.dart';
import 'package:pileus/features/downloads/presentation/download_options_sheet.dart';
import 'package:pileus/features/downloads/presentation/tv_download_options_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/shared/widgets/settings/settings_nav_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Regression test for the reported problem: with "Scarica la stagione", if
/// every candidate's GetStreams fails, _confirmGroup used to exit silently
/// (`catch (_) {}` + `if (targets.isEmpty) return;`) — no download created
/// and no message shown. Both the sheet and the TV screen must now report
/// the failure instead.
///
/// _ScriptedMediaRepository — same "subclass, override only what's called"
/// approach as download_options_cubit_test.dart.
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor);

  final List<CreateDownloadsRequest> createDownloadsRequests = [];

  @override
  Future<StreamsResponse> getStreams(String pluginId, String mediaId) async {
    // Only the episode the sheet/screen was opened for resolves; every
    // other candidate's GetStreams fails like an unreachable server.
    if (mediaId == 'ep1') {
      return StreamsResponse(sources: [StreamSource(id: 's1', label: '1080p')]);
    }
    throw const GrpcError.unavailable('server irraggiungibile');
  }

  @override
  Future<DownloadOptionsResponse> getDownloadOptions(
          String pluginId, String streamId) async =>
      DownloadOptionsResponse(
        available: true,
        variants: [
          DownloadVariant(
              id: 'v1', label: '1080p', estimatedBytes: Int64(1000)),
        ],
        audio: [
          DownloadTrack(id: 'a1', language: 'ita', isDefault: true),
        ],
        serverFreeBytes: Int64(1000000),
      );

  @override
  Future<CreateDownloadsResponse> createDownloads(
      CreateDownloadsRequest request) async {
    createDownloadsRequests.add(request);
    return CreateDownloadsResponse(
        downloads: [], estimatedTotalBytes: Int64(0));
  }
}

const _target = DownloadTarget(
  mediaId: 'ep1',
  streamId: 's1',
  parentId: 'series1',
  title: 'Episodio 1',
  seasonNumber: 1,
  episodeNumber: 1,
);

// The season group with the opened episode (ep1) NOT first: the first
// candidate's GetStreams failure breaks the loop before ep1 — already
// resolved, reused as-is — is reached, so targets ends up empty. That is
// the reported scenario (server down/unreachable while confirming a season).
DownloadBatchGroup _seasonGroup() => const DownloadBatchGroup(
      label: 'Scarica la stagione (2 episodi)',
      candidates: [
        DownloadBatchCandidate(
          mediaId: 'ep2',
          parentId: 'series1',
          title: 'Episodio 2',
          seasonNumber: 1,
          episodeNumber: 2,
        ),
        DownloadBatchCandidate(
          mediaId: 'ep1',
          parentId: 'series1',
          title: 'Episodio 1',
          seasonNumber: 1,
          episodeNumber: 1,
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ScriptedMediaRepository repo;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repo = _ScriptedMediaRepository(prefs, AuthInterceptor());
    getIt.registerSingleton<MediaRepository>(repo);
  });

  tearDown(() async {
    getIt.reset();
  });

  testWidgets(
      'sheet: "Scarica la stagione" with every GetStreams failing '
      'shows a snackbar instead of silence', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () => showDownloadOptionsSheet(
              context,
              pluginId: 'p1',
              preferredSourceLabel: '',
              target: _target,
              batchGroups: [_seasonGroup()],
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle(); // sheet opens, options load → Ready

    await tester.tap(
        find.widgetWithText(ChoiceChip, 'Scarica la stagione (2 episodi)'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Scarica'));
    await tester.pumpAndSettle(); // batch resolution: every GetStreams fails

    expect(find.textContaining('Impossibile recuperare le sorgenti'),
        findsOneWidget);
    expect(repo.createDownloadsRequests, isEmpty);

    // Let the snackbar's removal timer fire so the test doesn't end with a
    // pending timer.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('TV: same all-failed case on tv_download_options_screen',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: TvDownloadOptionsScreen(
        pluginId: 'p1',
        target: _target,
        batchGroups: [_seasonGroup()],
      ),
    ));
    await tester.pumpAndSettle(); // target GetStreams + options load → Ready

    final cycleRow = find.widgetWithText(SettingsNavRow, 'Cosa scaricare');
    await tester.ensureVisible(cycleRow);
    await tester.tap(cycleRow);
    await tester.pumpAndSettle(); // cycles to the season group

    final confirmRow = find.widgetWithText(SettingsNavRow, 'Scarica');
    await tester.ensureVisible(confirmRow);
    await tester.tap(confirmRow);
    await tester.pumpAndSettle(); // batch resolution: every GetStreams fails

    expect(find.textContaining('Impossibile recuperare le sorgenti'),
        findsOneWidget);
    expect(repo.createDownloadsRequests, isEmpty);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
