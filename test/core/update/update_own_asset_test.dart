// Una release può essere solo per alcuni dispositivi (PILEUS_ONLY in
// scripts/release.sh): chi non ci trova il proprio file non la annuncia.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pileus/core/update/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const desktop = [
    'pileus-2.0.2-linux-x64.tar.gz',
    'pileus-2.0.2-linux-x64.flatpak',
    'flatpak-repo.tar.gz',
    'pileus-2.0.2-windows-x64-setup.exe',
    'SHA256SUMS-windows.txt',
  ];
  const android = [
    'pileus-2.0.1-android-arm64-v8a.apk',
    'pileus-2.0.1-android-symbols.tar.gz',
    'pileus-2.0.1-mobile-android-arm64-v8a.apk',
    'pileus-2.0.1-web.tar.gz',
  ];

  Map<String, Object> release(String v, List<String> files) => {
        'tag_name': 'v$v',
        'assets': [
          for (final f in files)
            {'name': f, 'browser_download_url': 'https://github.com/o/r/$f'}
        ],
      };

  Future<UpdateInfo?> check(TargetPlatform platform, String package,
      String version, List<Map<String, Object>> releases) async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/package_info'),
            (_) async => {
                  'appName': 'Pileus',
                  'packageName': package,
                  'version': version,
                  'buildNumber': '1',
                  'buildSignature': '',
                });
    final service = UpdateService(await SharedPreferences.getInstance(),
        client:
            MockClient((_) async => http.Response(jsonEncode(releases), 200)),
        repoSlug: 'o/r');
    debugDefaultTargetPlatformOverride = platform;
    try {
      return await service.check();
    } finally {
      debugDefaultTargetPlatformOverride = null;
      service.dispose();
    }
  }

  const tv = 'com.lotho33.pileus', phone = 'com.lotho33.pileus.mobile';
  final releases = [release('2.0.2', desktop), release('2.0.1', android)];

  // PackageInfo ricorda la prima risposta: un solo test, versione uguale.
  test('2.0.2 solo desktop: la vede il computer, non telefono e TV', () async {
    final onAndroid =
        await check(TargetPlatform.android, tv, '2.0.0', releases);
    expect(onAndroid!.latestVersion, '2.0.1');
    for (final p in [TargetPlatform.linux, TargetPlatform.windows]) {
      final i = await check(p, tv, '2.0.0', releases);
      expect(i!.latestVersion, '2.0.2');
      expect(i.updateAvailable, isTrue);
    }
    expect(
        await check(
            TargetPlatform.android, tv, '2.0.0', [release('2.0.2', desktop)]),
        isNull);
  });

  test('ogni app riconosce il proprio file', () {
    List<String> own(TargetPlatform p, String package) => [
          for (final f in [...desktop, ...android])
            if (isOwnAsset(f, p, package)) f
        ];
    expect(own(TargetPlatform.android, tv),
        ['pileus-2.0.1-android-arm64-v8a.apk']);
    expect(own(TargetPlatform.android, phone),
        ['pileus-2.0.1-mobile-android-arm64-v8a.apk']);
    expect(own(TargetPlatform.windows, tv),
        ['pileus-2.0.2-windows-x64-setup.exe']);
    expect(own(TargetPlatform.linux, tv), hasLength(2));
  });
}
