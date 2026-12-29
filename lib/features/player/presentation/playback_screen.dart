import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/app_lifecycle.dart';
import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart'
    show
        DetailsResponse,
        RemoteAction,
        RemoteCommand,
        RemotePlayerState,
        RemotePlayerState_Phase,
        RemoteTrack,
        StreamSource;
import '../../../core/grpc/grpc_errors.dart' show grpcMessage;
import '../../../core/perf_profile.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/metrics.dart';
import '../../../core/utils/perf_log.dart';
import '../../../features/media/bloc/plugin_bloc.dart';
import '../../../features/media/data/media_repository.dart';
import '../../../features/settings/data/autoplay_options.dart';
import '../../../features/settings/data/settings_repository.dart';
import '../../../shared/player/media_session.dart';
import '../../../shared/player/player_loading_backdrop.dart';
import '../../../shared/utils/back_dispatch.dart';
import '../../../shared/widgets/tv_focusable.dart';
import '../bloc/playback_bloc.dart';
import '../bloc/playback_event.dart';
import '../bloc/playback_state.dart';
import '../bloc/player_ui_cubit.dart';
import '../bloc/player_ui_state.dart';
import '../../audio/audio_controller.dart';
import '../audio_lang_pref.dart';
import '../autoplay.dart';
import '../forced_subtitles.dart';
import '../content_view_mode.dart';
import '../cw_progress.dart';
import '../../../core/grpc/episode_numbering.dart';
import '../../remote/remote_access.dart' show remoteBackdrop;
import '../../remote/remote_receiver.dart';
import '../player_info.dart';
import '../engine/player_engine.dart';
import '../episode_poster.dart';
import '../episode_nav.dart' show stepToAdjacentSeason;
import '../player_languages.dart';
import '../episode_prefetch.dart';
import '../models/playback_args.dart';
import '../models/skip_interval.dart';
import '../next_episode_countdown.dart';
import '../playback_auto_retry.dart';
import '../player_tuning.dart';
import '../progress_heartbeat.dart';
import '../../media/episode_kind.dart';
import '../playback_episode_list.dart';
import '../still_watching.dart';
import '../profile_lease_conflict.dart';
import '../models/duration_format.dart';
import '../remote_seek.dart';
import '../resume_seek.dart';
import '../source_continuity.dart';
import '../live_failover.dart';
import '../source_preference.dart';
import 'widgets/player_audio_artwork.dart';
import 'widgets/player_info_panel.dart';
import 'widgets/player_overlay.dart';
import 'widgets/player_settings_panel.dart';
import 'widgets/skip_intro_button.dart';

part 'playback_screen/view.dart';
part 'playback_screen/next_episode_banner.dart';
part 'playback_screen/error_overlay.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Entry point — risolve PlaybackArgs dall'extra di GoRouter
// ─────────────────────────────────────────────────────────────────────────────

class PlaybackScreen extends StatelessWidget {
  final String pluginId;
  final String mediaId;

  const PlaybackScreen(
      {super.key, required this.pluginId, required this.mediaId});

  @override
  Widget build(BuildContext context) {
    final extra = GoRouterState.of(context).extra as Map<String, dynamic>?;
    final args =
        PlaybackArgs.fromExtra(extra, pluginId: pluginId, mediaId: mediaId);

    return BlocProvider(
      create: (_) {
        perfReset('PLAY $pluginId / $mediaId'
            ' (live=${args.isLive}, seekTo=${args.seekTo}s)');
        final bloc = getIt<PlaybackBloc>();
        final startPositionSec =
            resolveStartPositionSec(isLive: args.isLive, seekTo: args.seekTo);
        if (args.directUrl != null && args.directUrl!.isNotEmpty) {
          bloc.add(UseDirectUrlEvent(
              url: args.directUrl!,
              httpHeaders: args.directUrlHeaders,
              format: args.directUrlFormat));
        } else if (args.directStreamId != null &&
            args.directStreamId!.isNotEmpty) {
          bloc.add(SelectStreamEvent(
              pluginId: pluginId,
              streamId: args.directStreamId!,
              resumeOf: args.resumeOf,
              startPositionSec: startPositionSec,
              takeOver: args.takeOver));
        } else {
          bloc.add(InitializeVideoEvent(
            pluginId: pluginId,
            mediaId: mediaId,
            preferredLabel: args.sourceLabel,
            seriesId: args.parentId,
            startPositionSec: startPositionSec,
            takeOver: args.takeOver,
          ));
        }
        return bloc;
      },
      child: _PlaybackView(pluginId: pluginId, mediaId: mediaId, args: args),
    );
  }
}
