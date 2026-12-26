// This is a generated file - do not edit.
//
// Generated from media.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:async' as $async;
import 'dart:core' as $core;

import 'package:grpc/service_api.dart' as $grpc;
import 'package:protobuf/protobuf.dart' as $pb;

import 'media.pb.dart' as $0;

export 'media.pb.dart';

@$pb.GrpcServiceName('mycelium.PluginService')
class PluginServiceClient extends $grpc.Client {
  /// The hostname for this service.
  static const $core.String defaultHost = '';

  /// OAuth scopes needed for the client.
  static const $core.List<$core.String> oauthScopes = [
    '',
  ];

  PluginServiceClient(super.channel, {super.options, super.interceptors});

  /// Returns user-scoped setting definitions + current values for a plugin.
  $grpc.ResponseFuture<$0.GetPluginSettingsResponse> getPluginSettings(
    $0.GetPluginSettingsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getPluginSettings, request, options: options);
  }

  /// Saves or clears a single user-scoped setting.
  $grpc.ResponseFuture<$0.SavePluginSettingResponse> savePluginSetting(
    $0.SavePluginSettingRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$savePluginSetting, request, options: options);
  }

  /// Manually triggers a plugin's live_refresh task(s) on demand.
  $grpc.ResponseFuture<$0.TriggerRefreshResponse> triggerRefresh(
    $0.TriggerRefreshRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$triggerRefresh, request, options: options);
  }

  // method descriptors

  static final _$getPluginSettings = $grpc.ClientMethod<
          $0.GetPluginSettingsRequest, $0.GetPluginSettingsResponse>(
      '/mycelium.PluginService/GetPluginSettings',
      ($0.GetPluginSettingsRequest value) => value.writeToBuffer(),
      $0.GetPluginSettingsResponse.fromBuffer);
  static final _$savePluginSetting = $grpc.ClientMethod<
          $0.SavePluginSettingRequest, $0.SavePluginSettingResponse>(
      '/mycelium.PluginService/SavePluginSetting',
      ($0.SavePluginSettingRequest value) => value.writeToBuffer(),
      $0.SavePluginSettingResponse.fromBuffer);
  static final _$triggerRefresh =
      $grpc.ClientMethod<$0.TriggerRefreshRequest, $0.TriggerRefreshResponse>(
          '/mycelium.PluginService/TriggerRefresh',
          ($0.TriggerRefreshRequest value) => value.writeToBuffer(),
          $0.TriggerRefreshResponse.fromBuffer);
}

@$pb.GrpcServiceName('mycelium.PluginService')
abstract class PluginServiceBase extends $grpc.Service {
  $core.String get $name => 'mycelium.PluginService';

  PluginServiceBase() {
    $addMethod($grpc.ServiceMethod<$0.GetPluginSettingsRequest,
            $0.GetPluginSettingsResponse>(
        'GetPluginSettings',
        getPluginSettings_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.GetPluginSettingsRequest.fromBuffer(value),
        ($0.GetPluginSettingsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.SavePluginSettingRequest,
            $0.SavePluginSettingResponse>(
        'SavePluginSetting',
        savePluginSetting_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.SavePluginSettingRequest.fromBuffer(value),
        ($0.SavePluginSettingResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.TriggerRefreshRequest,
            $0.TriggerRefreshResponse>(
        'TriggerRefresh',
        triggerRefresh_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.TriggerRefreshRequest.fromBuffer(value),
        ($0.TriggerRefreshResponse value) => value.writeToBuffer()));
  }

  $async.Future<$0.GetPluginSettingsResponse> getPluginSettings_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.GetPluginSettingsRequest> $request) async {
    return getPluginSettings($call, await $request);
  }

  $async.Future<$0.GetPluginSettingsResponse> getPluginSettings(
      $grpc.ServiceCall call, $0.GetPluginSettingsRequest request);

  $async.Future<$0.SavePluginSettingResponse> savePluginSetting_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.SavePluginSettingRequest> $request) async {
    return savePluginSetting($call, await $request);
  }

  $async.Future<$0.SavePluginSettingResponse> savePluginSetting(
      $grpc.ServiceCall call, $0.SavePluginSettingRequest request);

  $async.Future<$0.TriggerRefreshResponse> triggerRefresh_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.TriggerRefreshRequest> $request) async {
    return triggerRefresh($call, await $request);
  }

  $async.Future<$0.TriggerRefreshResponse> triggerRefresh(
      $grpc.ServiceCall call, $0.TriggerRefreshRequest request);
}

@$pb.GrpcServiceName('mycelium.MediaPipeline')
class MediaPipelineClient extends $grpc.Client {
  /// The hostname for this service.
  static const $core.String defaultHost = '';

  /// OAuth scopes needed for the client.
  static const $core.List<$core.String> oauthScopes = [
    '',
  ];

  MediaPipelineClient(super.channel, {super.options, super.interceptors});

  $grpc.ResponseFuture<$0.CatalogResponse> getCatalog(
    $0.CatalogRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getCatalog, request, options: options);
  }

  $grpc.ResponseFuture<$0.SearchFiltersResponse> getSearchFilters(
    $0.SearchFiltersRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getSearchFilters, request, options: options);
  }

  $grpc.ResponseFuture<$0.SearchResponse> search(
    $0.SearchRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$search, request, options: options);
  }

  $grpc.ResponseFuture<$0.DetailsResponse> getDetails(
    $0.DetailsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getDetails, request, options: options);
  }

  $grpc.ResponseFuture<$0.BrowseResponse> browse(
    $0.BrowseRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$browse, request, options: options);
  }

  $grpc.ResponseFuture<$0.StreamsResponse> getStreams(
    $0.StreamsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getStreams, request, options: options);
  }

  $grpc.ResponseStream<$0.ResolveStreamEvent> resolveStream(
    $0.ResolveRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createStreamingCall(
        _$resolveStream, $async.Stream.fromIterable([request]),
        options: options);
  }

  $grpc.ResponseFuture<$0.ProgressResponse> updateProgress(
    $0.ProgressRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$updateProgress, request, options: options);
  }

  $grpc.ResponseFuture<$0.DeleteProgressResponse> deleteProgress(
    $0.DeleteProgressRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$deleteProgress, request, options: options);
  }

  $grpc.ResponseFuture<$0.ContinueWatchingResponse> getContinueWatching(
    $0.ContinueWatchingRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getContinueWatching, request, options: options);
  }

  $grpc.ResponseFuture<$0.PluginListResponse> listPlugins(
    $0.PluginListRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listPlugins, request, options: options);
  }

  $grpc.ResponseFuture<$0.DownloadOptionsResponse> getDownloadOptions(
    $0.DownloadOptionsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getDownloadOptions, request, options: options);
  }

  $grpc.ResponseFuture<$0.DownloadInfo> createDownload(
    $0.CreateDownloadRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$createDownload, request, options: options);
  }

  $grpc.ResponseFuture<$0.ListDownloadsResponse> listDownloads(
    $0.ListDownloadsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listDownloads, request, options: options);
  }

  $grpc.ResponseFuture<$0.DownloadActionResponse> cancelDownload(
    $0.DownloadIdRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$cancelDownload, request, options: options);
  }

  $grpc.ResponseFuture<$0.DownloadActionResponse> deleteDownload(
    $0.DownloadIdRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$deleteDownload, request, options: options);
  }

  $grpc.ResponseFuture<$0.CreateDownloadsResponse> createDownloads(
    $0.CreateDownloadsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$createDownloads, request, options: options);
  }

  $grpc.ResponseFuture<$0.DownloadActionResponse> ackDownloadFetched(
    $0.DownloadIdRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$ackDownloadFetched, request, options: options);
  }

  $grpc.ResponseFuture<$0.ReleasePlaybackResponse> releasePlayback(
    $0.ReleasePlaybackRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$releasePlayback, request, options: options);
  }

  $grpc.ResponseFuture<$0.WarmStreamResponse> warmStream(
    $0.WarmStreamRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$warmStream, request, options: options);
  }

  $grpc.ResponseFuture<$0.MyListResponse> getMyList(
    $0.MyListRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getMyList, request, options: options);
  }

  $grpc.ResponseFuture<$0.SetMyListItemResponse> setMyListItem(
    $0.SetMyListItemRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$setMyListItem, request, options: options);
  }

  $grpc.ResponseFuture<$0.PlaylistsResponse> getPlaylists(
    $0.PlaylistsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getPlaylists, request, options: options);
  }

  $grpc.ResponseFuture<$0.Playlist> getPlaylist(
    $0.PlaylistRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getPlaylist, request, options: options);
  }

  $grpc.ResponseFuture<$0.Playlist> savePlaylist(
    $0.SavePlaylistRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$savePlaylist, request, options: options);
  }

  $grpc.ResponseFuture<$0.AddToPlaylistResponse> addToPlaylist(
    $0.AddToPlaylistRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$addToPlaylist, request, options: options);
  }

  $grpc.ResponseFuture<$0.DeletePlaylistResponse> deletePlaylist(
    $0.DeletePlaylistRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$deletePlaylist, request, options: options);
  }

  $grpc.ResponseFuture<$0.NewEpisodesResponse> getNewEpisodes(
    $0.NewEpisodesRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getNewEpisodes, request, options: options);
  }

  $grpc.ResponseFuture<$0.CalendarResponse> getCalendar(
    $0.CalendarRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getCalendar, request, options: options);
  }

  /// Remote control (see RemotePlayerState).
  $grpc.ResponseFuture<$0.PollRemoteResponse> pollRemote(
    $0.PollRemoteRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$pollRemote, request, options: options);
  }

  $grpc.ResponseFuture<$0.ReportRemoteStateResponse> reportRemoteState(
    $0.ReportRemoteStateRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$reportRemoteState, request, options: options);
  }

  $grpc.ResponseFuture<$0.ListRemoteTargetsResponse> listRemoteTargets(
    $0.ListRemoteTargetsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listRemoteTargets, request, options: options);
  }

  $grpc.ResponseFuture<$0.SendRemoteCommandResponse> sendRemoteCommand(
    $0.SendRemoteCommandRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$sendRemoteCommand, request, options: options);
  }

  $grpc.ResponseFuture<$0.WatchRemoteStateResponse> watchRemoteState(
    $0.WatchRemoteStateRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$watchRemoteState, request, options: options);
  }

  $grpc.ResponseFuture<$0.RequestRemoteAccessResponse> requestRemoteAccess(
    $0.RequestRemoteAccessRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$requestRemoteAccess, request, options: options);
  }

  $grpc.ResponseFuture<$0.AnswerRemoteAccessResponse> answerRemoteAccess(
    $0.AnswerRemoteAccessRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$answerRemoteAccess, request, options: options);
  }

  // method descriptors

  static final _$getCatalog =
      $grpc.ClientMethod<$0.CatalogRequest, $0.CatalogResponse>(
          '/mycelium.MediaPipeline/GetCatalog',
          ($0.CatalogRequest value) => value.writeToBuffer(),
          $0.CatalogResponse.fromBuffer);
  static final _$getSearchFilters =
      $grpc.ClientMethod<$0.SearchFiltersRequest, $0.SearchFiltersResponse>(
          '/mycelium.MediaPipeline/GetSearchFilters',
          ($0.SearchFiltersRequest value) => value.writeToBuffer(),
          $0.SearchFiltersResponse.fromBuffer);
  static final _$search =
      $grpc.ClientMethod<$0.SearchRequest, $0.SearchResponse>(
          '/mycelium.MediaPipeline/Search',
          ($0.SearchRequest value) => value.writeToBuffer(),
          $0.SearchResponse.fromBuffer);
  static final _$getDetails =
      $grpc.ClientMethod<$0.DetailsRequest, $0.DetailsResponse>(
          '/mycelium.MediaPipeline/GetDetails',
          ($0.DetailsRequest value) => value.writeToBuffer(),
          $0.DetailsResponse.fromBuffer);
  static final _$browse =
      $grpc.ClientMethod<$0.BrowseRequest, $0.BrowseResponse>(
          '/mycelium.MediaPipeline/Browse',
          ($0.BrowseRequest value) => value.writeToBuffer(),
          $0.BrowseResponse.fromBuffer);
  static final _$getStreams =
      $grpc.ClientMethod<$0.StreamsRequest, $0.StreamsResponse>(
          '/mycelium.MediaPipeline/GetStreams',
          ($0.StreamsRequest value) => value.writeToBuffer(),
          $0.StreamsResponse.fromBuffer);
  static final _$resolveStream =
      $grpc.ClientMethod<$0.ResolveRequest, $0.ResolveStreamEvent>(
          '/mycelium.MediaPipeline/ResolveStream',
          ($0.ResolveRequest value) => value.writeToBuffer(),
          $0.ResolveStreamEvent.fromBuffer);
  static final _$updateProgress =
      $grpc.ClientMethod<$0.ProgressRequest, $0.ProgressResponse>(
          '/mycelium.MediaPipeline/UpdateProgress',
          ($0.ProgressRequest value) => value.writeToBuffer(),
          $0.ProgressResponse.fromBuffer);
  static final _$deleteProgress =
      $grpc.ClientMethod<$0.DeleteProgressRequest, $0.DeleteProgressResponse>(
          '/mycelium.MediaPipeline/DeleteProgress',
          ($0.DeleteProgressRequest value) => value.writeToBuffer(),
          $0.DeleteProgressResponse.fromBuffer);
  static final _$getContinueWatching = $grpc.ClientMethod<
          $0.ContinueWatchingRequest, $0.ContinueWatchingResponse>(
      '/mycelium.MediaPipeline/GetContinueWatching',
      ($0.ContinueWatchingRequest value) => value.writeToBuffer(),
      $0.ContinueWatchingResponse.fromBuffer);
  static final _$listPlugins =
      $grpc.ClientMethod<$0.PluginListRequest, $0.PluginListResponse>(
          '/mycelium.MediaPipeline/ListPlugins',
          ($0.PluginListRequest value) => value.writeToBuffer(),
          $0.PluginListResponse.fromBuffer);
  static final _$getDownloadOptions =
      $grpc.ClientMethod<$0.DownloadOptionsRequest, $0.DownloadOptionsResponse>(
          '/mycelium.MediaPipeline/GetDownloadOptions',
          ($0.DownloadOptionsRequest value) => value.writeToBuffer(),
          $0.DownloadOptionsResponse.fromBuffer);
  static final _$createDownload =
      $grpc.ClientMethod<$0.CreateDownloadRequest, $0.DownloadInfo>(
          '/mycelium.MediaPipeline/CreateDownload',
          ($0.CreateDownloadRequest value) => value.writeToBuffer(),
          $0.DownloadInfo.fromBuffer);
  static final _$listDownloads =
      $grpc.ClientMethod<$0.ListDownloadsRequest, $0.ListDownloadsResponse>(
          '/mycelium.MediaPipeline/ListDownloads',
          ($0.ListDownloadsRequest value) => value.writeToBuffer(),
          $0.ListDownloadsResponse.fromBuffer);
  static final _$cancelDownload =
      $grpc.ClientMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
          '/mycelium.MediaPipeline/CancelDownload',
          ($0.DownloadIdRequest value) => value.writeToBuffer(),
          $0.DownloadActionResponse.fromBuffer);
  static final _$deleteDownload =
      $grpc.ClientMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
          '/mycelium.MediaPipeline/DeleteDownload',
          ($0.DownloadIdRequest value) => value.writeToBuffer(),
          $0.DownloadActionResponse.fromBuffer);
  static final _$createDownloads =
      $grpc.ClientMethod<$0.CreateDownloadsRequest, $0.CreateDownloadsResponse>(
          '/mycelium.MediaPipeline/CreateDownloads',
          ($0.CreateDownloadsRequest value) => value.writeToBuffer(),
          $0.CreateDownloadsResponse.fromBuffer);
  static final _$ackDownloadFetched =
      $grpc.ClientMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
          '/mycelium.MediaPipeline/AckDownloadFetched',
          ($0.DownloadIdRequest value) => value.writeToBuffer(),
          $0.DownloadActionResponse.fromBuffer);
  static final _$releasePlayback =
      $grpc.ClientMethod<$0.ReleasePlaybackRequest, $0.ReleasePlaybackResponse>(
          '/mycelium.MediaPipeline/ReleasePlayback',
          ($0.ReleasePlaybackRequest value) => value.writeToBuffer(),
          $0.ReleasePlaybackResponse.fromBuffer);
  static final _$warmStream =
      $grpc.ClientMethod<$0.WarmStreamRequest, $0.WarmStreamResponse>(
          '/mycelium.MediaPipeline/WarmStream',
          ($0.WarmStreamRequest value) => value.writeToBuffer(),
          $0.WarmStreamResponse.fromBuffer);
  static final _$getMyList =
      $grpc.ClientMethod<$0.MyListRequest, $0.MyListResponse>(
          '/mycelium.MediaPipeline/GetMyList',
          ($0.MyListRequest value) => value.writeToBuffer(),
          $0.MyListResponse.fromBuffer);
  static final _$setMyListItem =
      $grpc.ClientMethod<$0.SetMyListItemRequest, $0.SetMyListItemResponse>(
          '/mycelium.MediaPipeline/SetMyListItem',
          ($0.SetMyListItemRequest value) => value.writeToBuffer(),
          $0.SetMyListItemResponse.fromBuffer);
  static final _$getPlaylists =
      $grpc.ClientMethod<$0.PlaylistsRequest, $0.PlaylistsResponse>(
          '/mycelium.MediaPipeline/GetPlaylists',
          ($0.PlaylistsRequest value) => value.writeToBuffer(),
          $0.PlaylistsResponse.fromBuffer);
  static final _$getPlaylist =
      $grpc.ClientMethod<$0.PlaylistRequest, $0.Playlist>(
          '/mycelium.MediaPipeline/GetPlaylist',
          ($0.PlaylistRequest value) => value.writeToBuffer(),
          $0.Playlist.fromBuffer);
  static final _$savePlaylist =
      $grpc.ClientMethod<$0.SavePlaylistRequest, $0.Playlist>(
          '/mycelium.MediaPipeline/SavePlaylist',
          ($0.SavePlaylistRequest value) => value.writeToBuffer(),
          $0.Playlist.fromBuffer);
  static final _$addToPlaylist =
      $grpc.ClientMethod<$0.AddToPlaylistRequest, $0.AddToPlaylistResponse>(
          '/mycelium.MediaPipeline/AddToPlaylist',
          ($0.AddToPlaylistRequest value) => value.writeToBuffer(),
          $0.AddToPlaylistResponse.fromBuffer);
  static final _$deletePlaylist =
      $grpc.ClientMethod<$0.DeletePlaylistRequest, $0.DeletePlaylistResponse>(
          '/mycelium.MediaPipeline/DeletePlaylist',
          ($0.DeletePlaylistRequest value) => value.writeToBuffer(),
          $0.DeletePlaylistResponse.fromBuffer);
  static final _$getNewEpisodes =
      $grpc.ClientMethod<$0.NewEpisodesRequest, $0.NewEpisodesResponse>(
          '/mycelium.MediaPipeline/GetNewEpisodes',
          ($0.NewEpisodesRequest value) => value.writeToBuffer(),
          $0.NewEpisodesResponse.fromBuffer);
  static final _$getCalendar =
      $grpc.ClientMethod<$0.CalendarRequest, $0.CalendarResponse>(
          '/mycelium.MediaPipeline/GetCalendar',
          ($0.CalendarRequest value) => value.writeToBuffer(),
          $0.CalendarResponse.fromBuffer);
  static final _$pollRemote =
      $grpc.ClientMethod<$0.PollRemoteRequest, $0.PollRemoteResponse>(
          '/mycelium.MediaPipeline/PollRemote',
          ($0.PollRemoteRequest value) => value.writeToBuffer(),
          $0.PollRemoteResponse.fromBuffer);
  static final _$reportRemoteState = $grpc.ClientMethod<
          $0.ReportRemoteStateRequest, $0.ReportRemoteStateResponse>(
      '/mycelium.MediaPipeline/ReportRemoteState',
      ($0.ReportRemoteStateRequest value) => value.writeToBuffer(),
      $0.ReportRemoteStateResponse.fromBuffer);
  static final _$listRemoteTargets = $grpc.ClientMethod<
          $0.ListRemoteTargetsRequest, $0.ListRemoteTargetsResponse>(
      '/mycelium.MediaPipeline/ListRemoteTargets',
      ($0.ListRemoteTargetsRequest value) => value.writeToBuffer(),
      $0.ListRemoteTargetsResponse.fromBuffer);
  static final _$sendRemoteCommand = $grpc.ClientMethod<
          $0.SendRemoteCommandRequest, $0.SendRemoteCommandResponse>(
      '/mycelium.MediaPipeline/SendRemoteCommand',
      ($0.SendRemoteCommandRequest value) => value.writeToBuffer(),
      $0.SendRemoteCommandResponse.fromBuffer);
  static final _$watchRemoteState = $grpc.ClientMethod<
          $0.WatchRemoteStateRequest, $0.WatchRemoteStateResponse>(
      '/mycelium.MediaPipeline/WatchRemoteState',
      ($0.WatchRemoteStateRequest value) => value.writeToBuffer(),
      $0.WatchRemoteStateResponse.fromBuffer);
  static final _$requestRemoteAccess = $grpc.ClientMethod<
          $0.RequestRemoteAccessRequest, $0.RequestRemoteAccessResponse>(
      '/mycelium.MediaPipeline/RequestRemoteAccess',
      ($0.RequestRemoteAccessRequest value) => value.writeToBuffer(),
      $0.RequestRemoteAccessResponse.fromBuffer);
  static final _$answerRemoteAccess = $grpc.ClientMethod<
          $0.AnswerRemoteAccessRequest, $0.AnswerRemoteAccessResponse>(
      '/mycelium.MediaPipeline/AnswerRemoteAccess',
      ($0.AnswerRemoteAccessRequest value) => value.writeToBuffer(),
      $0.AnswerRemoteAccessResponse.fromBuffer);
}

@$pb.GrpcServiceName('mycelium.MediaPipeline')
abstract class MediaPipelineServiceBase extends $grpc.Service {
  $core.String get $name => 'mycelium.MediaPipeline';

  MediaPipelineServiceBase() {
    $addMethod($grpc.ServiceMethod<$0.CatalogRequest, $0.CatalogResponse>(
        'GetCatalog',
        getCatalog_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.CatalogRequest.fromBuffer(value),
        ($0.CatalogResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.SearchFiltersRequest, $0.SearchFiltersResponse>(
            'GetSearchFilters',
            getSearchFilters_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.SearchFiltersRequest.fromBuffer(value),
            ($0.SearchFiltersResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.SearchRequest, $0.SearchResponse>(
        'Search',
        search_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.SearchRequest.fromBuffer(value),
        ($0.SearchResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.DetailsRequest, $0.DetailsResponse>(
        'GetDetails',
        getDetails_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.DetailsRequest.fromBuffer(value),
        ($0.DetailsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.BrowseRequest, $0.BrowseResponse>(
        'Browse',
        browse_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.BrowseRequest.fromBuffer(value),
        ($0.BrowseResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.StreamsRequest, $0.StreamsResponse>(
        'GetStreams',
        getStreams_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.StreamsRequest.fromBuffer(value),
        ($0.StreamsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ResolveRequest, $0.ResolveStreamEvent>(
        'ResolveStream',
        resolveStream_Pre,
        false,
        true,
        ($core.List<$core.int> value) => $0.ResolveRequest.fromBuffer(value),
        ($0.ResolveStreamEvent value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ProgressRequest, $0.ProgressResponse>(
        'UpdateProgress',
        updateProgress_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.ProgressRequest.fromBuffer(value),
        ($0.ProgressResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.DeleteProgressRequest,
            $0.DeleteProgressResponse>(
        'DeleteProgress',
        deleteProgress_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.DeleteProgressRequest.fromBuffer(value),
        ($0.DeleteProgressResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ContinueWatchingRequest,
            $0.ContinueWatchingResponse>(
        'GetContinueWatching',
        getContinueWatching_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.ContinueWatchingRequest.fromBuffer(value),
        ($0.ContinueWatchingResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.PluginListRequest, $0.PluginListResponse>(
        'ListPlugins',
        listPlugins_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.PluginListRequest.fromBuffer(value),
        ($0.PluginListResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.DownloadOptionsRequest,
            $0.DownloadOptionsResponse>(
        'GetDownloadOptions',
        getDownloadOptions_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.DownloadOptionsRequest.fromBuffer(value),
        ($0.DownloadOptionsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.CreateDownloadRequest, $0.DownloadInfo>(
        'CreateDownload',
        createDownload_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.CreateDownloadRequest.fromBuffer(value),
        ($0.DownloadInfo value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.ListDownloadsRequest, $0.ListDownloadsResponse>(
            'ListDownloads',
            listDownloads_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.ListDownloadsRequest.fromBuffer(value),
            ($0.ListDownloadsResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
            'CancelDownload',
            cancelDownload_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.DownloadIdRequest.fromBuffer(value),
            ($0.DownloadActionResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
            'DeleteDownload',
            deleteDownload_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.DownloadIdRequest.fromBuffer(value),
            ($0.DownloadActionResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.CreateDownloadsRequest,
            $0.CreateDownloadsResponse>(
        'CreateDownloads',
        createDownloads_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.CreateDownloadsRequest.fromBuffer(value),
        ($0.CreateDownloadsResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.DownloadIdRequest, $0.DownloadActionResponse>(
            'AckDownloadFetched',
            ackDownloadFetched_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.DownloadIdRequest.fromBuffer(value),
            ($0.DownloadActionResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ReleasePlaybackRequest,
            $0.ReleasePlaybackResponse>(
        'ReleasePlayback',
        releasePlayback_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.ReleasePlaybackRequest.fromBuffer(value),
        ($0.ReleasePlaybackResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.WarmStreamRequest, $0.WarmStreamResponse>(
        'WarmStream',
        warmStream_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.WarmStreamRequest.fromBuffer(value),
        ($0.WarmStreamResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.MyListRequest, $0.MyListResponse>(
        'GetMyList',
        getMyList_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.MyListRequest.fromBuffer(value),
        ($0.MyListResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.SetMyListItemRequest, $0.SetMyListItemResponse>(
            'SetMyListItem',
            setMyListItem_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.SetMyListItemRequest.fromBuffer(value),
            ($0.SetMyListItemResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.PlaylistsRequest, $0.PlaylistsResponse>(
        'GetPlaylists',
        getPlaylists_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.PlaylistsRequest.fromBuffer(value),
        ($0.PlaylistsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.PlaylistRequest, $0.Playlist>(
        'GetPlaylist',
        getPlaylist_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.PlaylistRequest.fromBuffer(value),
        ($0.Playlist value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.SavePlaylistRequest, $0.Playlist>(
        'SavePlaylist',
        savePlaylist_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.SavePlaylistRequest.fromBuffer(value),
        ($0.Playlist value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.AddToPlaylistRequest, $0.AddToPlaylistResponse>(
            'AddToPlaylist',
            addToPlaylist_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.AddToPlaylistRequest.fromBuffer(value),
            ($0.AddToPlaylistResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.DeletePlaylistRequest,
            $0.DeletePlaylistResponse>(
        'DeletePlaylist',
        deletePlaylist_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.DeletePlaylistRequest.fromBuffer(value),
        ($0.DeletePlaylistResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.NewEpisodesRequest, $0.NewEpisodesResponse>(
            'GetNewEpisodes',
            getNewEpisodes_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.NewEpisodesRequest.fromBuffer(value),
            ($0.NewEpisodesResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.CalendarRequest, $0.CalendarResponse>(
        'GetCalendar',
        getCalendar_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.CalendarRequest.fromBuffer(value),
        ($0.CalendarResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.PollRemoteRequest, $0.PollRemoteResponse>(
        'PollRemote',
        pollRemote_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.PollRemoteRequest.fromBuffer(value),
        ($0.PollRemoteResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ReportRemoteStateRequest,
            $0.ReportRemoteStateResponse>(
        'ReportRemoteState',
        reportRemoteState_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.ReportRemoteStateRequest.fromBuffer(value),
        ($0.ReportRemoteStateResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ListRemoteTargetsRequest,
            $0.ListRemoteTargetsResponse>(
        'ListRemoteTargets',
        listRemoteTargets_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.ListRemoteTargetsRequest.fromBuffer(value),
        ($0.ListRemoteTargetsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.SendRemoteCommandRequest,
            $0.SendRemoteCommandResponse>(
        'SendRemoteCommand',
        sendRemoteCommand_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.SendRemoteCommandRequest.fromBuffer(value),
        ($0.SendRemoteCommandResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.WatchRemoteStateRequest,
            $0.WatchRemoteStateResponse>(
        'WatchRemoteState',
        watchRemoteState_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.WatchRemoteStateRequest.fromBuffer(value),
        ($0.WatchRemoteStateResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.RequestRemoteAccessRequest,
            $0.RequestRemoteAccessResponse>(
        'RequestRemoteAccess',
        requestRemoteAccess_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.RequestRemoteAccessRequest.fromBuffer(value),
        ($0.RequestRemoteAccessResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.AnswerRemoteAccessRequest,
            $0.AnswerRemoteAccessResponse>(
        'AnswerRemoteAccess',
        answerRemoteAccess_Pre,
        false,
        false,
        ($core.List<$core.int> value) =>
            $0.AnswerRemoteAccessRequest.fromBuffer(value),
        ($0.AnswerRemoteAccessResponse value) => value.writeToBuffer()));
  }

  $async.Future<$0.CatalogResponse> getCatalog_Pre($grpc.ServiceCall $call,
      $async.Future<$0.CatalogRequest> $request) async {
    return getCatalog($call, await $request);
  }

  $async.Future<$0.CatalogResponse> getCatalog(
      $grpc.ServiceCall call, $0.CatalogRequest request);

  $async.Future<$0.SearchFiltersResponse> getSearchFilters_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.SearchFiltersRequest> $request) async {
    return getSearchFilters($call, await $request);
  }

  $async.Future<$0.SearchFiltersResponse> getSearchFilters(
      $grpc.ServiceCall call, $0.SearchFiltersRequest request);

  $async.Future<$0.SearchResponse> search_Pre(
      $grpc.ServiceCall $call, $async.Future<$0.SearchRequest> $request) async {
    return search($call, await $request);
  }

  $async.Future<$0.SearchResponse> search(
      $grpc.ServiceCall call, $0.SearchRequest request);

  $async.Future<$0.DetailsResponse> getDetails_Pre($grpc.ServiceCall $call,
      $async.Future<$0.DetailsRequest> $request) async {
    return getDetails($call, await $request);
  }

  $async.Future<$0.DetailsResponse> getDetails(
      $grpc.ServiceCall call, $0.DetailsRequest request);

  $async.Future<$0.BrowseResponse> browse_Pre(
      $grpc.ServiceCall $call, $async.Future<$0.BrowseRequest> $request) async {
    return browse($call, await $request);
  }

  $async.Future<$0.BrowseResponse> browse(
      $grpc.ServiceCall call, $0.BrowseRequest request);

  $async.Future<$0.StreamsResponse> getStreams_Pre($grpc.ServiceCall $call,
      $async.Future<$0.StreamsRequest> $request) async {
    return getStreams($call, await $request);
  }

  $async.Future<$0.StreamsResponse> getStreams(
      $grpc.ServiceCall call, $0.StreamsRequest request);

  $async.Stream<$0.ResolveStreamEvent> resolveStream_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ResolveRequest> $request) async* {
    yield* resolveStream($call, await $request);
  }

  $async.Stream<$0.ResolveStreamEvent> resolveStream(
      $grpc.ServiceCall call, $0.ResolveRequest request);

  $async.Future<$0.ProgressResponse> updateProgress_Pre($grpc.ServiceCall $call,
      $async.Future<$0.ProgressRequest> $request) async {
    return updateProgress($call, await $request);
  }

  $async.Future<$0.ProgressResponse> updateProgress(
      $grpc.ServiceCall call, $0.ProgressRequest request);

  $async.Future<$0.DeleteProgressResponse> deleteProgress_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DeleteProgressRequest> $request) async {
    return deleteProgress($call, await $request);
  }

  $async.Future<$0.DeleteProgressResponse> deleteProgress(
      $grpc.ServiceCall call, $0.DeleteProgressRequest request);

  $async.Future<$0.ContinueWatchingResponse> getContinueWatching_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ContinueWatchingRequest> $request) async {
    return getContinueWatching($call, await $request);
  }

  $async.Future<$0.ContinueWatchingResponse> getContinueWatching(
      $grpc.ServiceCall call, $0.ContinueWatchingRequest request);

  $async.Future<$0.PluginListResponse> listPlugins_Pre($grpc.ServiceCall $call,
      $async.Future<$0.PluginListRequest> $request) async {
    return listPlugins($call, await $request);
  }

  $async.Future<$0.PluginListResponse> listPlugins(
      $grpc.ServiceCall call, $0.PluginListRequest request);

  $async.Future<$0.DownloadOptionsResponse> getDownloadOptions_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DownloadOptionsRequest> $request) async {
    return getDownloadOptions($call, await $request);
  }

  $async.Future<$0.DownloadOptionsResponse> getDownloadOptions(
      $grpc.ServiceCall call, $0.DownloadOptionsRequest request);

  $async.Future<$0.DownloadInfo> createDownload_Pre($grpc.ServiceCall $call,
      $async.Future<$0.CreateDownloadRequest> $request) async {
    return createDownload($call, await $request);
  }

  $async.Future<$0.DownloadInfo> createDownload(
      $grpc.ServiceCall call, $0.CreateDownloadRequest request);

  $async.Future<$0.ListDownloadsResponse> listDownloads_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ListDownloadsRequest> $request) async {
    return listDownloads($call, await $request);
  }

  $async.Future<$0.ListDownloadsResponse> listDownloads(
      $grpc.ServiceCall call, $0.ListDownloadsRequest request);

  $async.Future<$0.DownloadActionResponse> cancelDownload_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DownloadIdRequest> $request) async {
    return cancelDownload($call, await $request);
  }

  $async.Future<$0.DownloadActionResponse> cancelDownload(
      $grpc.ServiceCall call, $0.DownloadIdRequest request);

  $async.Future<$0.DownloadActionResponse> deleteDownload_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DownloadIdRequest> $request) async {
    return deleteDownload($call, await $request);
  }

  $async.Future<$0.DownloadActionResponse> deleteDownload(
      $grpc.ServiceCall call, $0.DownloadIdRequest request);

  $async.Future<$0.CreateDownloadsResponse> createDownloads_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.CreateDownloadsRequest> $request) async {
    return createDownloads($call, await $request);
  }

  $async.Future<$0.CreateDownloadsResponse> createDownloads(
      $grpc.ServiceCall call, $0.CreateDownloadsRequest request);

  $async.Future<$0.DownloadActionResponse> ackDownloadFetched_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DownloadIdRequest> $request) async {
    return ackDownloadFetched($call, await $request);
  }

  $async.Future<$0.DownloadActionResponse> ackDownloadFetched(
      $grpc.ServiceCall call, $0.DownloadIdRequest request);

  $async.Future<$0.ReleasePlaybackResponse> releasePlayback_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ReleasePlaybackRequest> $request) async {
    return releasePlayback($call, await $request);
  }

  $async.Future<$0.ReleasePlaybackResponse> releasePlayback(
      $grpc.ServiceCall call, $0.ReleasePlaybackRequest request);

  $async.Future<$0.WarmStreamResponse> warmStream_Pre($grpc.ServiceCall $call,
      $async.Future<$0.WarmStreamRequest> $request) async {
    return warmStream($call, await $request);
  }

  $async.Future<$0.WarmStreamResponse> warmStream(
      $grpc.ServiceCall call, $0.WarmStreamRequest request);

  $async.Future<$0.MyListResponse> getMyList_Pre(
      $grpc.ServiceCall $call, $async.Future<$0.MyListRequest> $request) async {
    return getMyList($call, await $request);
  }

  $async.Future<$0.MyListResponse> getMyList(
      $grpc.ServiceCall call, $0.MyListRequest request);

  $async.Future<$0.SetMyListItemResponse> setMyListItem_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.SetMyListItemRequest> $request) async {
    return setMyListItem($call, await $request);
  }

  $async.Future<$0.SetMyListItemResponse> setMyListItem(
      $grpc.ServiceCall call, $0.SetMyListItemRequest request);

  $async.Future<$0.PlaylistsResponse> getPlaylists_Pre($grpc.ServiceCall $call,
      $async.Future<$0.PlaylistsRequest> $request) async {
    return getPlaylists($call, await $request);
  }

  $async.Future<$0.PlaylistsResponse> getPlaylists(
      $grpc.ServiceCall call, $0.PlaylistsRequest request);

  $async.Future<$0.Playlist> getPlaylist_Pre($grpc.ServiceCall $call,
      $async.Future<$0.PlaylistRequest> $request) async {
    return getPlaylist($call, await $request);
  }

  $async.Future<$0.Playlist> getPlaylist(
      $grpc.ServiceCall call, $0.PlaylistRequest request);

  $async.Future<$0.Playlist> savePlaylist_Pre($grpc.ServiceCall $call,
      $async.Future<$0.SavePlaylistRequest> $request) async {
    return savePlaylist($call, await $request);
  }

  $async.Future<$0.Playlist> savePlaylist(
      $grpc.ServiceCall call, $0.SavePlaylistRequest request);

  $async.Future<$0.AddToPlaylistResponse> addToPlaylist_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.AddToPlaylistRequest> $request) async {
    return addToPlaylist($call, await $request);
  }

  $async.Future<$0.AddToPlaylistResponse> addToPlaylist(
      $grpc.ServiceCall call, $0.AddToPlaylistRequest request);

  $async.Future<$0.DeletePlaylistResponse> deletePlaylist_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.DeletePlaylistRequest> $request) async {
    return deletePlaylist($call, await $request);
  }

  $async.Future<$0.DeletePlaylistResponse> deletePlaylist(
      $grpc.ServiceCall call, $0.DeletePlaylistRequest request);

  $async.Future<$0.NewEpisodesResponse> getNewEpisodes_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.NewEpisodesRequest> $request) async {
    return getNewEpisodes($call, await $request);
  }

  $async.Future<$0.NewEpisodesResponse> getNewEpisodes(
      $grpc.ServiceCall call, $0.NewEpisodesRequest request);

  $async.Future<$0.CalendarResponse> getCalendar_Pre($grpc.ServiceCall $call,
      $async.Future<$0.CalendarRequest> $request) async {
    return getCalendar($call, await $request);
  }

  $async.Future<$0.CalendarResponse> getCalendar(
      $grpc.ServiceCall call, $0.CalendarRequest request);

  $async.Future<$0.PollRemoteResponse> pollRemote_Pre($grpc.ServiceCall $call,
      $async.Future<$0.PollRemoteRequest> $request) async {
    return pollRemote($call, await $request);
  }

  $async.Future<$0.PollRemoteResponse> pollRemote(
      $grpc.ServiceCall call, $0.PollRemoteRequest request);

  $async.Future<$0.ReportRemoteStateResponse> reportRemoteState_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ReportRemoteStateRequest> $request) async {
    return reportRemoteState($call, await $request);
  }

  $async.Future<$0.ReportRemoteStateResponse> reportRemoteState(
      $grpc.ServiceCall call, $0.ReportRemoteStateRequest request);

  $async.Future<$0.ListRemoteTargetsResponse> listRemoteTargets_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ListRemoteTargetsRequest> $request) async {
    return listRemoteTargets($call, await $request);
  }

  $async.Future<$0.ListRemoteTargetsResponse> listRemoteTargets(
      $grpc.ServiceCall call, $0.ListRemoteTargetsRequest request);

  $async.Future<$0.SendRemoteCommandResponse> sendRemoteCommand_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.SendRemoteCommandRequest> $request) async {
    return sendRemoteCommand($call, await $request);
  }

  $async.Future<$0.SendRemoteCommandResponse> sendRemoteCommand(
      $grpc.ServiceCall call, $0.SendRemoteCommandRequest request);

  $async.Future<$0.WatchRemoteStateResponse> watchRemoteState_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.WatchRemoteStateRequest> $request) async {
    return watchRemoteState($call, await $request);
  }

  $async.Future<$0.WatchRemoteStateResponse> watchRemoteState(
      $grpc.ServiceCall call, $0.WatchRemoteStateRequest request);

  $async.Future<$0.RequestRemoteAccessResponse> requestRemoteAccess_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.RequestRemoteAccessRequest> $request) async {
    return requestRemoteAccess($call, await $request);
  }

  $async.Future<$0.RequestRemoteAccessResponse> requestRemoteAccess(
      $grpc.ServiceCall call, $0.RequestRemoteAccessRequest request);

  $async.Future<$0.AnswerRemoteAccessResponse> answerRemoteAccess_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.AnswerRemoteAccessRequest> $request) async {
    return answerRemoteAccess($call, await $request);
  }

  $async.Future<$0.AnswerRemoteAccessResponse> answerRemoteAccess(
      $grpc.ServiceCall call, $0.AnswerRemoteAccessRequest request);
}
