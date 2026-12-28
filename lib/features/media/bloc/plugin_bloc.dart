import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/grpc/clients/media_client.dart';
import '../../../core/grpc/grpc_errors.dart';
import '../../auth/friendly_error.dart';
import '../data/media_repository.dart';
import 'plugin_event.dart';
import 'plugin_state.dart';

EventTransformer<E> _sequential<E>() {
  return (events, mapper) => events.asyncExpand(mapper);
}

class PluginBloc extends Bloc<PluginEvent, PluginState> {
  final MediaRepository _repo;
  final void Function()? onSessionExpired;
  final void Function()? onProfileLocked;
  Timer? _pollTimer;

  static const _pollInterval = Duration(seconds: 30);

  // Offline (PluginsLoaded.offline): set when the list on screen can't be
  // refreshed — at once for a cold start drawn from disk, after two failed
  // polls in a row otherwise (one can be a blip). While offline it retries
  // every [_offlineRetry] instead of waiting out the 30 s poll, so the home
  // comes back to life soon after the server does.
  static const _offlineRetry = Duration(seconds: 10);
  int _failedRefreshes = 0;
  Timer? _offlineRetryTimer;

  void _markOffline(Emitter<PluginState> emit) {
    final current = state;
    if (current is PluginsLoaded && !current.offline) {
      emit(PluginsLoaded(current.plugins, offline: true));
    }
    _offlineRetryTimer?.cancel();
    _offlineRetryTimer = Timer(_offlineRetry, () {
      if (!isClosed && _pollPauseDepth == 0) add(const RefreshPluginsEvent());
    });
  }

  void _markOnline() {
    _failedRefreshes = 0;
    _offlineRetryTimer?.cancel();
    _offlineRetryTimer = null;
  }

  PluginBloc(this._repo, {this.onSessionExpired, this.onProfileLocked})
      : super(const PluginInitial()) {
    on<LoadPluginsEvent>(_onLoad);
    on<RefreshPluginsEvent>(_onRefresh);
    on<LoadPluginSettingsEvent>(_onLoadSettings);
    // Same concurrency hazard as ReorderPluginEvent below: _onSaveSetting
    // emits twice (saved, then reloaded from a second network round-trip),
    // so two Save presses on different fields close together can interleave
    // their final emits — whichever save's reload lands last "wins" the
    // displayed state, not whichever the user pressed last.
    on<SavePluginSettingEvent>(_onSaveSetting, transformer: _sequential());
    // flutter_bloc's default transformer runs handlers concurrently. A D-pad
    // "move" during reorder fires one ReorderPluginEvent per arrow press, and
    // fast repeated presses (normal on a remote) would otherwise overlap:
    // each handler snapshots `state` independently before the previous
    // handler's save+emit lands, so the persisted order ends up decided by
    // which write *finishes* last rather than the last move the user made —
    // exactly the "sticks sometimes, looks random" symptom. Processing them
    // one at a time (each waits for the previous to fully complete) fixes it.
    on<ReorderPluginEvent>(_onReorder, transformer: _sequential());
  }

  // Full load. With a list on disk from the last session (see
  // MediaRepository.cachedPlugins) the home is drawn from it at once and the
  // live answer replaces it; without one, PluginLoading first as before.
  Future<void> _onLoad(
      LoadPluginsEvent event, Emitter<PluginState> emit) async {
    List<PluginInfo>? cached;
    try {
      cached = await _repo.cachedPlugins();
    } catch (_) {}
    if (cached != null && cached.isNotEmpty) {
      emit(PluginsLoaded(cached));
    } else {
      emit(const PluginLoading());
    }
    try {
      final plugins = await _repo.listPlugins();
      _markOnline();
      emit(PluginsLoaded(plugins));
      _startPolling();
    } catch (e) {
      if (isUnauthenticated(e)) {
        onSessionExpired?.call();
        return;
      }
      if (isProfileLocked(e)) {
        onProfileLocked?.call();
        return;
      }
      final certMismatch = looksLikeCertificateMismatch(e);
      // Drawn from disk and the server just didn't answer: keep the home
      // up and let the poll catch up when it's back. A changed certificate
      // is different — only the error screen can say what to do about it.
      if (cached != null && cached.isNotEmpty && !certMismatch) {
        _startPolling();
        _markOffline(emit);
        return;
      }
      emit(PluginError(friendlyOperationErrorMessage(e), certMismatch: certMismatch));
      // Nothing on disk to fall back on, so the error screen would otherwise
      // stay up until the user taps "Riprova" — even when the server comes
      // back a moment later. Same background retry as the from-disk case
      // above; the first success replaces the error (a changed certificate
      // is different, see the comment up there).
      if (!certMismatch) {
        _startPolling();
        _markOffline(emit);
      }
    }
  }

  // Silent refresh — keeps current list visible while fetching.
  Future<void> _onRefresh(
      RefreshPluginsEvent event, Emitter<PluginState> emit) async {
    try {
      final plugins = await _repo.listPlugins();
      _markOnline();
      // Only emit if state changed — avoids unnecessary rebuilds. Coming
      // back from offline always emits (it clears the flag).
      final current = state;
      if (current is PluginsLoaded && !event.force && !current.offline) {
        final changed = plugins.length != current.plugins.length ||
            _statusChanged(current.plugins, plugins);
        if (changed) emit(PluginsLoaded(plugins));
      } else {
        emit(PluginsLoaded(plugins));
      }
    } catch (e) {
      if (isUnauthenticated(e)) {
        onSessionExpired?.call();
        return;
      }
      if (isProfileLocked(e)) {
        onProfileLocked?.call();
        return;
      }
      // Otherwise don't replace a working list with an error on a
      // background poll — at most say the server isn't answering.
      _failedRefreshes++;
      final current = state;
      if ((current is PluginsLoaded && current.offline) ||
          _failedRefreshes >= 2) {
        _markOffline(emit);
      }
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      if (!isClosed && _pollPauseDepth == 0) add(const RefreshPluginsEvent());
    });
  }

  // The 30s plugin-status poll is only useful while the plugin list is on
  // screen (home / Impostazioni plugin). During playback — a movie is 90+
  // minutes — each poll is a wasted gRPC round-trip + JSON decode that can
  // show up as a micro-stutter on a weak box. PlaybackScreen brackets its
  // lifetime with pause/resume; a depth counter so nested/overlapping
  // callers can't resume it early.
  int _pollPauseDepth = 0;
  void pausePolling() => _pollPauseDepth++;
  void resumePolling() {
    if (_pollPauseDepth > 0) _pollPauseDepth--;
  }

  Future<void> _onReorder(
      ReorderPluginEvent event, Emitter<PluginState> emit) async {
    final current = state;
    if (current is! PluginsLoaded) return;
    // The order arrives as plugin ids (see ReorderPluginEvent), resolved
    // here against the live list: what the dialog still knows keeps the
    // sequence it asked for, plugins that showed up since it opened are kept
    // at the end, and ones that went away are skipped instead of throwing
    // out of the handler.
    final unseen = {for (final p in current.plugins) p.pluginId: p};
    final list = <PluginInfo>[];
    for (final id in event.pluginIds) {
      final plugin = unseen.remove(id);
      if (plugin != null) list.add(plugin);
    }
    list.addAll(unseen.values);
    try {
      await _repo.savePluginOrder(list.map((p) => p.pluginId).toList());
      emit(PluginsLoaded(list, offline: current.offline));
    } catch (_) {
      // Save failed — leave the previously-emitted (still-saved) order in
      // place rather than showing a reorder that didn't actually persist.
      // Same "don't break a working list over a background write" rationale
      // as _onRefresh above.
    }
  }

  bool _statusChanged(List a, List b) {
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      // pluginId first — catches reordering even when two plugins happen to
      // share identical status metadata (rare, but silently missing a
      // reorder made in another PluginBloc instance would be worse).
      if (a[i].pluginId != b[i].pluginId ||
          a[i].statusLabel != b[i].statusLabel ||
          a[i].statusDetail != b[i].statusDetail ||
          a[i].needsConfig != b[i].needsConfig ||
          a[i].isReady != b[i].isReady) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<void> close() {
    _pollTimer?.cancel();
    _offlineRetryTimer?.cancel();
    return super.close();
  }

  Future<void> _onLoadSettings(
      LoadPluginSettingsEvent event, Emitter<PluginState> emit) async {
    emit(PluginSettingsLoading(event.pluginId));
    try {
      final fields =
          await _repo.getPluginSettings(event.pluginId, event.profileId);
      emit(PluginSettingsLoaded(event.pluginId, fields));
    } catch (e) {
      if (isUnauthenticated(e)) {
        onSessionExpired?.call();
        return;
      }
      if (isProfileLocked(e)) {
        onProfileLocked?.call();
        return;
      }
      emit(PluginSettingsError(event.pluginId, friendlyOperationErrorMessage(e)));
    }
  }

  Future<void> _onSaveSetting(
      SavePluginSettingEvent event, Emitter<PluginState> emit) async {
    try {
      await _repo.savePluginSetting(
          event.pluginId, event.profileId, event.key, event.value);
      emit(PluginSettingsSaved(event.pluginId));
      final fields =
          await _repo.getPluginSettings(event.pluginId, event.profileId);
      emit(PluginSettingsLoaded(event.pluginId, fields));
    } catch (e) {
      if (isUnauthenticated(e)) {
        onSessionExpired?.call();
        return;
      }
      if (isProfileLocked(e)) {
        onProfileLocked?.call();
        return;
      }
      emit(PluginSettingsError(event.pluginId, friendlyOperationErrorMessage(e)));
    }
  }
}
