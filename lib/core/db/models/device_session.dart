import '../../config/server_config.dart';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Plain data holder for the single cached device/session row — replaces the
/// old Isar `@collection` class. This app only ever keeps one row (there is
/// no per-key lookup here, unlike LayoutCache), so it's stored whole under
/// one SharedPreferences key rather than being split into scalar prefs.
class DeviceSession {
  DeviceSession();

  String deviceId = '';
  String deviceJwt = '';
  int expiresAtTimestamp = 0;
  bool isAuthorized = false;
  String? lastActiveProfileId;
  String? grpcHost;
  String? vpnHost;

  // The server's actual gRPC port, as reported by /pileus/info or the UDP
  // discovery reply's `grpc_port` field (before this, mycelium
  // always reported a fixed 50051 there regardless of what it actually
  // listened on). Null means either the field was missing from the reply
  // (an older server) or discovery hasn't round-tripped yet — callers fall
  // back to ServerPorts.grpc in that case, same as before this field
  // existed.
  int? grpcPort;

  // SHA-256 (hex) of the gRPC server's self-signed TLS cert, pinned on
  // first contact (TOFU) from /pileus/info's grpc_tls_fingerprint — see
  // server_discovery_screen.dart's _saveHost and grpc_channel_io.dart. Null
  // means either TLS is off on the server or no info round-trip has
  // happened yet (e.g. resolveGrpcHost's plain TCP probe never fetches
  // /pileus/info), in which case the channel falls back to insecure.
  //
  // Never set in remote mode (see [remote]) — a remote mycelium has a real
  // CA-issued certificate, validated the standard way, not pinned.
  String? tlsFingerprint;

  // Which server the pairing below belongs to: the fingerprint it announces
  // in /pileus/info, kept in remote mode too (where [tlsFingerprint] is null
  // because nothing is pinned). Only compared, never used to connect. Null on
  // rows saved before it existed: [tlsFingerprint] stands in for it.
  String? serverIdentity;

  // Remote server mode — see server_address.dart's own doc for
  // the full LAN-vs-remote picture. True when [grpcHost] was resolved from
  // a manual address that parseServerAddressInput() classified as remote
  // (an explicit http(s):// URL, a domain name, or a public IP) rather
  // than a private-range LAN IP. Persisted so a cold start reconnects in
  // the right mode without re-asking the discovery screen.
  bool remote = false;

  // Only meaningful when [remote]: the single port both the REST API and
  // the native gRPC channel connect to (the explicit ":port" from the
  // typed address, or 443 — see ParsedServerAddress.remoteHttpPort). LAN
  // mode keeps using [grpcPort] and the fixed ServerPorts.http instead.
  int? remotePort;

  // LAN mode only: the HTTP port typed as "ip:port" in the manual address
  // (REST, /img, /pileus/info and the x-http-host mycelium builds its URLs
  // from). Null = the fixed ServerPorts.http (8000) — every auto-discovered
  // server and every session saved before this existed.
  int? httpPort;

  int get lanHttpPort =>
      (httpPort != null && httpPort! > 0) ? httpPort! : ServerPorts.http;

  factory DeviceSession.fromJson(Map<String, dynamic> json) => DeviceSession()
    ..deviceId = json['deviceId'] as String? ?? ''
    ..deviceJwt = json['deviceJwt'] as String? ?? ''
    ..expiresAtTimestamp = json['expiresAtTimestamp'] as int? ?? 0
    ..isAuthorized = json['isAuthorized'] as bool? ?? false
    ..lastActiveProfileId = json['lastActiveProfileId'] as String?
    ..grpcHost = json['grpcHost'] as String?
    ..vpnHost = json['vpnHost'] as String?
    ..tlsFingerprint = json['tlsFingerprint'] as String?
    ..serverIdentity = json['serverIdentity'] as String?
    ..grpcPort = (json['grpcPort'] as num?)?.toInt()
    ..remote = json['remote'] as bool? ?? false
    ..remotePort = (json['remotePort'] as num?)?.toInt()
    ..httpPort = (json['httpPort'] as num?)?.toInt();

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'deviceJwt': deviceJwt,
        'expiresAtTimestamp': expiresAtTimestamp,
        'isAuthorized': isAuthorized,
        'lastActiveProfileId': lastActiveProfileId,
        'grpcHost': grpcHost,
        'vpnHost': vpnHost,
        'tlsFingerprint': tlsFingerprint,
        'serverIdentity': serverIdentity,
        'grpcPort': grpcPort,
        'remote': remote,
        'remotePort': remotePort,
        'httpPort': httpPort,
      };

  static const _prefsKey = 'device_session';

  /// Reads the single cached session row from SharedPreferences (was Isar's
  /// `deviceSessions.where().findFirst()` — this app never keeps more than
  /// one). Shared by AuthRepository, host_resolver.dart, injection.dart and
  /// ServerDiscoveryScreen so the JSON shape and key live in exactly one
  /// place instead of being duplicated at every call site.
  static DeviceSession? readFrom(SharedPreferences prefs) {
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return null;
    try {
      return DeviceSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> writeTo(SharedPreferences prefs, DeviceSession session) =>
      prefs.setString(_prefsKey, jsonEncode(session.toJson()));

  static Future<void> clear(SharedPreferences prefs) => prefs.remove(_prefsKey);
}
