// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/update/update_prompt.dart';
import 'package:pileus/core/update/update_service.dart';

void main() {
  UpdateInfo info(Map<String, String> assets) => UpdateInfo(
        currentVersion: '1.9.1',
        latestVersion: '1.9.2',
        releaseName: 'v1.9.2',
        releaseNotes: '',
        releaseUrl: 'https://github.com/o/r/releases/tag/v1.9.2',
        isPrerelease: false,
        assets: assets,
      );

  const setup = 'https://github.com/o/r/releases/download/v1.9.2/'
      'pileus-1.9.2-windows-x64-setup.exe';
  final withSetup = info({
    'pileus-1.9.2-windows-x64-portable.zip': 'zip',
    'pileus-1.9.2-windows-x64-setup.exe': setup,
  });

  test('Windows downloads the new installer', () {
    expect(
        updateDownloadUrl(withSetup, platform: TargetPlatform.windows), setup);
  });

  test('elsewhere, or without an installer, the release page', () {
    expect(updateDownloadUrl(withSetup, platform: TargetPlatform.linux),
        withSetup.releaseUrl);
    expect(updateDownloadUrl(info({}), platform: TargetPlatform.windows),
        withSetup.releaseUrl);
  });

  test('compareVersions orders releases', () {
    expect(compareVersions('1.9.2', '1.9.1'), greaterThan(0));
    expect(compareVersions('v1.10.0', '1.9.9'), greaterThan(0));
    expect(compareVersions('1.9.1', '1.9.1'), 0);
  });
}
