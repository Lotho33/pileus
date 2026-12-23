import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What this device can play, sent to mycelium with every request as the
/// `x-client-caps` header ("hdr=1;hevc=1;h=2160", see docs/pileus-contract.md
/// in mycelium). A media-server plugin (Jellyfin) uses it to send the
/// original file only where it can be shown, and a transcode tailored to the
/// device elsewhere — a 4K HDR film on a PC with an ordinary screen came out
/// dull and stuttering.
///
///  - Android (TV, phone): read from the system (MainActivity.kt
///    `getVideoCaps`): HDR10 screen, hardware HEVC Main10 decoder, the
///    screen's height.
///  - Desktop: an ordinary screen, HEVC decoded in software up to 1080p.
///  - Web and anything else: nothing sent — the plugin falls back to its own
///    settings.
class VideoCaps {
  VideoCaps._();

  /// The header value, null when there is nothing to say (yet).
  static String? header;

  static const _channel = MethodChannel('pileus/device');

  /// Fills [header]. Best effort and bounded: a slow or missing answer
  /// leaves it null rather than holding up startup.
  static Future<void> init() async {
    try {
      header = await _read().timeout(const Duration(seconds: 2));
    } catch (_) {
      header = null;
    }
  }

  static Future<String?> _read() async {
    if (kIsWeb) return null;
    if (Platform.isAndroid) {
      final raw =
          await _channel.invokeMapMethod<String, dynamic>('getVideoCaps');
      if (raw == null) return null;
      return format(
        hdr: raw['hdr'] == true,
        hevc: raw['hevc'] == true,
        maxHeight: (raw['maxHeight'] as int?) ?? 0,
        audio: (raw['audio'] as List?)?.cast<String>() ?? const [],
      );
    }
    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      // mpv decodes every common audio codec.
      return format(
          hdr: false,
          hevc: true,
          maxHeight: 1080,
          audio: const ['aac', 'ac3', 'eac3', 'mp3']);
    }
    return null;
  }

  /// "hdr=1;hevc=0;h=2160;a=aac,ac3". What the system didn't give is left out.
  @visibleForTesting
  static String format({
    required bool hdr,
    required bool hevc,
    required int maxHeight,
    List<String> audio = const [],
  }) {
    String b(bool v) => v ? '1' : '0';
    return [
      'hdr=${b(hdr)}',
      'hevc=${b(hevc)}',
      if (maxHeight > 0) 'h=$maxHeight',
      if (audio.isNotEmpty) 'a=${audio.join(',')}',
    ].join(';');
  }
}
