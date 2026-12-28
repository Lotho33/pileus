import 'dart:async';
import 'dart:math' as math;

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/di/injection.dart';
import '../core/grpc/auth_interceptor.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_state.dart';
import '../features/audio/audio_downloads.dart';
import '../features/remote/remote_cast.dart';
import 'mobile_router.dart';
import 'mobile_transitions.dart';

/// Root of the mobile (phone/tablet) flavor. Deliberately thin: it reuses
/// the TV app's [AuthBloc] (a `get_it` singleton) and mirrors the same
/// "session state → top-level navigation" wiring as `lib/main.dart`, only
/// against [mobileRouter] instead of the TV router.
class PileusMobileApp extends StatelessWidget {
  const PileusMobileApp({super.key});

  // See PileusDesktopApp's identical field for why this exists.
  static final _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

  // Once per run and profile: a copy the previous run left half-done (the app was closed
  // while the server was still preparing the track) is picked up again as
  // soon as the session's profile is known. Nothing on the list, no timer.
  static final _pendingResumed = <String>{};

  @override
  Widget build(BuildContext context) {
    return BlocProvider<AuthBloc>.value(
      value: getIt<AuthBloc>(),
      child: BlocListener<AuthBloc, AuthState>(
        listener: (context, state) {
          if (state is AuthenticatedState) {
            getIt<AuthInterceptor>()
                .setCredentials(state.jwt, state.activeProfileId);
            if (_pendingResumed.add(state.activeProfileId)) {
              unawaited(AudioDownloads.instance.resumePending());
            }
          } else if (state is DevicePairingRequired) {
            getIt<AuthInterceptor>().clear();
          }

          // "Guarda su TV" (remote_cast.dart) is this session's choice, and
          // the /player redirect only checks that a target exists: left set,
          // a logout or a profile switch sends the next session's launches to
          // the previous session's TV, which answers not_allowed/offline/self
          // and nothing ever plays on the phone. Same staleness
          // AuthBloc._resetHomePrefetchBlocs already drops for the home blocs.
          if (state is DevicePairingRequired ||
              state is ServerDiscoveryRequired ||
              state is ProfileSelectionRequired) {
            RemoteCast.instance.target.value = null;
          }

          if (state is DevicePairingRequired) {
            mobileRouter.go('/pairing');
            if (state.reason != null) {
              _scaffoldMessengerKey.currentState
                  ?.showSnackBar(SnackBar(content: Text(state.reason!)));
            }
          } else if (state is ServerDiscoveryRequired) {
            mobileRouter.go('/discovery');
          } else if (state is ProfileSelectionRequired) {
            mobileRouter.go('/profiles');
          } else if (state is AuthenticatedState) {
            // The mobile pairing/profile screens don't self-navigate on
            // success (unlike the TV ones), so drive it from here.
            mobileRouter.go('/home');
          }
        },
        child: MaterialApp.router(
          title: 'Pileus',
          debugShowCheckedModeBanner: false,
          scaffoldMessengerKey: _scaffoldMessengerKey,
          theme: AppTheme.dark()
              .copyWith(pageTransitionsTheme: PileusPageTransitions.theme),
          routerConfig: mobileRouter,
          // Nudge every text size up ~13% (the base sizes read a touch small
          // on a phone), still honouring the user's own system text-scale on
          // top, capped so an accessibility-large setting doesn't blow the
          // fixed-height rows apart.
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            final base = mq.textScaler.scale(1.0);
            return MediaQuery(
              data: mq.copyWith(
                textScaler:
                    TextScaler.linear(math.min(base * 1.13, base + 0.6)),
              ),
              child: child!,
            );
          },
        ),
      ),
    );
  }
}
