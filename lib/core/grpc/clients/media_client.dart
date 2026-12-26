import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:grpc/service_api.dart';

import '../../utils/metrics.dart';
import '../../utils/perf_log.dart';
import '../auth_interceptor.dart';
import '../episode_numbering.dart';
import '../request_gate.dart';
import '../generated/media.pbgrpc.dart';

export '../generated/media.pbgrpc.dart'
    show
        LogoMeta,
        RemoteTrack,
        RemotePlay,
        RemotePlayerState,
        RemotePlayerState_Phase,
        RemoteTarget,
        RemoteAccess,
        RemoteAction,
        RemoteCommand,
        PollRemoteRequest,
        PollRemoteResponse,
        ListRemoteTargetsResponse,
        SendRemoteCommandResponse,
        WatchRemoteStateResponse,
        RequestRemoteAccessResponse,
        CatalogItem,
        EpisodeInfo,
        MyListItem,
        NewEpisode,
        NewEpisodesRequest,
        CalendarEntry,
        CalendarRequest,
        CalendarResponse,
        NewEpisodesResponse,
        MyListRequest,
        MyListResponse,
        Playlist,
        SavePlaylistRequest,
        AddToPlaylistRequest,
        SetMyListItemRequest,
        SetMyListItemResponse,
        CatalogRequest,
        CatalogResponse,
        SearchRequest,
        SearchResponse,
        SearchFilter,
        FilterOption,
        SearchFiltersRequest,
        SearchFiltersResponse,
        DetailsRequest,
        DetailsResponse,
        MovieDetails,
        SeriesDetails,
        EpisodeDetails,
        LiveDetails,
        VideoDetails,
        MusicDetails,
        PodcastDetails,
        SeasonInfo,
        BrowseRequest,
        BrowseResponse,
        StreamSource,
        StreamsRequest,
        StreamsResponse,
        ResolveRequest,
        ResolveResponse,
        ResolveProgress,
        ResolveStreamEvent,
        ProgressRequest,
        ProgressResponse,
        DeleteProgressRequest,
        DeleteProgressResponse,
        ReleasePlaybackRequest,
        ReleasePlaybackResponse,
        WarmStreamRequest,
        WarmStreamResponse,
        ContinueWatchingItem,
        ContinueWatchingRequest,
        ContinueWatchingResponse,
        PluginListRequest,
        PluginListResponse,
        PluginInfo,
        CatalogDef,
        PluginSettingField,
        GetPluginSettingsRequest,
        GetPluginSettingsResponse,
        SavePluginSettingRequest,
        SavePluginSettingResponse,
        TriggerRefreshRequest,
        TriggerRefreshResponse,
        DownloadOptionsRequest,
        DownloadOptionsResponse,
        DownloadVariant,
        DownloadTrack,
        CreateDownloadRequest,
        DownloadInfo,
        ListDownloadsRequest,
        ListDownloadsResponse,
        DownloadIdRequest,
        DownloadActionResponse,
        CreateDownloadItem,
        CreateDownloadsRequest,
        CreateDownloadsResponse;

// Default per-RPC deadline. Without this, a slow or unresponsive plugin
// backend left the calling BLoC's *Loading state
// spinning forever — the channel's idleTimeout only bounds a connection with
// no traffic at all, not an RPC that's alive but never gets an application
// response. Previously only resolveStream was bounded, via a Future.timeout
// at the call site in playback_bloc.dart (kept as-is: it wraps a streaming
// call with its own longer-lived semantics, not a fire-and-forget unary
// call like the ones below).
const _defaultRpcTimeout = Duration(seconds: 20);

// The reads a user is waiting on (open a title, its episodes and languages,
// search). mycelium caps those at 45s (readEntrypointTimeout) and, since a
// plugin call can't be cancelled, keeps running it after the client hangs up:
// giving up at 20s only left an orphan call holding one of the plugin's two
// Lua states while the retap queued a duplicate. Waiting just past the
// server's own limit gets the real answer — or its clear "plugin busy"/
// timeout error — instead. Catalogs (the home) keep the short timeout: many
// of them are in flight at once and each carousel fails on its own.
const _readRpcTimeout = Duration(seconds: 50);

// Web only — see RequestGate. Null elsewhere: native gRPC is one multiplexed
// HTTP/2 connection with no per-origin connection cap to protect.
final RequestGate? _contentGate = kIsWeb ? RequestGate(3) : null;

// [urgent] = the user just asked for this (search, opening a title): it skips
// the queue. Behind the gate it would wait for every background catalog/hero
// call still queued — none of which can be cancelled — and the screen would
// sit on its spinner until the burst drained.
//
// Every content read is timed (`pileus/perf` in logcat, only with the
// diagnostics toggle on): "rpc <name> <plugin> ok|FAIL <ms>", where the ms
// include time spent waiting in the web gate. Reads are idempotent, so a
// call that dies with UNAVAILABLE — a connection that went stale while the
// app sat idle (phone asleep, Wi-Fi roam) and only got noticed when the
// request was written to it — is retried once on the fresh connection
// instead of leaving the screen for the user to tap again. A timeout is
// NOT retried: that one is a slow server/upstream, and a second identical
// request would just pile a second plugin call on top of the first.
// Content reads currently awaiting a reply — printed on each `rpc` perf
// line, so a startup burst (dozens of catalog calls at once) is visible.
int _rpcInFlight = 0;

Future<T> _gated<T>(String name, String pluginId, Future<T> Function() call,
    {bool urgent = false, bool low = false}) {
  Future<T> timed() async {
    final sw = Stopwatch()..start();
    _rpcInFlight++;
    try {
      for (var attempt = 1;; attempt++) {
        try {
          final r = await call();
          Metrics.rpcOk();
          perf('rpc $name $pluginId ok ${sw.elapsedMilliseconds}ms'
              ' (in flight $_rpcInFlight)'
              '${attempt > 1 ? ' (retry)' : ''}');
          return r;
        } catch (e) {
          final retry = attempt == 1 &&
              e is GrpcError &&
              e.code == StatusCode.unavailable;
          perf('rpc $name $pluginId FAIL ${sw.elapsedMilliseconds}ms '
              '${e is GrpcError ? '${e.codeName} ${e.message}' : e}'
              '${retry ? ' -> retrying' : ''}');
          if (!retry) rethrow;
        }
      }
    } finally {
      _rpcInFlight--;
    }
  }

  return _contentGate == null || urgent
      ? timed()
      : _contentGate!.run(timed, group: pluginId, low: low);
}

class MediaGrpcClient {
  late final MediaPipelineClient _mediaStub;
  late final PluginServiceClient _pluginStub;

  /// [connectionWatch]: see StaleConnectionInterceptor
  /// (reconnectable_channel.dart).
  MediaGrpcClient(ClientChannel channel, AuthInterceptor interceptor,
      {ClientInterceptor? connectionWatch}) {
    final interceptors = [
      interceptor,
      if (connectionWatch != null) connectionWatch
    ];
    _mediaStub = MediaPipelineClient(channel, interceptors: interceptors);
    _pluginStub = PluginServiceClient(channel, interceptors: interceptors);
  }

  Future<CatalogResponse> getCatalog(CatalogRequest request) => _gated(
          'getCatalog',
          request.pluginId,
          () => _mediaStub.getCatalog(request,
              options: CallOptions(timeout: _defaultRpcTimeout)))
      .then((r) => _noteItems(request.pluginId, r.items, r));

  Future<SearchFiltersResponse> getSearchFilters(
          SearchFiltersRequest request) =>
      _gated(
          'getSearchFilters',
          request.pluginId,
          urgent: true,
          () => _mediaStub.getSearchFilters(request,
              options: CallOptions(timeout: _readRpcTimeout)));

  Future<SearchResponse> search(SearchRequest request) => _gated(
          'search',
          request.pluginId,
          urgent: true,
          () => _mediaStub.search(request,
              options: CallOptions(timeout: _readRpcTimeout)))
      .then((r) => _noteItems(request.pluginId, r.items, r));

  Future<DetailsResponse> getDetails(DetailsRequest request,
          {bool urgent = false}) =>
      _gated(
          'getDetails',
          request.pluginId,
          urgent: urgent,
          () => _mediaStub.getDetails(request,
              options: CallOptions(timeout: _readRpcTimeout))).then((r) {
        final pid = request.pluginId;
        if (r.hasSeries()) {
          EpisodeNumberings.note(
              pid, request.mediaId, r.series.episodeNumbering);
          EpisodeNumberings.note(pid, r.item.id, r.series.episodeNumbering);
        } else if (r.hasEpisode()) {
          EpisodeNumberings.note(
              pid, r.item.showId, r.episode.episodeNumbering);
        }
        _noteItem(pid, r.item);
        return r;
      });

  Future<BrowseResponse> browse(BrowseRequest request) => _gated(
          'browse',
          request.pluginId,
          urgent: true,
          () => _mediaStub.browse(request,
              options: CallOptions(timeout: _readRpcTimeout))).then((r) {
        for (final e in r.episodes) {
          EpisodeNumberings.note(
              request.pluginId, e.showId, e.episodeNumbering);
        }
        return _noteItems(request.pluginId, r.items, r);
      });

  // Timed like the reads above (it's a read too, and the slowest one: the
  // plugin resolves the episode's sources — the language list — against its
  // upstream site on a cold call).
  Future<StreamsResponse> getStreams(StreamsRequest request) => _gated(
      'getStreams',
      request.pluginId,
      urgent: true,
      () => _mediaStub.getStreams(request,
          options: CallOptions(timeout: _readRpcTimeout)));

  Stream<ResolveStreamEvent> resolveStream(ResolveRequest request) =>
      _mediaStub.resolveStream(request);

  /// [replay]: progress saved while the server was unreachable, sent now —
  /// the server stores it without claiming the profile's playback lease
  /// (nothing is playing; claiming would refuse another device for 90 s).
  Future<ProgressResponse> updateProgress(ProgressRequest request,
          {bool replay = false}) =>
      _mediaStub.updateProgress(request,
          options: CallOptions(
              timeout: _defaultRpcTimeout,
              metadata: replay ? const {'x-progress-replay': '1'} : null));

  Future<DeleteProgressResponse> deleteProgress(
          DeleteProgressRequest request) =>
      _mediaStub.deleteProgress(request,
          options: CallOptions(timeout: _defaultRpcTimeout));

  /// Frees this device's hold on the active profile's single-device
  /// playback lease right away — see ReleasePlaybackRequest's own doc.
  /// Always called best-effort (see MediaRepository.releasePlayback): never
  /// worth retrying or blocking an exit on.
  Future<ReleasePlaybackResponse> releasePlayback() =>
      _mediaStub.releasePlayback(ReleasePlaybackRequest(),
          options: CallOptions(timeout: _defaultRpcTimeout));

  /// Asks the server to resolve a stream ahead of Play — see
  /// MediaRepository.warmStream. The server answers at once; low priority in
  /// the web gate so it never delays a read a screen is waiting on.
  Future<WarmStreamResponse> warmStream(WarmStreamRequest request) => _gated(
      'warmStream',
      request.pluginId,
      low: true,
      () => _mediaStub.warmStream(request,
          options: CallOptions(timeout: _defaultRpcTimeout)));

  /// "La mia lista" — see proto/media.proto's MyListItem.
  Future<MyListResponse> getMyList(MyListRequest request) => _mediaStub
      .getMyList(request, options: CallOptions(timeout: _defaultRpcTimeout));

  /// New episodes of the series this profile follows — the home's "Nuovi
  /// episodi" row (new_episodes.dart).
  Future<NewEpisodesResponse> getNewEpisodes() => _mediaStub
          .getNewEpisodes(NewEpisodesRequest(),
              options: CallOptions(timeout: _defaultRpcTimeout))
          .then((r) {
        for (final e in r.items) {
          EpisodeNumberings.note(e.pluginId, e.seriesId, e.episodeNumbering);
        }
        return r;
      });

  /// The release calendar, every plugin merged (calendar.dart). A screen the
  /// user waits on, and one the server answers only once its slowest plugin
  /// is done (30s per plugin on its side): [_readRpcTimeout], not the
  /// carousel's 20s, or the answer is thrown away while the server is still
  /// legitimately working on it.
  Future<CalendarResponse> getCalendar(CalendarRequest request) => _mediaStub
          .getCalendar(request, options: CallOptions(timeout: _readRpcTimeout))
          .then((r) {
        for (final e in r.entries) {
          EpisodeNumberings.note(
              e.pluginId, e.seriesId, e.item.episodeNumbering);
        }
        return r;
      });

  // ── Remote control (telecomando, RemotePlayerState in media.proto) ──────
  // Long polls: the server answers as soon as there's something, or after
  // ~25 s; the deadline sits above that. Never gated (request_gate.dart):
  // a poll held open must not take one of the web's few connection slots
  // from the catalog.
  static const _remotePollTimeout = Duration(seconds: 35);

  Future<PollRemoteResponse> pollRemote(PollRemoteRequest request) => _mediaStub
      .pollRemote(request, options: CallOptions(timeout: _remotePollTimeout));

  Future<ReportRemoteStateResponse> reportRemoteState(
          RemotePlayerState state) =>
      _mediaStub.reportRemoteState(ReportRemoteStateRequest(state: state),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<ListRemoteTargetsResponse> listRemoteTargets() =>
      _mediaStub.listRemoteTargets(ListRemoteTargetsRequest(),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<SendRemoteCommandResponse> sendRemoteCommand(
          String targetDeviceId, RemoteCommand command) =>
      _mediaStub.sendRemoteCommand(
          SendRemoteCommandRequest(
              targetDeviceId: targetDeviceId, command: command),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<WatchRemoteStateResponse> watchRemoteState(
          String targetDeviceId, Int64 afterVersion) =>
      _mediaStub.watchRemoteState(
          WatchRemoteStateRequest(
              targetDeviceId: targetDeviceId, afterVersion: afterVersion),
          options: CallOptions(timeout: _remotePollTimeout));

  /// A TV on another profile (RemoteAccess.LOCKED): asks it to let this
  /// phone drive it; the TV answers on screen (mycelium 2.1.2+).
  Future<RequestRemoteAccessResponse> requestRemoteAccess(
          String targetDeviceId) =>
      _mediaStub.requestRemoteAccess(
          RequestRemoteAccessRequest(targetDeviceId: targetDeviceId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  /// The TV's answer to a phone's access request.
  Future<AnswerRemoteAccessResponse> answerRemoteAccess(
          String fromDeviceId, bool allow) =>
      _mediaStub.answerRemoteAccess(
          AnswerRemoteAccessRequest(fromDeviceId: fromDeviceId, allow: allow),
          options: CallOptions(timeout: _defaultRpcTimeout));

  /// The profile's own playlists — see media.proto's Playlist.
  Future<PlaylistsResponse> getPlaylists() =>
      _mediaStub.getPlaylists(PlaylistsRequest(),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<Playlist> getPlaylist(String id) =>
      _mediaStub.getPlaylist(PlaylistRequest(id: id),
          options: CallOptions(timeout: _readRpcTimeout));

  Future<Playlist> savePlaylist(SavePlaylistRequest request) => _mediaStub
      .savePlaylist(request, options: CallOptions(timeout: _readRpcTimeout));

  Future<AddToPlaylistResponse> addToPlaylist(AddToPlaylistRequest request) =>
      _mediaStub.addToPlaylist(request,
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<DeletePlaylistResponse> deletePlaylist(String id) =>
      _mediaStub.deletePlaylist(DeletePlaylistRequest(id: id),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<SetMyListItemResponse> setMyListItem(SetMyListItemRequest request) =>
      _mediaStub.setMyListItem(request,
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<ContinueWatchingResponse> getContinueWatching(
          ContinueWatchingRequest request) =>
      _mediaStub
          .getContinueWatching(request,
              options: CallOptions(timeout: _defaultRpcTimeout))
          .then((r) {
        for (final i in r.items) {
          EpisodeNumberings.note(i.pluginId, i.parentId, i.episodeNumbering);
        }
        return r;
      });

  Future<PluginListResponse> listPlugins() =>
      _mediaStub.listPlugins(PluginListRequest(),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<GetPluginSettingsResponse> getPluginSettings(
          String pluginId, String profileId) =>
      _pluginStub.getPluginSettings(
          GetPluginSettingsRequest(pluginId: pluginId, profileId: profileId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<SavePluginSettingResponse> savePluginSetting(
          String pluginId, String profileId, String key, String value) =>
      _pluginStub.savePluginSetting(
          SavePluginSettingRequest(
              pluginId: pluginId, profileId: profileId, key: key, value: value),
          options: CallOptions(timeout: _defaultRpcTimeout));

  // Manually kicks off a plugin's live_refresh-marked task(s) (e.g. sport's
  // "Live Ora") instead of waiting for its cron schedule. Non-blocking on
  // the core side — see TriggerRefreshResponse.message for why it did or
  // didn't start (e.g. a task already in flight).
  Future<TriggerRefreshResponse> triggerRefresh(String pluginId) =>
      _pluginStub.triggerRefresh(TriggerRefreshRequest(pluginId: pluginId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  // ── Offline downloads ──────────────────────────────────────────────────
  // GetDownloadOptions does a real resolve server-side (same cost as
  // getStreams) — same urgent+timeout treatment.
  Future<DownloadOptionsResponse> getDownloadOptions(
          DownloadOptionsRequest request) =>
      _gated(
          'getDownloadOptions',
          request.pluginId,
          urgent: true,
          () => _mediaStub.getDownloadOptions(request,
              options: CallOptions(timeout: _readRpcTimeout)));

  // A mutation (queues a job), not a content read — same treatment as
  // updateProgress/deleteProgress below: never queued behind the web
  // content-gate.
  Future<DownloadInfo> createDownload(CreateDownloadRequest request) =>
      _mediaStub.createDownload(request,
          options: CallOptions(timeout: _defaultRpcTimeout));

  // Polled every few seconds while the downloads page is open (contract) —
  // urgent so a poll never sits behind an unrelated hero/catalog fetch queued
  // on web.
  Future<ListDownloadsResponse> listDownloads() => _gated(
          'listDownloads',
          'downloads',
          urgent: true,
          () => _mediaStub.listDownloads(ListDownloadsRequest(),
              options: CallOptions(timeout: _defaultRpcTimeout))).then((r) {
        for (final d in r.downloads) {
          EpisodeNumberings.note(d.pluginId, d.parentId, d.episodeNumbering);
        }
        return r;
      });

  Future<DownloadActionResponse> cancelDownload(String downloadId) =>
      _mediaStub.cancelDownload(DownloadIdRequest(downloadId: downloadId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<DownloadActionResponse> deleteDownload(String downloadId) =>
      _mediaStub.deleteDownload(DownloadIdRequest(downloadId: downloadId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  // A mutation, same treatment as createDownload above — a whole
  // season/next-N batch, still a single RPC.
  Future<CreateDownloadsResponse> createDownloads(
          CreateDownloadsRequest request) =>
      _mediaStub.createDownloads(request,
          options: CallOptions(timeout: _defaultRpcTimeout));

  Future<DownloadActionResponse> ackDownloadFetched(String downloadId) =>
      _mediaStub.ackDownloadFetched(DownloadIdRequest(downloadId: downloadId),
          options: CallOptions(timeout: _defaultRpcTimeout));

  // How each series counts its episodes, kept for the screens that only
  // know the series (episode_numbering.dart). A card is a series (its own
  // id) or an episode (its show_id).
  static void _noteItem(String pluginId, CatalogItem i) =>
      EpisodeNumberings.note(
          pluginId, i.showId.isNotEmpty ? i.showId : i.id, i.episodeNumbering);

  static T _noteItems<T>(String pluginId, List<CatalogItem> items, T r) {
    for (final i in items) {
      _noteItem(pluginId, i);
    }
    return r;
  }
}
