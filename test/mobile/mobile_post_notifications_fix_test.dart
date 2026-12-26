import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// On Android 13+ (this flavor targets 36) the system silently drops every
/// notification the app posts unless POST_NOTIFICATIONS is declared, so the
/// media session of lib/features/audio/audio_session_handler.dart stays
/// invisible — no lock screen, no controls, no headset actions — while the
/// foreground service keeps playing. audio_service ships an empty manifest, so
/// nothing merges the permission in for us.
void main() {
  final manifest = File('android/app/src/mobile/AndroidManifest.xml');

  test('the mobile manifest declares POST_NOTIFICATIONS', () {
    expect(manifest.existsSync(), isTrue, reason: 'manifest moved or renamed');
    expect(
      manifest.readAsStringSync(),
      contains('android.permission.POST_NOTIFICATIONS'),
      reason: 'Android 13+ would show no media notification at all',
    );
  });

  test('the declaration survives the manifest merger', () {
    final line = manifest
        .readAsStringSync()
        .split('\n')
        .where((l) =>
            l.contains('uses-permission') && l.contains('POST_NOTIFICATIONS'))
        .single;
    expect(line, isNot(contains('remove')), reason: 'tools:node removed it');
  });
}
