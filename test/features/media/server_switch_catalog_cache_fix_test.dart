import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show ClientChannel;
import 'package:pileus/core/db/models/device_session.dart';
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/auth_client.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    hide ContinueWatchingItem;
import 'package:pileus/features/auth/data/auth_repository.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Scripted [MediaGrpcClient] answering as server B: anything that comes back
/// titled 'Film del server A' could only have come off disk.
class _ServerBClient implements MediaGrpcClient {
  @override
  Future<CatalogResponse> getCatalog(CatalogRequest request) async =>
      CatalogResponse(items: [
        CatalogItem(
          id: 'b1',
          title: 'Film del server B',
          posterUrl: 'http://10.0.0.7:8096/img/b.jpg',
          logoMeta: LogoMeta(width: 600, height: 200, halo: 'light'),
        ),
      ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// "Cambia server" (AuthRepository.forgetServer) wipes the session, the device
/// pairing and the profiles — but the persisted catalog cache is keyed
/// 'layoutcache:plugin/catalog/page' with no server in it, so its rows
/// survived the switch and were served cache-first (no network call at all
/// inside the 24h TTL) to the *next* server's home.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;

  String row(String endpoint, String title, String posterUrl, int ageSeconds) =>
      jsonEncode({
        'screenEndpoint': endpoint,
        'jsonLayoutStructure': jsonEncode({
          'items': [
            {
              'id': 'a',
              'title': title,
              'poster_url': posterUrl,
              'media_type': 'clip',
            }
          ],
          'has_more': false,
        }),
        'cachedAtTimestamp':
            DateTime.now().millisecondsSinceEpoch ~/ 1000 - ageSeconds,
      });

  tearDown(() async => getIt.reset());

  test('forgetServer drops the leaving server\'s cached catalogs', () async {
    SharedPreferences.setMockInitialValues({
      'layoutcache:jellyfin/trending/1': row(
        'jellyfin/trending/1',
        'Film del server A',
        'http://192.168.1.50:8096/img/a.jpg',
        60,
      ),
      'layoutcache:__plugin_order__:p':
          row('__plugin_order__:p', 'ordine', 'p', 60),
    });
    prefs = await SharedPreferences.getInstance();
    await DeviceSession.writeTo(
        prefs,
        DeviceSession()
          ..deviceId = 'dev-1'
          ..deviceJwt = 'jwt-of-server-A'
          ..isAuthorized = true
          ..grpcHost = '192.168.1.50');

    final interceptor = AuthInterceptor()
      ..setCredentials('jwt-of-server-A', 'p');
    final repo = MediaRepository(prefs, interceptor);
    getIt.registerSingleton<MediaGrpcClient>(_ServerBClient());
    getIt.registerSingleton<MediaRepository>(repo);

    await AuthRepository(
            prefs,
            AuthGrpcClient(ClientChannel('localhost', port: 0), interceptor),
            interceptor)
        .forgetServer();

    // The session really is gone — this is the "Cambia server" path, not a
    // logout that keeps the host.
    expect(DeviceSession.readFrom(prefs), isNull);
    // So is the catalog cache written against the server being left.
    expect(prefs.getKeys(), isNot(contains('layoutcache:jellyfin/trending/1')));
    // The user's own layout preferences are not cache: they stay.
    expect(prefs.getKeys(), contains('layoutcache:__plugin_order__:p'));

    // rebuildGrpcClients re-registers a MediaRepository after a switch; the
    // new server's home must be fetched, not painted from the old host's rows.
    final fresh = MediaRepository(prefs, AuthInterceptor());
    final result = await fresh.getCatalog('jellyfin', 'trending');
    expect(result.fromCache, isFalse);
    expect(result.catalog.items.single.title, 'Film del server B');
    expect(prefs.getString('layoutcache:jellyfin/trending/1'),
        isNot(contains('192.168.1.50')));
  });
}
