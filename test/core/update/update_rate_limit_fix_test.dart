import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pileus/core/update/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const packageInfoChannel =
      MethodChannel('dev.fluttercommunity.plus/package_info');

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(packageInfoChannel, (call) async {
      if (call.method != 'getAll') return null;
      return <String, Object?>{
        'appName': 'Pileus',
        'packageName': 'com.example.pileus',
        'version': '1.9.1',
        'buildNumber': '1',
        'buildSignature': '',
      };
    });
  });

  const releases = '[{"tag_name":"v1.9.2","name":"v1.9.2","body":"notes",'
      '"html_url":"https://github.com/o/r/releases/tag/v1.9.2",'
      '"draft":false,"prerelease":false,'
      '"published_at":"2026-12-01T00:00:00Z","assets":['
      '{"name":"pileus-1.9.2-android-arm64-v8a.apk",'
      '"browser_download_url":"https://github.com/o/r/a.apk"}]}]';

  Future<SharedPreferences> emptyPrefs() async {
    SharedPreferences.setMockInitialValues({});
    return SharedPreferences.getInstance();
  }

  test('a check whose request throws still records the attempt', () async {
    final prefs = await emptyPrefs();
    final seen = <Uri>[];
    final service = UpdateService(
      prefs,
      client: MockClient((req) async {
        seen.add(req.url);
        throw http.ClientException('no route to host');
      }),
      repoSlug: 'o/r',
    );
    addTearDown(service.dispose);

    expect(await service.check(), isNull);
    expect(prefs.getInt('update.lastCheckUnix'), isNotNull,
        reason: 'the failed attempt must be rate-limited too');
    expect(seen.single.path, '/repos/o/r/releases');

    // Second launch: the window is open, so no request is made again.
    expect(await service.check(), isNull);
    expect(seen.length, 1);
  });

  test('a 200 answer records the attempt and returns the release', () async {
    final prefs = await emptyPrefs();
    final seen = <Uri>[];
    final service = UpdateService(
      prefs,
      client: MockClient((req) async {
        seen.add(req.url);
        return http.Response(releases, 200);
      }),
      repoSlug: 'o/r',
    );
    addTearDown(service.dispose);

    final info = await service.check();
    expect(info?.currentVersion, '1.9.1');
    expect(info?.latestVersion, '1.9.2');
    expect(info?.updateAvailable, isTrue);
    expect(prefs.getInt('update.lastCheckUnix'), isNotNull);
    expect(seen.single.path, '/repos/o/r/releases');
  });

  test('a non-200 answer records the attempt', () async {
    final prefs = await emptyPrefs();
    final service = UpdateService(
      prefs,
      client: MockClient((_) async => http.Response('rate limited', 403)),
      repoSlug: 'o/r',
    );
    addTearDown(service.dispose);

    expect(await service.check(), isNull);
    expect(prefs.getInt('update.lastCheckUnix'), isNotNull);
  });
}
