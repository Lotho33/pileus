import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/db/models/device_session.dart';
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/perf_profile.dart';
import '../../media/data/plugin_prefs.dart';
import 'profile_prefs.dart';

/// App preferences. Two tiers:
///
/// - **Device/hardware** (buffers, low-power mode, diagnostics, overscan) —
///   local only, never leave this device. These follow the box, not the
///   person.
/// - **Person-scoped** (subtitle appearance) — kept in a
///   [ProfilePrefs] blob that mycelium stores per profile
///   (`preferences_json`) and echoes on every `ListProfiles`, so they
///   follow the person to every paired device. Written through to a local
///   `key@$pid` SharedPreferences copy too, so a read works offline / before
///   the first sync, and the server push is debounced.
///
/// Deliberately NOT stored in Isar: the Isar collections in this app
/// (LocalProfile, DeviceSession, caches) all have a sync/wipe/session
/// lifecycle — mixing flat scalar prefs into that risks the same kind of
/// accidental-wipe bug already found in profile sync (see AuthRepository).
class SettingsRepository {
  SettingsRepository(this._prefs, this._interceptor, this._pushProfilePrefs);
  final SharedPreferences _prefs;
  final AuthInterceptor _interceptor;

  /// Debounced server push of a profile's preferences blob. Wired in
  /// injection.dart to AuthRepository.setProfilePreferences (via a getIt
  /// lookup, so a rebuildGrpcClients can't leave it stale).
  final Future<void> Function(String profileId, String prefsJson)
      _pushProfilePrefs;

  static const _kSubtitleFontSize = 'settings.subtitleFontSize';
  static const _kSubtitleColorArgb = 'settings.subtitleColorArgb';
  static const _kSubtitleBgEnabled = 'settings.subtitleBgEnabled';
  static const _kSubtitleBottomPadding = 'settings.subtitleBottomPadding';
  // Legacy (MiB) buffer keys — only read to migrate, see _bufferSec.
  static const _kPlayerBufferMiB = 'settings.playerBufferMiB';
  static const _kLiveBufferMiB = 'settings.liveBufferMiB';
  static const _kVodBufferSec = 'settings.vodBufferSec';
  static const _kLiveBufferSec = 'settings.liveBufferSec';
  static const _kLowPowerMode = 'settings.lowPowerMode';
  static const _kLowPowerAutoMigrated = 'settings.lowPowerAutoMigrated';
  static const _kUiAnimations = 'settings.uiAnimations';
  static const _kDiagnostics = 'settings.diagnostics';
  static const _kSoftwareVideoDecoder = 'settings.softwareVideoDecoder';
  static const _kLinuxHardwareVideo = 'settings.linuxHardwareVideo';
  // v2: the default flipped to on (see getCompatVideoSurface); a renamed key
  // so an "off" saved under the old default doesn't keep the box on the
  // software decoder.
  static const _kCompatVideoSurface = 'settings.compatVideoSurface2';
  static const _kMaxVideoHeight = 'settings.maxVideoHeight';
  static const _kOverscanPercent = 'settings.overscanPercent';
  static const _kProfilePrefsBlob = 'settings.profilePrefsBlob';

  // Playback reserve ("Riserva di riproduzione"), in SECONDS of media kept
  // buffered ahead — what every backend actually honours (ExoPlayer's
  // min/max buffer, mpv's demuxer-readahead-secs/cache-secs, hls.js's
  // maxBufferLength). Not per-profile (a device/network concern). Split VOD
  // vs live: a film wants a big cushion — some segments not yet in the
  // CDN's cache take 20–40s to arrive, and mycelium only reads ~45s ahead —
  // while a big live buffer just adds pre-roll and latency behind the edge.
  //
  // It used to be a MiB slider that Android merely treated as a time
  // multiplier (MiB/32 × 20s), so the label lied; stored MiB values are
  // migrated on first read (see _bufferSec).
  static const int vodBufferSecDefault = 60;
  static const int vodBufferSecMin = 15;
  static const int vodBufferSecMax = 180;
  static const int liveBufferSecDefault = 20;
  static const int liveBufferSecMin = 6;
  static const int liveBufferSecMax = 60;

  int getVodBufferSec() => _bufferSec(
        key: _kVodBufferSec,
        legacyMiBKey: _kPlayerBufferMiB,
        // The old MiB value's effective minBuffer on Android: MiB/32 × 20s.
        fromMiB: (mib) => mib / 32 * 20,
        def: vodBufferSecDefault,
        min: vodBufferSecMin,
        max: vodBufferSecMax,
      );
  Future<void> setVodBufferSec(int v) =>
      _prefs.setInt(_kVodBufferSec, v.clamp(vodBufferSecMin, vodBufferSecMax));

  int getLiveBufferSec() => _bufferSec(
        key: _kLiveBufferSec,
        legacyMiBKey: _kLiveBufferMiB,
        // Old live: MiB/16 × 16s.
        fromMiB: (mib) => mib / 16 * 16,
        def: liveBufferSecDefault,
        min: liveBufferSecMin,
        max: liveBufferSecMax,
      );
  Future<void> setLiveBufferSec(int v) => _prefs.setInt(
      _kLiveBufferSec, v.clamp(liveBufferSecMin, liveBufferSecMax));

  // New key if set; else a stored legacy MiB value converted (and written
  // back under the new key, the old one dropped) so a user's earlier choice
  // carries over; else the default.
  int _bufferSec({
    required String key,
    required String legacyMiBKey,
    required double Function(int mib) fromMiB,
    required int def,
    required int min,
    required int max,
  }) {
    final stored = _prefs.getInt(key);
    if (stored != null) return stored.clamp(min, max);
    final legacy = _prefs.getInt(legacyMiBKey);
    if (legacy == null) return def;
    final migrated = fromMiB(legacy).round().clamp(min, max);
    _prefs.setInt(key, migrated);
    _prefs.remove(legacyMiBKey);
    return migrated;
  }

  // "Modalità hardware modesto" — trims the UI's own GPU cost on weak boxes
  // (drops blur passes and scale-shader effects; see core/perf_profile.dart).
  // Device-level, not per-profile. Off by default, EXCEPT on boxes
  // main.dart's weak-device auto-detect flags (Amlogic S905W/X etc.) where
  // it's turned on once — after which `containsKey` is true and the user's
  // own toggle always wins.
  bool getLowPowerMode() => _prefs.getBool(_kLowPowerMode) ?? false;
  Future<void> setLowPowerMode(bool v) => _prefs.setBool(_kLowPowerMode, v);
  // Back to "Automatico": main() decides from the device every launch.
  Future<void> clearLowPowerMode() => _prefs.remove(_kLowPowerMode);
  // One-time move of the pre-2.0 auto-written value to Automatico (main.dart).
  bool isLowPowerAutoMigrated() =>
      _prefs.getBool(_kLowPowerAutoMigrated) ?? false;
  Future<void> setLowPowerAutoMigrated() =>
      _prefs.setBool(_kLowPowerAutoMigrated, true);

  // Whether the low-power flag has ever been written (by the user or by the
  // auto-detect). When false, main.dart is free to set it from hardware
  // detection; when true, that stored choice is authoritative.
  bool isLowPowerModeSet() => _prefs.containsKey(_kLowPowerMode);

  // "Animazioni" — with it off every interface transition, fade, scale and
  // scroll runs in zero time (see core/motion.dart). Device-level, not
  // per-profile: it's about what this box can draw smoothly. On by default,
  // Android TV included (with "hardware modesto" only the rows glide there),
  // but for the TV interface in a TV's browser or on a desktop.
  bool getUiAnimations() =>
      _prefs.getBool(_kUiAnimations) ??
      animationsByDefault(tv: tvUi, androidTv: isAndroidTv, web: kIsWeb);

  /// [web] apart: the TV browser build sets [isAndroidTv] too.
  @visibleForTesting
  static bool animationsByDefault(
          {required bool tv, required bool androidTv, required bool web}) =>
      !tv || (androidTv && !web);
  Future<void> setUiAnimations(bool v) => _prefs.setBool(_kUiAnimations, v);

  // Android player escape hatches for boxes whose video hardware misbehaves
  // (Tanix W2: picture freezes while audio goes on). Device-level, off by
  // default, applied to the next player created — see
  // PlayerEngine.configureAndroidVideo.
  //  - software decoder: ExoPlayer tries the software video decoders before
  //    the box's own (which stays as fallback). CPU-heavy above 720p.
  //  - compat surface: video drawn into a GL SurfaceTexture (the pre-fork
  //    path) instead of Flutter's SurfaceProducer.
  // Linux desktop only: GPU rendering + hardware decoding in mpv. Off by
  // default (software rendering, the known-safe path — see
  // PlayerEngine.configureDesktopVideo).
  bool getLinuxHardwareVideo() => _prefs.getBool(_kLinuxHardwareVideo) ?? false;
  Future<void> setLinuxHardwareVideo(bool v) =>
      _prefs.setBool(_kLinuxHardwareVideo, v);

  bool getSoftwareVideoDecoder() =>
      _prefs.getBool(_kSoftwareVideoDecoder) ?? false;
  Future<void> setSoftwareVideoDecoder(bool v) =>
      _prefs.setBool(_kSoftwareVideoDecoder, v);
  // On by default: the TV flavor runs Impeller on OpenGLES, where a
  // SurfaceTexture is the native path. The SurfaceProducer's ImageReader
  // asks the decoder for more output buffers than Amlogic's OMX decoders
  // allow ("newBufferCount 21 > 14" on the Tanix W2): their start failed
  // and ExoPlayer fell back to Google's software decoder, which drops most
  // frames at 1080p. Only read by the TV UI (tvSwitches).
  bool getCompatVideoSurface() => _prefs.getBool(_kCompatVideoSurface) ?? true;
  Future<void> setCompatVideoSurface(bool v) =>
      _prefs.setBool(_kCompatVideoSurface, v);

  // Highest video height the Android player's automatic quality may pick
  // (0 = no cap): the knob for a weak box or a line the viewer knows is
  // slow. ExoPlayer's own bandwidth meter can't see the CDN — the mycelium
  // proxy's pre-buffer and warm cache answer it from the LAN — so the real
  // speed comes from mycelium instead (upstream_speed.dart) and caps the
  // automatic quality while playing, always under this ceiling.
  // Device-level; an explicitly chosen quality in the player still wins.
  static const maxVideoHeightOptions = [0, 1080, 720, 480];
  int getMaxVideoHeight() {
    final v = _prefs.getInt(_kMaxVideoHeight) ?? 0;
    return maxVideoHeightOptions.contains(v) ? v : 0;
  }

  Future<void> setMaxVideoHeight(int v) => _prefs.setInt(
      _kMaxVideoHeight, maxVideoHeightOptions.contains(v) ? v : 0);

  // Field diagnostics: when on, a release build emits the `[pileus/perf]` /
  // `[pileus/jank]` trace — used to pull logs off a specific TV box without a
  // debug build. Off by default; read once in main() into `kPerfDiagnostics`,
  // so a change needs an app restart to take effect. Device-level.
  bool getDiagnostics() => _prefs.getBool(_kDiagnostics) ?? false;
  Future<void> setDiagnostics(bool v) => _prefs.setBool(_kDiagnostics, v);

  // TV overscan compensation: many TVs/boxes crop the outer ~3-5% of the
  // HDMI frame, so a full-bleed UI loses its edges (desktop has no
  // overscan, hence desktop is fine). This is the % of width/height inset
  // as a safe-area margin on every side, applied globally on Android in
  // main.dart. Device-level. `overscan` is a live ValueNotifier so the
  // Preferenze slider reflows the whole app as you adjust it, instead of
  // needing a restart. Default 0%: modern TVs/boxes show the full frame,
  // and a default inset reads as a border around the whole app; raise it
  // only on a TV that actually crops. A value the user already saved wins.
  static const double overscanPercentDefault = 0.0;
  static const double overscanPercentMax = 8.0;

  double getOverscanPercent() =>
      (_prefs.getDouble(_kOverscanPercent) ?? overscanPercentDefault)
          .clamp(0.0, overscanPercentMax);

  late final ValueNotifier<double> overscan =
      ValueNotifier<double>(getOverscanPercent());

  Future<void> setOverscanPercent(double v) async {
    final clamped = v.clamp(0.0, overscanPercentMax);
    overscan.value = clamped;
    await _prefs.setDouble(_kOverscanPercent, clamped);
  }

  // ── Person-scoped preferences blob (server-synced per profile) ────────────

  String _pid() => _interceptor.profileId ?? '';
  static String _blobKey(String pid) => '$_kProfilePrefsBlob@$pid';
  // Set when a push is attempted, cleared when it succeeds. A profile whose
  // flag is still set on the next sync has local edits that never reached
  // the server — they get retried, unless another device of the same profile
  // wrote a newer value in the meantime (see cacheProfilePrefsBlob).
  static String _dirtyKey(String pid) => '$_kProfilePrefsBlob.dirty@$pid';

  void _push(String pid, String json) {
    _pushProfilePrefs(pid, json).then((_) {
      // Only drop the flag if this json is still what's stored locally: a
      // newer edit landing while the push was in flight set dirty again, and
      // clearing it here would let the older server copy win on the next sync.
      if ((_prefs.getString(_blobKey(pid)) ?? '') == json) {
        _prefs.remove(_dirtyKey(pid));
      }
    }).catchError((_) {
      // Kept dirty; retried on the next settings change or profile sync.
    });
  }

  ProfilePrefs _cachedBlob = ProfilePrefs.empty;
  String _cachedBlobPid = '';

  ProfilePrefs get _blob {
    final pid = _pid();
    if (pid.isEmpty) return ProfilePrefs.empty;
    if (pid != _cachedBlobPid) {
      _cachedBlobPid = pid;
      _cachedBlob =
          ProfilePrefs.fromJson(_prefs.getString(_blobKey(pid)) ?? '');
    }
    return _cachedBlob;
  }

  /// Reconciles a profile's server-synced prefs blob with the local copy —
  /// called by AuthRepository.syncProfilesFromServer for every profile it
  /// gets back.
  ///
  /// - If this device still has an un-pushed local edit for the profile
  ///   (dirty flag set) *and* that edit is still the newest one, the local
  ///   copy wins: retry the push, keep local. Last-write-wins is fine here —
  ///   one person per profile.
  /// - Else if the server copy is newer (another device of the same profile
  ///   wrote while this one was offline), the local copy is stale: adopt the
  ///   server's instead of pushing the stale one over it.
  /// - Else if the server has nothing yet but the profile has local
  ///   `key@$pid` subtitle values (set before prefs became server-synced),
  ///   seed the blob from them and push once (one-time migration).
  /// - Else if the server's blob is empty but stamped, and not older than the
  ///   local one, the person undid the last customisation on another device
  ///   (e.g. showed the only hidden plugin again): adopt it.
  /// - Else if the server has nothing yet but this device holds a blob, keep
  ///   that one and push it back: an empty server blob also means the server
  ///   lost the prefs (reset, restore from an older backup), and writing the
  ///   empty copy over the local one would silently drop the plugin order,
  ///   the hidden plugins and the preferred language, which live only there.
  /// - Else adopt the server copy.
  Future<void> cacheProfilePrefsBlob(String profileId, String prefsJson) async {
    final localJson = _prefs.getString(_blobKey(profileId)) ?? '{}';
    final local = ProfilePrefs.fromJson(localJson);
    final server = ProfilePrefs.fromJson(prefsJson);
    // A dirty flag only says the push never landed, not that this copy is
    // the newest: while it was offline another device may have written. The
    // blobs' updatedAt breaks the tie; only compare when both carry one, so
    // an edit saved by a build that did not stamp yet keeps being retried.
    final bothStamped = local.updatedAt != null && server.updatedAt != null;
    final serverIsNewer = bothStamped && server.updatedAt! > local.updatedAt!;
    if ((_prefs.getBool(_dirtyKey(profileId)) ?? false) && !serverIsNewer) {
      _push(profileId, localJson);
      _applyBlob(profileId, local);
      return;
    }
    var prefs = server;
    if (prefs.isEmpty) {
      final seeded = _seedFromLocal(profileId);
      if (!seeded.isEmpty) {
        prefs = seeded;
        await _prefs.setBool(_dirtyKey(profileId), true);
        _push(profileId, seeded.toJson());
      } else if (!local.isEmpty && !_clearedSince(local, server)) {
        // The server came back with nothing for a profile this device has
        // already customised: the local blob is the only copy left, so it is
        // kept and pushed back instead of being overwritten with '{}'.
        prefs = local;
        await _prefs.setBool(_dirtyKey(profileId), true);
        _push(profileId, local.toJson());
      }
    }
    await _prefs.setString(_blobKey(profileId), prefs.toJson());
    _applyBlob(profileId, prefs);
  }

  /// Whether the empty [server] blob is an edit made after [local], rather than
  /// a blob the server never had or lost: those carry no stamp.
  static bool _clearedSince(ProfilePrefs local, ProfilePrefs server) {
    final cleared = server.updatedAt;
    return cleared != null && cleared >= (local.updatedAt ?? 0);
  }

  void _applyBlob(String profileId, ProfilePrefs prefs) {
    if (profileId == _pid()) {
      _cachedBlobPid = profileId;
      _cachedBlob = prefs;
    }
  }

  ProfilePrefs _seedFromLocal(String pid) => ProfilePrefs(
        subtitleFontSize: _prefs.getDouble('$_kSubtitleFontSize@$pid'),
        subtitleColorArgb: _prefs.getInt('$_kSubtitleColorArgb@$pid'),
        subtitleBgEnabled: _prefs.getBool('$_kSubtitleBgEnabled@$pid'),
        subtitleBottomPadding:
            _prefs.getDouble('$_kSubtitleBottomPadding@$pid'),
      );

  Timer? _pushDebounce;

  Future<void> _updateBlob(ProfilePrefs Function(ProfilePrefs) f) async {
    final pid = _pid();
    if (pid.isEmpty) return;
    final next =
        f(_blob).copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch);
    _cachedBlobPid = pid;
    _cachedBlob = next;
    final json = next.toJson();
    await _prefs.setString(_blobKey(pid), json);
    await _prefs.setBool(_dirtyKey(pid), true);
    // Debounced so dragging a slider doesn't spam the RPC; the local value
    // above is already applied and offline-safe regardless.
    _pushDebounce?.cancel();
    _pushDebounce =
        Timer(const Duration(milliseconds: 600), () => _push(pid, json));
  }

  String _scoped(String base) {
    final pid = _pid();
    return pid.isEmpty ? base : '$base@$pid';
  }

  /// Releases the debounce timer and the [overscan] notifier. Wired to
  /// get_it's `dispose:` hook: the startup-error "Riprova" path does
  /// `getIt.reset()` and builds a fresh repo — without this the abandoned
  /// instance's `_pushDebounce` Timer still fires, into a now-dead `_push`
  /// closure.
  void dispose() {
    _pushDebounce?.cancel();
    overscan.dispose();
  }

  /// Which language version a Play picks when nobody chooses one — "it"
  /// (dubbed Italian) or "original" (often with Italian subtitles). Person-
  /// scoped and server-synced (ProfilePrefs "playback" block); "it" until
  /// the profile changes it. See source_preference.dart.
  String getPreferredLanguage() => _blob.preferredLanguage ?? 'it';
  Future<void> setPreferredLanguage(String v) =>
      _updateBlob((b) => b.copyWith(preferredLanguage: v));

  /// «Salta la sigla da solo» and «Prossimo episodio» — person-scoped and
  /// server-synced (ProfilePrefs "autoplay" block); null = factory. The
  /// values are in autoplay_options.dart.
  int? getSkipIntroSec() => _blob.skipIntroSec;
  Future<void> setSkipIntroSec(int? v) =>
      _updateBlob((b) => b.withAutoplay('skipIntroSec', v));
  int? getNextEpisodeSec() => _blob.nextEpisodeSec;
  Future<void> setNextEpisodeSec(int? v) =>
      _updateBlob((b) => b.withAutoplay('nextEpisodeSec', v));

  // Subtitles are per device AND profile, saved on the server in the
  // profile's blob under this device's id (ProfilePrefs.deviceSubtitles):
  // a TV and a phone of the same person want different sizes. Read order:
  // this device's server entry → this device's local per-profile copy (what
  // it had set before, also the offline copy) → the profile-level block
  // (what every device shared until now, so nothing changes on upgrade) →
  // old unscoped key → hardcoded default (playback_screen.dart's originals).
  String get _deviceId {
    try {
      return DeviceSession.readFrom(_prefs)?.deviceId ?? '';
    } catch (_) {
      return '';
    }
  }

  Object? _deviceSub(String key) {
    final id = _deviceId;
    return id.isEmpty ? null : _blob.subtitlesFor(id)[key];
  }

  Future<void> _setDeviceSub(String key, Object value) async {
    final id = _deviceId;
    // Not paired yet (no device id): the local copy above is all there is.
    if (id.isEmpty) return;
    await _updateBlob((b) => b.withDeviceSubtitle(id, key, value));
  }

  double getSubtitleFontSize() =>
      (_deviceSub('fontSize') as num?)?.toDouble() ??
      _prefs.getDouble(_scoped(_kSubtitleFontSize)) ??
      _blob.subtitleFontSize ??
      _prefs.getDouble(_kSubtitleFontSize) ??
      32.0;
  // Whole pixels: the phone/desktop sliders are continuous and handed over
  // values like 24.666…, which went into the synced blob as such (and showed
  // up verbatim on the Vega app).
  Future<void> setSubtitleFontSize(double v) async {
    v = v.roundToDouble();
    await _prefs.setDouble(_scoped(_kSubtitleFontSize), v);
    await _setDeviceSub('fontSize', v);
  }

  Color getSubtitleColor() =>
      Color((_deviceSub('colorArgb') as num?)?.toInt() ??
          _prefs.getInt(_scoped(_kSubtitleColorArgb)) ??
          _blob.subtitleColorArgb ??
          _prefs.getInt(_kSubtitleColorArgb) ??
          Colors.white.toARGB32());
  Future<void> setSubtitleColor(Color c) async {
    await _prefs.setInt(_scoped(_kSubtitleColorArgb), c.toARGB32());
    await _setDeviceSub('colorArgb', c.toARGB32());
  }

  bool getSubtitleBgEnabled() =>
      (_deviceSub('bgEnabled') as bool?) ??
      _prefs.getBool(_scoped(_kSubtitleBgEnabled)) ??
      _blob.subtitleBgEnabled ??
      _prefs.getBool(_kSubtitleBgEnabled) ??
      true;
  Future<void> setSubtitleBgEnabled(bool v) async {
    await _prefs.setBool(_scoped(_kSubtitleBgEnabled), v);
    await _setDeviceSub('bgEnabled', v);
  }

  double getSubtitleBottomPadding() =>
      (_deviceSub('bottomPadding') as num?)?.toDouble() ??
      _prefs.getDouble(_scoped(_kSubtitleBottomPadding)) ??
      _blob.subtitleBottomPadding ??
      _prefs.getDouble(_kSubtitleBottomPadding) ??
      80.0;
  Future<void> setSubtitleBottomPadding(double v) async {
    v = v.roundToDouble();
    await _prefs.setDouble(_scoped(_kSubtitleBottomPadding), v);
    await _setDeviceSub('bottomPadding', v);
  }

  // ── Plugin order/visibility (server-synced, same blob as subtitles) ────
  // MediaRepository is the only caller — it used to keep these local-only
  // (per-device), which meant pairing a new device lost all home-screen
  // customisation. No local per-profile `key@$pid` fallback here (unlike
  // the subtitle getters above): MediaRepository itself owns the one-time
  // migration from its old local-only storage, since it's the one that
  // knows that storage's shape.

  List<String> getPluginOrder() => _blob.pluginOrder;
  Future<void> setPluginOrder(List<String> order) =>
      _updateBlob((b) => b.copyWith(pluginOrder: order));

  PluginPrefs getPluginPrefs() => _blob.pluginPrefs;
  Future<void> setPluginPrefs(PluginPrefs prefs) =>
      _updateBlob((b) => b.copyWith(pluginPrefs: prefs));
}
