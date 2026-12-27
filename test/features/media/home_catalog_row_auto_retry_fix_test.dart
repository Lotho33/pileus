// Regression: server irraggiungibile all'avvio. La riga catalogo fallisce e
// resta in DiscoveryError per tutta la sessione — nulla la richiama:
// RefreshCatalogEvent (il refresher live e il retry dei loghi) viene
// scartato da _onRefreshCatalog quando lo stato non è DiscoveryLoaded, il
// poll di PluginBloc ricarica solo la lista dei plugin e
// _retryEmptyCatalogs copre solo il caso "tutte le righe vuote". PluginBloc,
// con lo stesso errore e uno livello sopra, invece si ritenta da solo ogni
// 10 s (plugin_cold_start_retry_fix_test.dart): la riga della home no.
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError;
import 'package:pileus/core/di/injection.dart' show getIt;
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/clients/media_client.dart'
    show CatalogItem, CatalogRequest, CatalogResponse, MediaGrpcClient;
import 'package:pileus/features/media/bloc/discovery_bloc.dart';
import 'package:pileus/features/media/bloc/discovery_event.dart';
import 'package:pileus/features/media/bloc/discovery_state.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:pileus/features/settings/data/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «rotto» fallisce a ogni chiamata, «ok» risponde (risposta vuota: nessuna
/// card montata, quindi nessuna immagine di rete in un test).
class _FakeClient implements MediaGrpcClient {
  Object catalog = const GrpcError.unavailable();
  int calls = 0;

  @override
  Future<CatalogResponse> getCatalog(CatalogRequest request) async {
    calls++;
    final c = catalog;
    if (c is CatalogResponse) return c;
    throw c;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeClient client;
  late MediaRepository repo;

  setUp(() async {
    // Prefs vuote: nessuna riga in cache da cui ripartire, cioè il caso
    // «app aperta con il server spento».
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    client = _FakeClient();
    final interceptor = AuthInterceptor()..setCredentials('jwt', 'anna');
    getIt.registerSingleton<MediaGrpcClient>(client);
    getIt.registerSingleton<SettingsRepository>(
        SettingsRepository(prefs, interceptor, (_, __) async {}));
    repo = MediaRepository(prefs, interceptor);
  });

  tearDown(() async => getIt.reset());

  // Il corpo gira in testWidgets per il falso orologio: il timer di retry
  // (10 s, come PluginBloc._offlineRetry) si fa scattare con pump() invece
  // di attendere 10 s reali.
  testWidgets(
      'la riga in errore si ricarica da sola quando il server torna, senza '
      'che nessuno prenda «Riprova»', (tester) async {
    final bloc = DiscoveryBloc(repo);
    addTearDown(bloc.close);

    bloc.add(const LoadCatalogEvent(
        pluginId: 'p0', catalogId: 'rotto', cacheTtlSeconds: 0));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(bloc.state, isA<DiscoveryError>());
    final afterFailure = client.calls;
    expect(afterFailure, 1);

    // NAS rimesso in linea. Nessuno toca la home: il bloc deve ritentare.
    client.catalog = CatalogResponse(
      items: [CatalogItem(id: 'm1', title: 'Uno', posterUrl: 'http://x/1.jpg')],
      hasMore: false,
    );
    await tester.pump(const Duration(seconds: 11));

    expect(client.calls, greaterThan(afterFailure),
        reason: 'nessun retry armato dopo DiscoveryError: la riga resta '
            'bloccata fino a che l\'utente esce dal plugin e ci rientra');
    expect(bloc.state, isA<DiscoveryLoaded>());
  });

  testWidgets('un certificato cambiato non si ritenta', (tester) async {
    final bloc = DiscoveryBloc(repo);
    addTearDown(bloc.close);

    client.catalog =
        StateError('HandshakeException: CERTIFICATE_VERIFY_FAILED');
    bloc.add(const LoadCatalogEvent(
        pluginId: 'p0', catalogId: 'rotto', cacheTtlSeconds: 0));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(bloc.state, isA<DiscoveryError>());
    final afterFailure = client.calls;

    client.catalog = CatalogResponse(
      items: [CatalogItem(id: 'm1', title: 'Uno', posterUrl: 'http://x/1.jpg')],
      hasMore: false,
    );
    await tester.pump(const Duration(seconds: 11));

    // Solo la schermata d'errore può dire cosa fare di un'impronta nuova.
    expect(bloc.state, isA<DiscoveryError>());
    expect(client.calls, afterFailure);
  });
}
