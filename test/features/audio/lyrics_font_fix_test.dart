// The words of a song were in the system's font, not the app's (Android TV
// emulator, 12/2026).
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pileus/core/di/injection.dart';
import 'package:pileus/core/grpc/auth_interceptor.dart';
import 'package:pileus/core/grpc/generated/media.pb.dart';
import 'package:pileus/core/theme/app_theme.dart';
import 'package:pileus/features/audio/audio_track.dart';
import 'package:pileus/features/audio/lyrics.dart';
import 'package:pileus/features/audio/presentation/now_playing_screen.dart';
import 'package:pileus/features/media/data/media_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repo extends MediaRepository {
  _Repo(SharedPreferences prefs) : super(prefs, AuthInterceptor());

  @override
  Future<DetailsResponse> getDetails(String pluginId, String mediaId,
          {bool urgent = false, bool fresh = false}) async =>
      DetailsResponse(music: MusicDetails(lyricsUrl: 'https://x/words'));
}

void main() {
  testWidgets('the words have the font of the app', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    addTearDown(getIt.reset);
    getIt.registerSingleton<MediaRepository>(
        _Repo(await SharedPreferences.getInstance()));
    const track = AudioTrack(pluginId: 'p', id: 'words', title: 'Brano');
    // Asked here and kept: the page finds them there.
    final words = await http.runWithClient(
        () => fetchLyrics(track, Duration.zero),
        () => MockClient((_) async => http.Response(
            '[{"duration": 0, "plainLyrics": "Prima riga"}]', 200)));
    expect(words, isNotNull);
    await tester.pumpWidget(
        const MaterialApp(home: Material(child: LyricsView(track: track))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final style = tester
        .widget<RichText>(find.descendant(
            of: find.text('Prima riga'), matching: find.byType(RichText)))
        .text
        .style!;
    expect(style.fontFamily, AppTheme.bodyFont);
    await tester.pumpWidget(const SizedBox());
  });
}
