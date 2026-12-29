import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:grpc/grpc.dart' show GrpcError;

import '../../../core/app_lifecycle.dart';
import '../../../core/grpc/clients/media_client.dart' show DownloadInfo;
import '../../../core/grpc/grpc_errors.dart';
import '../../audio/audio_downloads.dart';
import '../../media/data/media_repository.dart';
import '../data/downloaded_index.dart';
import '../data/downloads_local_index.dart';
import '../device/device_downloads.dart';
import 'downloads_list_state.dart';

/// Drives the "Download" page: one ListDownloads on start, then a poll every
/// [pollInterval] (contract: "aggiornato ogni 2-3 s mentre la pagina è
/// aperta") for as long as this cubit is alive — the page starts it in
/// initState and closes it in dispose, same lifecycle as every other
/// screen-scoped Cubit in the app.
class DownloadsListCubit extends Cubit<DownloadsListState> {
  final MediaRepository _repo;
  final Duration pollInterval;
  // Nullable: the ack queue / quality-changed detection are meaningful only
  // once a platform actually fetches files to the device (Phase 2, not
  // built yet) — TV, which never does, can use this cubit with none.
  final DownloadsLocalIndex? localIndex;
  // Optional "is this page actually on screen" gate, skipped on every tick:
  // a caller that keeps this cubit alive while its page is not visible
  // (the desktop shell's IndexedStack pane, /player pushed on top of it)
  // would otherwise poll ListDownloads every [pollInterval] for the whole
  // session. Same gate as live_rows_refresher.dart:_tick. Null = always.
  final bool Function()? isVisible;
  Timer? _timer;
  bool _polling = false;

  DownloadsListCubit(
    this._repo, {
    this.pollInterval = const Duration(seconds: 3),
    this.localIndex,
    this.isVisible,
  }) : super(const DownloadsListLoading());

  void start() {
    _refresh();
    // Best-effort, fire-and-forget — a failed ack just stays pending and
    // gets retried the next time this runs (contract: "riprova al prossimo
    // avvio online"). Ideally this also runs once at app startup, not only
    // when the user happens to open this page; tracked as a Phase 2 wiring
    // task alongside the rest of the local-download bookkeeping.
    localIndex?.syncPendingAcks(_repo);
    _timer?.cancel();
    _timer = Timer.periodic(pollInterval, (_) => _poll());
  }

  // A tick skips while the previous ListDownloads is still out (a slow
  // server or Wi-Fi would otherwise stack one call every [pollInterval]),
  // while the app is in the background, where nobody sees the page, and
  // while the owner says the page itself is not on screen.
  Future<void> _poll() async {
    if (_polling) return;
    if (AppLifecycleReactor.instance.isBackgrounded) return;
    final visible = isVisible;
    if (visible != null && !visible()) return;
    _polling = true;
    try {
      await _refresh();
    } finally {
      _polling = false;
    }
  }

  /// True when this device already has a copy of [info] AND the server's
  /// current quality_label no longer matches what was saved when this
  /// device fetched it — the downloads page offers "Scarica di nuovo in
  /// qualità migliore" for this (contract point 5).
  bool hasQualityUpgrade(DownloadInfo info) =>
      localIndex?.hasQualityChanged(info.downloadId, info.qualityLabel) ??
      false;

  int _shown = 0;

  Future<void> _refresh() async {
    final index = DownloadedIndex.instance;
    final asked = index.ask();
    final profile = index.profile;
    try {
      final resp = await _repo.listDownloads();
      index.take(resp.downloads, asked, profile);
      // A tick from before a delete, answered after the list that followed it.
      if (isClosed || asked < _shown) return;
      _shown = asked;
      emit(DownloadsListLoaded(
        downloads: resp.downloads,
        serverFreeBytes: resp.serverFreeBytes.toInt(),
        quotaBytes: resp.quotaBytes.toInt(),
        usedBytes: resp.usedBytes.toInt(),
      ));
    } catch (e) {
      if (isClosed) return;
      if (isUnavailable(e)) {
        emit(const DownloadsListInactive());
        return;
      }
      // A poll tick that fails transiently (Wi-Fi blip) shouldn't blank out
      // an already-loaded list — only the very first load (still in
      // DownloadsListLoading) surfaces the error state.
      if (state is DownloadsListLoading) {
        emit(DownloadsListError(grpcMessage(e)));
      }
    }
  }

  // MediaRepository.cancelDownload/deleteDownload answer `false` for *every*
  // failure — unreachable server, dead session, download already gone
  // server-side, ok=false — and never throw (see their doc). Dropping that
  // bool here left the callers with nothing to catch: a refused
  // cancel/delete looked exactly like a successful one, so the snackbar in
  // downloads_page.dart's `_run` could never fire and the TV action dialog
  // showed nothing at all. Re-raise so the failure reaches the user; the
  // refresh still runs first, so the row shows the truth either way.
  void _refused(bool ok) {
    if (!ok) throw const GrpcError.unknown('il server non ha completato');
  }

  Future<void> cancelDownload(String downloadId) async {
    final ok = await _repo.cancelDownload(downloadId);
    if (ok) AudioDownloads.instance.forget(downloadId);
    await _refresh();
    _refused(ok);
  }

  Future<void> deleteDownload(String downloadId) async {
    final ok = await _repo.deleteDownload(downloadId);
    if (ok) AudioDownloads.instance.forget(downloadId);
    await _refresh();
    // Gone from the server: a copy that never completed can no longer be
    // resumed from its `.part`, and no screen lists a partial (it has no
    // local record), so it goes with the download — both the page's "Elimina"
    // and the TV one are reached here.
    if (ok) await DeviceDownloads.instance.discardPartial(downloadId);
    _refused(ok);
  }

  /// Stops a copy on its way to this device. A song's would start again by
  /// itself at the next poll of AudioDownloads, if it weren't told.
  Future<void> cancelCopy(String downloadId) async {
    AudioDownloads.instance.forget(downloadId);
    await DeviceDownloads.instance.cancel(downloadId);
  }

  /// Takes this device's copy away; the server's stays.
  Future<void> removeLocal(String downloadId) async {
    await DeviceDownloads.instance.removeLocal(downloadId);
    AudioDownloads.instance.forget(downloadId);
  }

  @override
  Future<void> close() {
    _timer?.cancel();
    return super.close();
  }
}
