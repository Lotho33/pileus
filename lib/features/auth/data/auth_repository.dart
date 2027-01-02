import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:grpc/grpc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/server_config.dart';
import '../../../core/db/models/device_session.dart';
import '../../../core/db/models/local_profile.dart';
import '../../../core/di/injection.dart' show getIt;
import '../../../core/grpc/auth_interceptor.dart';
import '../../../core/grpc/clients/auth_client.dart';
import '../../media/data/media_repository.dart';
import '../../settings/data/settings_repository.dart';

/// `ClientChannel` connects lazily — the HTTP/2 handshake only starts on
/// the *first* RPC. Whichever of authorizeDevice / syncProfiles happens to
/// run first each app launch races that handshake
/// (mDNS resolve included) and can fail with UNAVAILABLE even though the
/// server is fine — a manual retry a moment later always works because the
/// channel is warm by then. One quick, silent retry covers exactly that
/// without masking a real outage (which just fails again immediately).
Future<T> _withColdStartRetry<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on GrpcError catch (e) {
    if (e.code != StatusCode.unavailable) rethrow;
    await Future.delayed(const Duration(milliseconds: 400));
    return call();
  }
}

class AuthRepository {
  final SharedPreferences _prefs;
  final AuthGrpcClient _client;
  final AuthInterceptor _interceptor;

  AuthRepository(this._prefs, this._client, this._interceptor);

  static const String _profilesKey = 'local_profiles';

  Future<List<LocalProfile>> _readProfiles() async {
    final raw = _prefs.getString(_profilesKey);
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => LocalProfile.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// The profiles kept here changed (a new name, a new picture).
  static final profilesSaved = ValueNotifier(0);

  Future<void> _writeProfiles(List<LocalProfile> profiles) async {
    await _prefs.setString(
      _profilesKey,
      jsonEncode(profiles.map((p) => p.toJson()).toList()),
    );
    profilesSaved.value++;
  }

  /// The stored session, read synchronously and without touching the
  /// interceptor — for the splash's "can the home come from disk?" check
  /// (AuthBloc.splashDuration), before AppStartedEvent has run.
  DeviceSession? peekStoredSession() => DeviceSession.readFrom(_prefs);

  Future<DeviceSession?> getStoredSession() async {
    final session = DeviceSession.readFrom(_prefs);
    if (session != null &&
        session.isAuthorized &&
        session.deviceJwt.length > 20) {
      _interceptor.setCredentials(session.deviceJwt, '');
    }
    return session;
  }

  Future<DeviceSession> authorizeDevice(String pin) async {
    // Reuse existing row (preserves grpcHost/tlsFingerprint) or create new.
    final existing = DeviceSession.readFrom(_prefs);
    final session = existing ?? DeviceSession();

    // device_id identifies this *installation* to the server — generated
    // once and reused on every later pairing attempt, never regenerated per
    // call (the previous behavior: a fresh `Uuid().v4()` right here, every
    // single time). mycelium-core treats an unrecognized device_id as a
    // brand new device enrolling, so re-pairing after a lost session (a
    // crash, a session that expired, a wrong PIN retried) used to show up
    // server-side as a string of entirely unrelated devices burning through
    // a single-use/short-lived pairing code each time — no revocation on
    // either side, just a client that forgot who it was. Written to disk
    // *before* the RPC below (not just after a successful response) so it
    // stays stable even if authorizeDevice itself fails or the process dies
    // mid-call.
    if (session.deviceId.isEmpty) {
      session.deviceId = const Uuid().v4();
      await DeviceSession.writeTo(_prefs, session);
    }
    final deviceId = session.deviceId;

    // Deliberately a raw string — despite the proto field's name. The
    // mycelium server checks it against a short-lived pairing code the user
    // generates from the admin dashboard; the wire shape is unchanged, so
    // this field just carries whatever the pairing screen collected
    // verbatim. Do not "fix" this by hashing client-side — that would send a
    // hash where the server expects the raw value and break device pairing.
    final response = await _withColdStartRetry(() => _client.authorizeDevice(
          AuthorizeDeviceRequest(deviceId: deviceId, pinHash: pin),
        ));

    session
      ..deviceJwt = response.deviceJwt
      ..expiresAtTimestamp = response.expiresAt.toInt()
      ..isAuthorized = true;

    await DeviceSession.writeTo(_prefs, session);
    _interceptor.setCredentials(session.deviceJwt, '');
    return session;
  }

  /// Renews the device JWT in place — same device_id, new deviceJwt +
  /// expiresAtTimestamp — before the 30-day expiry lapses. mycelium-core
  /// started wiping every PIN trust/session this device held
  /// the moment its device_id re-pairs (a rotating code is meant for a device
  /// re-authorizing, not for a renewal); Pileus never called this RPC before,
  /// so every device silently hit that wall once a month and every protected
  /// profile asked for its PIN again on the family TV. AuthBloc is the only
  /// caller (see its "Device JWT refresh" section) — decides whether an
  /// UNAUTHENTICATED here (device revoked/deleted) should bounce to pairing;
  /// this method just does the RPC and persists the result, same shape as
  /// [authorizeDevice].
  Future<void> refreshToken() async {
    final response = await _client.refreshToken();
    final session = DeviceSession.readFrom(_prefs);
    if (session == null) return;
    session
      ..deviceJwt = response.deviceJwt
      ..expiresAtTimestamp = response.expiresAt.toInt();
    await DeviceSession.writeTo(_prefs, session);
    _interceptor.setCredentials(session.deviceJwt, '');
  }

  /// Asks the server for its tailnet address (mycelium "Accesso da fuori
  /// casa", GetServerInfo) and keeps it as [DeviceSession.vpnHost], the
  /// candidate resolveGrpcHost already races against the LAN ones: at home
  /// UDP discovery / the saved LAN IP win as before; away from home, with
  /// the Tailscale app on, the tailnet address does. An empty answer means
  /// remote access is off on the server, so a stale address is dropped.
  ///
  /// Best-effort, never throws: an older server (UNIMPLEMENTED), an
  /// unreachable one or any other error leaves the stored value alone. The
  /// web build doesn't call it — it always talks to its own page origin.
  Future<void> syncRemoteHost() async {
    try {
      final info = await _client.getServerInfo();
      final session = DeviceSession.readFrom(_prefs);
      if (session == null) return;
      final host = info.remoteHost.trim();
      final next = host.isEmpty ? null : host;
      if (session.vpnHost == next) return;
      session.vpnHost = next;
      await DeviceSession.writeTo(_prefs, session);
    } catch (_) {
      // Ignored on purpose — see above.
    }
  }

  /// Clears the auth fields (JWT/authorized flag/last active profile),
  /// preserving grpcHost/vpnHost/tlsFingerprint — a session expiring
  /// mid-use (SessionExpiredEvent) is not a "forget this server" event.
  /// Wiping the whole row here used to force a full re-discovery on next
  /// launch and drop the pinned TLS fingerprint, silently downgrading the
  /// gRPC channel to plaintext (see DeviceSession.tlsFingerprint's doc).
  ///
  /// deviceId is deliberately left untouched (this used to clear it too):
  /// it identifies the installation, not this one session, and the next
  /// authorizeDevice() call already reuses whatever's here instead of
  /// minting a new one — see its own doc for why re-churning it on every
  /// logout/re-pair was the actual bug.
  Future<void> logout() async {
    final session = DeviceSession.readFrom(_prefs);
    if (session == null) return;
    session
      ..deviceJwt = ''
      ..expiresAtTimestamp = 0
      ..isAuthorized = false
      ..lastActiveProfileId = null;
    await DeviceSession.writeTo(_prefs, session);
  }

  /// Full wipe of the cached device/session row and local profile list —
  /// used by "Cambia server" in settings. Unlike [logout] (which keeps
  /// grpcHost/tlsFingerprint so a mid-session expiry doesn't force a
  /// re-scan), changing server means the host, its pinned TLS fingerprint,
  /// the device pairing and every profile that belonged to the old server
  /// are all about to be replaced — none of it should carry over.
  Future<void> forgetServer() async {
    await DeviceSession.clear(_prefs);
    await _writeProfiles(const []);
    // The catalog cache is keyed 'layoutcache:<plugin>/<catalog>/<page>' — no
    // server in the key — so every row written against the server being left
    // (its titles, its continue watching, poster URLs pointing at its host)
    // would be served cache-first, with no network call at all, to the next
    // server's home for the whole 24h TTL. Wipe them here too; the profile's
    // plugin order/prefs rows are not cache and survive (clearCatalogCache).
    // getIt lookup (not a ctor dep) — same reason as syncProfilesFromServer's
    // SettingsRepository: rebuildGrpcClients replaces MediaRepository.
    if (getIt.isRegistered<MediaRepository>()) {
      await getIt<MediaRepository>().clearCatalogCache();
    }
    _interceptor.clear();
  }

  /// Best-effort: asks the server to forget this device right away
  /// (mycelium.UnpairSelf) before [forgetServer] wipes the host/JWT/TLS
  /// fingerprint this call needs to reach it — call this first. Never
  /// throws and never allowed to block/prevent changing server: an
  /// unreachable server, an already-expired JWT, or — on the certMismatch
  /// recovery path — a TLS fingerprint that no longer matches (the device is
  /// leaving *because* the server's identity changed) must all just be
  /// swallowed silently, same as a device that was already removed from the
  /// server's list would be.
  Future<void> unpairSelf() async {
    try {
      await _client.unpairSelf();
    } catch (_) {
      // Ignored on purpose — see above.
    }
  }

  Future<List<LocalProfile>> getLocalProfiles() => _readProfiles();

  /// Persists which profile should be auto-selected on the next cold start
  /// (see AuthBloc._onAppStarted) — set on every successful profile pick and
  /// on first-ever profile creation, never cleared except by logout.
  Future<void> setLastActiveProfile(String profileId) async {
    final session = DeviceSession.readFrom(_prefs) ?? DeviceSession();
    session.lastActiveProfileId = profileId;
    await DeviceSession.writeTo(_prefs, session);
  }

  /// Un-sets the remembered default — the next cold start falls back to the
  /// profile picker instead of auto-selecting.
  Future<void> clearLastActiveProfile() async {
    final session = DeviceSession.readFrom(_prefs);
    if (session == null) return;
    session.lastActiveProfileId = null;
    await DeviceSession.writeTo(_prefs, session);
  }

  /// Fetches profiles from the server and overwrites the local cache.
  ///
  /// Deliberately lets a network failure propagate instead of swallowing it
  /// into a silent fallback to the local cache: both call sites
  /// (AuthBloc._onAuthenticateDevice right after first pairing, and
  /// _onCreateProfile right after creating one) already wrap this in a
  /// try/catch that surfaces AuthError — with the fallback, a transient
  /// failure at exactly those moments (no local cache yet, or a
  /// just-created profile not reflected) showed "0 profiles" / the profile
  /// list unchanged with no indication anything went wrong, instead of a
  /// visible error the user could retry from.
  Future<List<LocalProfile>> syncProfilesFromServer() async {
    final resp = await _withColdStartRetry(() => _client.listProfiles());
    final locals = resp.profiles
        .map(
          (p) => LocalProfile()
            ..profileId = p.profileId
            ..profileName = p.name
            ..avatarUrl = p.avatarUrl
            ..pinProtected = p.pinProtected
            ..unlocked = p.unlocked
            ..deviceTrusted = p.deviceTrusted,
        )
        .toList();
    await _writeProfiles(locals);
    // Profiles are server-wide and carry a `preferences_json` blob (subtitle
    // appearance) that must follow the person across devices — hand each
    // one to SettingsRepository so the active profile's values are ready
    // before Preferenze / the player reads them. getIt lookup (not a ctor
    // dep) so a rebuildGrpcClients doesn't leave a stale reference.
    final settings = getIt<SettingsRepository>();
    for (final p in resp.profiles) {
      await settings.cacheProfilePrefsBlob(p.profileId, p.preferencesJson);
    }
    return locals;
  }

  /// Pushes a profile's opaque preferences blob to the server. Called
  /// (debounced) by SettingsRepository when a person-scoped setting changes.
  Future<void> setProfilePreferences(String profileId, String json) =>
      _client.setProfilePreferences(profileId, json);

  Future<ProfileResponse> createProfile({
    required String name,
    required String avatarUrl,
  }) async {
    final response = await _withColdStartRetry(() => _client.createProfile(
          CreateProfileRequest(
            name: name,
            avatarUrl: avatarUrl,
          ),
        ));

    final local = LocalProfile()
      ..profileId = response.profileId
      ..profileName = response.name
      ..avatarUrl = response.avatarUrl
      ..pinProtected = response.pinProtected
      ..unlocked = response.unlocked
      ..deviceTrusted = response.deviceTrusted;

    final profiles = await _readProfiles();
    profiles.add(local);
    await _writeProfiles(profiles);
    return response;
  }

  /// Low-level UpdateProfile call — patches name/avatar locally from the
  /// server's response.
  ///
  /// Sentinel semantics come from the server handler (mycelium-core
  /// internal/pileus/auth_handler.go UpdateProfile): empty name/avatarUrl
  /// means "keep current".
  Future<ProfileResponse> updateProfile({
    required String profileId,
    String name = '',
    String avatarUrl = '',
  }) async {
    final response = await _client.updateProfile(UpdateProfileRequest(
      profileId: profileId,
      name: name,
      avatarUrl: avatarUrl,
    ));
    final profiles = await _readProfiles();
    final idx = profiles.indexWhere((p) => p.profileId == profileId);
    final local = idx >= 0 ? profiles[idx] : LocalProfile();
    local
      ..profileId = response.profileId
      ..profileName = response.name
      ..avatarUrl = response.avatarUrl
      ..pinProtected = response.pinProtected
      ..unlocked = response.unlocked
      ..deviceTrusted = response.deviceTrusted;
    if (idx >= 0) {
      profiles[idx] = local;
    } else {
      profiles.add(local);
    }
    await _writeProfiles(profiles);
    return response;
  }

  Future<ProfileResponse> renameProfile(
      String profileId, String newName) async {
    return updateProfile(profileId: profileId, name: newName);
  }

  Future<ProfileResponse> updateAvatarUrl(
      String profileId, String newUrl) async {
    return updateProfile(profileId: profileId, avatarUrl: newUrl);
  }

  Future<void> deleteProfileRemote(String profileId) async {
    await _client.deleteProfile(DeleteProfileRequest(profileId: profileId));
    final profiles = await _readProfiles();
    profiles.removeWhere((p) => p.profileId == profileId);
    await _writeProfiles(profiles);
    // If the deleted profile was the remembered default, drop it — otherwise
    // the next cold start tries to auto-select a profile that no longer
    // exists (it falls back to the picker, but only after a needless beat).
    final session = DeviceSession.readFrom(_prefs);
    if (session != null && session.lastActiveProfileId == profileId) {
      session.lastActiveProfileId = null;
      await DeviceSession.writeTo(_prefs, session);
    }
  }

  // ─── Profile PIN ───────────────────────────────────────────
  // See proto/auth.proto's "Profile PIN" section for the server-side rules
  // this wraps.

  /// Unlocks [profileId] with [pin] for this device. `rememberDevice: true`
  /// trusts the device persistently; `false` gets a one-off session token
  /// back in the response instead — the caller (the PIN dialog) is
  /// responsible for handing that to
  /// `AuthInterceptor.setProfileSessionToken`, this method only makes the
  /// RPC and updates the local cache. Throws (a [GrpcError]) on a wrong PIN
  /// or a rate-limit lockout — both come with a message written for the
  /// user, shown directly by the caller.
  Future<UnlockProfileResponse> unlockProfile(
    String profileId,
    String pin, {
    required bool rememberDevice,
  }) async {
    final response = await _client.unlockProfile(UnlockProfileRequest(
      profileId: profileId,
      pin: pin,
      rememberDevice: rememberDevice,
    ));
    if (response.ok) {
      final profiles = await _readProfiles();
      final idx = profiles.indexWhere((p) => p.profileId == profileId);
      if (idx >= 0) {
        profiles[idx]
          ..unlocked = true
          ..deviceTrusted = response.deviceTrusted;
        await _writeProfiles(profiles);
      }
    }
    return response;
  }

  /// Ends this device's session(s) on [profileId] — call on exit
  /// profile/switch profile/logout. Best-effort and never throws, same
  /// reasoning as [unpairSelf]: an unreachable server or an already-expired
  /// JWT must not block leaving the profile. [forgetDevice] also drops this
  /// device's persistent trust (profile settings' "Dimentica questo
  /// dispositivo"). Updates the local cache regardless of whether the RPC
  /// actually reached the server, so this device's own picker doesn't show
  /// itself as still unlocked a moment after deliberately locking it.
  Future<void> lockProfile(String profileId,
      {bool forgetDevice = false}) async {
    try {
      await _client.lockProfile(LockProfileRequest(
        profileId: profileId,
        forgetDevice: forgetDevice,
      ));
    } catch (_) {
      // Ignored on purpose — see above.
    }
    final profiles = await _readProfiles();
    final idx = profiles.indexWhere((p) => p.profileId == profileId);
    if (idx >= 0 && profiles[idx].pinProtected) {
      profiles[idx].unlocked = false;
      if (forgetDevice) profiles[idx].deviceTrusted = false;
      await _writeProfiles(profiles);
    }
  }

  /// Profile settings' "Dimentica questo dispositivo": drops this device's
  /// persistent trust (and its session) on [profileId] and, if it was the
  /// remembered default, un-sets that too — a default this device can no
  /// longer enter without the PIN would only bounce every cold start to the
  /// picker with the PIN dialog already open (see AuthBloc._onAppStarted's
  /// lockedDefault), which is exactly what "forget" is meant to stop.
  Future<void> forgetDevice(String profileId) async {
    await lockProfile(profileId, forgetDevice: true);
    if (DeviceSession.readFrom(_prefs)?.lastActiveProfileId == profileId) {
      await clearLastActiveProfile();
    }
  }

  /// Sets ([newPin] non-empty on a profile with none yet), changes
  /// ([currentPin] + [newPin] both non-empty) or removes ([newPin] empty)
  /// a profile's PIN. [currentPin] is required by the server whenever the
  /// profile already has one — a wrong one throws (message shown directly).
  /// A change or removal revokes every device's trust/session for the
  /// profile, including this one, so the cache reflects that immediately:
  /// the caller should offer to unlock again right after.
  Future<SetProfilePinResponse> setProfilePin(
    String profileId, {
    String currentPin = '',
    String newPin = '',
  }) async {
    final response = await _client.setProfilePin(SetProfilePinRequest(
      profileId: profileId,
      currentPin: currentPin,
      newPin: newPin,
    ));
    final profiles = await _readProfiles();
    final idx = profiles.indexWhere((p) => p.profileId == profileId);
    if (idx >= 0) {
      profiles[idx]
        ..pinProtected = response.pinProtected
        ..unlocked = !response.pinProtected
        ..deviceTrusted = false;
      await _writeProfiles(profiles);
    }
    return response;
  }

  /// Saves the gRPC host + TLS fingerprint + gRPC port learned during server
  /// discovery, preserving any existing session row instead of overwriting it
  /// — mirrors the previous Isar find-or-create pattern used by
  /// ServerDiscoveryScreen._saveHost. What the row keeps is only what belongs
  /// to *this installation* (deviceId): pointing it at a different server
  /// drops that server's pairing — see the check below.
  ///
  /// [grpcPort] is whatever the caller parsed out of /pileus/info's
  /// `grpc_port` field (it used to always be 50051 regardless
  /// of what the server actually listened on); null (missing field, older
  /// server) is saved as-is so a stale port from a *previous* discovery
  /// never lingers — [DeviceSession.grpcPort]'s doc covers the ServerPorts.
  /// grpc fallback this leaves callers to apply.
  ///
  /// [remote]/[remotePort] (see server_address.dart): a
  /// mycelium published on the public internet rather than found on the
  /// LAN — always passed explicitly (never defaulted from the existing
  /// row) so switching from one mode to the other on the same device
  /// can't leave a stale flag behind.
  Future<void> saveHostInfo(
    String host,
    String? tlsFingerprint, {
    int? grpcPort,
    bool remote = false,
    int? remotePort,
    int? httpPort,
    String? serverIdentity,
  }) async {
    final session = DeviceSession.readFrom(_prefs) ?? DeviceSession();
    // The host/ports written below ARE the server's address; everything else
    // in the row (device JWT, its expiry, the authorized flag, the remembered
    // profile, the tailnet host) belongs to whichever server issued it, so a
    // *different* server must not inherit them. Discovery writes here
    // directly — it never goes through AuthBloc's ChangeServerEvent/
    // forgetServer — so without this a device already paired to A that ends
    // up typing/falling into B kept A's pairing: the fast path in
    // AuthBloc._onAppStarted saw isAuthorized=true and went straight to /home
    // with A's JWT and A's profile id, skipping the pairing screen entirely.
    // Ports compare by their *effective* value (null means the default one —
    // see DeviceSession.grpcPort/httpPort), so a re-discovery that simply
    // didn't learn a port again isn't mistaken for a server switch.
    //
    // The address alone doesn't tell servers apart: the same one gets a new
    // IP from DHCP, or is reached from outside instead of over the LAN. The
    // fingerprint it announces does, so a match keeps the pairing whatever
    // the address.
    final knownIdentity = session.serverIdentity ?? session.tlsFingerprint;
    final identity = serverIdentity ?? tlsFingerprint;
    final sameIdentity = knownIdentity != null &&
        knownIdentity.isNotEmpty &&
        knownIdentity.toLowerCase() == identity?.toLowerCase();
    final sameAddress = session.grpcHost == host &&
        session.remote == remote &&
        (remote
            ? (session.remotePort ?? ServerPorts.remoteHttps) ==
                (remotePort ?? ServerPorts.remoteHttps)
            : (session.grpcPort ?? ServerPorts.grpc) ==
                    (grpcPort ?? ServerPorts.grpc) &&
                session.lanHttpPort == (httpPort ?? ServerPorts.http));
    final sameServer = sameIdentity || sameAddress;
    if (!sameServer) {
      session
        ..deviceJwt = ''
        ..expiresAtTimestamp = 0
        ..isAuthorized = false
        ..lastActiveProfileId = null
        ..vpnHost = null;
      // The credentials of the running session go with it:
      // rebuildGrpcClients() reuses this same interceptor singleton and only
      // repoints its http host, so leaving it here would keep calling the new
      // server with the old server's JWT until the next launch.
      _interceptor.clear();
    }
    session
      ..grpcHost = host
      ..tlsFingerprint = tlsFingerprint
      ..serverIdentity = identity ?? (sameServer ? knownIdentity : null)
      ..grpcPort = grpcPort
      ..remote = remote
      ..remotePort = remotePort
      ..httpPort = httpPort;
    await DeviceSession.writeTo(_prefs, session);
  }
}
