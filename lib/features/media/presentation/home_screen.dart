import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, kDebugMode;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../audio/presentation/tv/tv_audio_home.dart';
import '../../../core/motion.dart';
import '../../../core/widgets/smart_logo.dart';

import '../../auth/bloc/auth_bloc.dart';
import '../../auth/bloc/auth_event.dart';
import '../../auth/friendly_error.dart';
import '../../../core/di/injection.dart';
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/utils/app_exit.dart';
import '../../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../../core/grpc/grpc_errors.dart';
import '../../../core/perf_profile.dart';
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/update/update_prompt.dart';
import '../../../core/utils/image_sizing.dart';
import '../../../core/router/app_router.dart' show appRouter;
import '../../../core/utils/metrics.dart';
import '../../../core/watch_next.dart';
import '../data/media_repository.dart';
import '../my_list.dart';
import '../no_plugins.dart';
import '../../../core/utils/media_type.dart';
import '../plugin_kinds.dart';
import '../../player/episode_poster.dart' show episodeBadge;
import '../../../shared/sdui/blocks/card_carousel_block_view.dart'
    show carouselBackToStart;
import '../../../shared/sdui/sdui_block.dart';
import '../../../shared/sdui/sdui_block_view.dart';
import '../../../shared/sdui/sdui_parser.dart';
import '../../../shared/sdui/sport_theme.dart';
import '../../../shared/utils/back_dispatch.dart';
import '../../../shared/utils/built_cards.dart';
import '../../../shared/utils/edge_scroll.dart';
import '../../../shared/utils/held_arrow.dart';
import '../../../shared/utils/held_key_gate.dart';
import '../../../shared/utils/held_glide.dart';
import '../../../shared/utils/row_hold_pacer.dart';
import 'widgets/home_hero_background.dart';
import 'widgets/home_hero_logo.dart';
import 'widgets/plugin_nav.dart';
import 'widgets/quick_search_area.dart';
import '../../../shared/utils/safe_focus.dart';
import 'widgets/media_details_popup.dart';
import '../../../shared/widgets/card_badge.dart';
import '../../../shared/widgets/error_retry_view.dart';
import '../../../shared/widgets/open_catalog_item.dart';
import '../../../shared/widgets/offline_banner.dart';
import '../../../shared/widgets/pileus_spinner.dart';
import '../../../shared/widgets/settings/plugin_reorder_dialog.dart';
import '../../../shared/widgets/tv_focusable.dart';
import '../bloc/continue_watching_bloc.dart';
import '../bloc/continue_watching_event.dart';
import '../bloc/continue_watching_state.dart';
import '../bloc/discovery_bloc.dart';
import '../bloc/discovery_event.dart';
import 'live_rows_refresher.dart';
import '../bloc/discovery_state.dart';
import '../paging.dart';
import '../bloc/plugin_bloc.dart';
import '../bloc/plugin_event.dart';
import '../bloc/plugin_state.dart';
import '../data/continue_watching_item.dart';
import '../../player/continue_watching_launch.dart';
import '../../player/resolve_and_play.dart' show PlayerLaunchGuard;
import '../../player/source_preference.dart'
    show choosePlaySource, languageNotice;
import '../../player/stream_warmer.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

part 'home_screen/home_view.dart';
part 'home_screen/plugin_page.dart';
part 'home_screen/shell.dart';
part 'home_screen/carousel.dart';
part 'home_screen/meta_zone.dart';
part 'home_screen/sections.dart';
part 'home_screen/continue_watching.dart';
part 'home_screen/popups.dart';

// ── constants ──────────────────────────────────────────────────────────────────

const int _kVisibleCards = 7; // cards visible at once in the poster carousel
// Must match card_carousel_block_view.dart's own copy — used here only to
// reserve the correct vertical space above a featured row (see
// carouselTop in _StandardHomeShellState.build()), before that widget
// itself is built.
const int _kVisibleCardsFeatured = 5;
// _kQuickSearchVisibleCards/_kMinSearchLength moved to
// widgets/quick_search_area.dart with the widget that used them.

// All ratios target a 1920×1080 (16:9 TV) baseline.
// Horizontal padding/card-gap used to be duplicated here as _rHPad/_rCardGap
// and again in card_carousel_block_view.dart — both now pull from
// AppScale.catalogHPadRatio/catalogGapRatio, the single source.
// Use inside LayoutBuilder:
//   final hPad    = AppScale.catalogHPadRatio(w);
//   final cardGap = AppScale.catalogGapRatio(w);   etc.

// Absolute — only used where LayoutBuilder is unavailable (nav panel width).
// _kHPad and _sideNavW are now computed at runtime from screen size (see
// AppScale.catalogHPadRatio above). Kept as fallback references for any
// legacy direct usage.
const double _sideNavRatio = 460.0 / 1920.0;

// Plugin display name / icon come from the server (manifest `name:` /
// `icon:`); `pluginLabel()` in widgets/plugin_nav.dart is the shared
// helper. No per-plugin table here.

// ── FSM ────────────────────────────────────────────────────────────────────────

enum _HomeFsm { loading, browsing, heroFocused, navOpen }

// ── HomeScreen ─────────────────────────────────────────────────────────────────

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // PluginBloc/ContinueWatchingBloc are lazy singletons (see
    // injection.dart) that AuthBloc's splash-time fast path (the "skip
    // straight to remembered profile" branch of _onAppStarted) may have
    // already dispatched into and warmed up before this screen ever
    // mounted — BlocProvider.value reuses that same instance instead of
    // recreating it (which would re-dispatch from zero and throw away the
    // head start). The still-initial-state guard below covers every other
    // path to /home (explicit profile picker, new profile creation), where
    // nothing has loaded yet.
    final pluginBloc = getIt<PluginBloc>();
    if (pluginBloc.state is PluginInitial) {
      pluginBloc.add(const LoadPluginsEvent());
    }
    final continueWatchingBloc = getIt<ContinueWatchingBloc>();
    if (continueWatchingBloc.state is ContinueWatchingInitial) {
      continueWatchingBloc.add(const LoadContinueWatchingEvent());
    }
    return MultiBlocProvider(
      providers: [
        BlocProvider.value(value: pluginBloc),
        BlocProvider.value(value: continueWatchingBloc),
      ],
      child: const Stack(
        children: [
          _HomeView(),
          Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: Center(child: OfflineBanner())),
        ],
      ),
    );
  }
}
