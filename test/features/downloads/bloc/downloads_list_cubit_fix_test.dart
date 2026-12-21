// Regression test for the "cancel/delete fails silently" defect: a
// cancel/delete the server refused must reach the caller as a failure,
// otherwise downloads_page.dart's `_run` snackbar can never fire and the TV
// action dialog's call shows nothing at all.
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show DownloadInfo, ListDownloadsResponse;
import 'package:pileus/features/downloads/bloc/downloads_list_cubit.dart';
import 'package:pileus/features/downloads/bloc/downloads_list_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted [MediaRepository] — same "subclass, override only what's called"
/// approach as download_options_cubit_test.dart's. [actionOk] is what
/// cancelDownload/deleteDownload answer: the real repository turns *every*
/// failure (unreachable server, dead session, download already gone
/// server-side, ok=false) into `false`, never into a throw.
class _ScriptedMediaRepository extends MediaRepository {
  _ScriptedMediaRepository(super.prefs, super.interceptor,
      {this.actionOk = false});

  final bool actionOk;
  final List<String> cancelled = [];
  final List<String> deleted = [];

  @override
  Future<bool> cancelDownload(String downloadId) async {
    cancelled.add(downloadId);
    return actionOk;
  }

  @override
  Future<bool> deleteDownload(String downloadId) async {
    deleted.add(downloadId);
    return actionOk;
  }

  @override
  Future<ListDownloadsResponse> listDownloads() async => ListDownloadsResponse(
        downloads: [
          DownloadInfo(downloadId: 'd1', title: 'T d1', status: 'running'),
        ],
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('DownloadsListCubit — a refused cancel/delete reaches the caller', () {
    test('F2 — cancel: the server refused it, the caller sees a failure',
        () async {
      final cubit = DownloadsListCubit(
          _ScriptedMediaRepository(prefs, AuthInterceptor()));
      addTearDown(cubit.close);

      await expectLater(cubit.cancelDownload('d1'), throwsA(anything));
    });

    test('F2 — delete: same, and it is the irreversible one', () async {
      final cubit = DownloadsListCubit(
          _ScriptedMediaRepository(prefs, AuthInterceptor()));
      addTearDown(cubit.close);

      await expectLater(cubit.deleteDownload('d1'), throwsA(anything));
    });

    test('a cancel the server accepted still completes silently', () async {
      final repo =
          _ScriptedMediaRepository(prefs, AuthInterceptor(), actionOk: true);
      final cubit = DownloadsListCubit(repo);
      addTearDown(cubit.close);

      await cubit.cancelDownload('d1');

      expect(repo.cancelled, ['d1']);
      expect(cubit.state, isA<DownloadsListLoaded>());
    });
  });
}
