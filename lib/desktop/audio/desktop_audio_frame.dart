// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_theme.dart';
import '../../features/audio/audio_controller.dart';
import '../../features/audio/audio_track.dart';
import '../../features/audio/presentation/audio_host.dart';
import '../../features/audio/presentation/now_playing_screen.dart';
import '../widgets/desktop_top_bar.dart';
import 'desktop_player_bar.dart';

enum AudioPanel { queue, lyrics }

/// What the player bar, the panel beside the page and the shell tell each
/// other.
class DesktopAudioUi extends ChangeNotifier {
  DesktopAudioUi._();
  static final instance = DesktopAudioUi._();

  /// The audio pages (an album, an artist, the library), beside the menu:
  /// DesktopShell's own navigator.
  final pages = GlobalKey<NavigatorState>();

  // The panel as left in each place: by itself the queue is only beside the
  // music, and never over a small window.
  static const _start = {'audio': AudioPanel.queue};
  final _panel = <String, AudioPanel?>{..._start};
  bool _inAudio = false;
  String _place(bool narrow) => narrow
      ? 'narrow'
      : _inAudio
          ? 'audio'
          : 'other';

  AudioPanel? panel({required bool narrow}) => _panel[_place(narrow)];

  void toggle(AudioPanel p, {required bool narrow}) {
    final place = _place(narrow);
    _panel[place] = _panel[place] == p ? null : p;
    notifyListeners();
  }

  /// Nothing more to hear: the bar and the panel go, and come back as at the
  /// start with the next song.
  Future<void> close() async {
    _panel
      ..clear()
      ..addAll(_start);
    notifyListeners();
    // Or what had the focus before the button takes it back, and the space bar
    // presses that.
    FocusManager.instance.primaryFocus?.unfocus();
    await AudioController.instance.stop();
  }

  /// The music or podcast part is the one on screen.
  void setInAudio(bool on) {
    if (on == _inAudio) return;
    _inAudio = on;
    notifyListeners();
  }

  void open(BuildContext context, Route<void> page) {
    final router = GoRouter.of(context);
    // From a film's page, or the calendar: back to the shell first.
    if (router.canPop()) router.go('/home');
    pages.currentState?.push(page);
  }
}

/// How much of the home's width the panel takes: the shell leaves it free under
/// its top bar, which stays whole.
class DesktopPanelInset extends InheritedWidget {
  final double width;
  const DesktopPanelInset(
      {super.key, required this.width, required super.child});

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DesktopPanelInset>()?.width ??
      0;

  @override
  bool updateShouldNotify(DesktopPanelInset old) => width != old.width;
}

/// Around every page of the signed-in app: the player bar below while there is
/// something to hear, the queue or the lyrics at the side. Not in the film
/// player.
class DesktopAudioFrame extends StatefulWidget {
  final String path;
  final Widget child;
  const DesktopAudioFrame({super.key, required this.path, required this.child});

  static const panelWidth = 312.0;

  /// Below this the panel lies over the page instead of beside it.
  static bool narrow(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 1240;

  @override
  State<DesktopAudioFrame> createState() => _DesktopAudioFrameState();
}

class _DesktopAudioFrameState extends State<DesktopAudioFrame> {
  final _ui = DesktopAudioUi.instance;
  final _c = AudioController.instance;

  bool get _film => widget.path.startsWith('/player');

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    super.dispose();
  }

  static bool get _typing {
    final at = FocusManager.instance.primaryFocus?.context;
    return at != null &&
        (at.widget is EditableText ||
            at.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  // Before the focused widget: the space bar would also press the button
  // clicked last.
  KeyEventResult _onKey(KeyEvent e) {
    if (!_c.active || _film) return KeyEventResult.ignored;
    final VoidCallback run;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.space when !_typing:
      case LogicalKeyboardKey.mediaPlayPause:
        run = _c.toggle;
      case LogicalKeyboardKey.mediaTrackNext:
        run = _c.next;
      case LogicalKeyboardKey.mediaTrackPrevious:
        run = _c.previous;
      default:
        return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) run();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final narrow = DesktopAudioFrame.narrow(context);
    return AudioPageHost(
      open: (page) => _ui.open(context, page),
      child: ListenableBuilder(
        listenable: Listenable.merge([_c.nowPlaying, _ui]),
        builder: (context, child) {
          final track = _film ? null : _c.track;
          final which = track == null ? null : _ui.panel(narrow: narrow);
          final panel = which == null
              ? null
              : _Panel(
                  which: which,
                  track: track!,
                  onClose: () => _ui.toggle(which, narrow: narrow));
          final beside =
              panel != null && !narrow ? DesktopAudioFrame.panelWidth : 0.0;
          final home = widget.path == '/home';
          // The page keeps its place in the tree whatever is around it.
          return ColoredBox(
            color: AppTheme.bg,
            child: Column(children: [
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    right: home ? 0 : beside,
                    child: DesktopPanelInset(
                        width: home ? beside : 0, child: child!),
                  ),
                  if (panel != null)
                    Positioned(
                      top: home ? DesktopTopBar.height : 0,
                      right: 0,
                      bottom: 0,
                      child: Material(elevation: narrow ? 16 : 0, child: panel),
                    ),
                ]),
              ),
              if (track != null) const DesktopPlayerBar(),
            ]),
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final AudioPanel which;
  final AudioTrack track;
  final VoidCallback onClose;
  const _Panel(
      {required this.which, required this.track, required this.onClose});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: DesktopAudioFrame.panelWidth,
        child: Material(
          color: AppTheme.surface,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 2),
              child: Row(children: [
                Expanded(
                  child: Text(which == AudioPanel.queue ? 'Coda' : 'Testo',
                      style: const TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 20,
                          fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  onPressed: onClose,
                  tooltip: 'Chiudi il pannello',
                  iconSize: 20,
                  color: AppTheme.textMid,
                  icon: const Icon(Icons.close_rounded),
                ),
              ]),
            ),
            Expanded(
              child: which == AudioPanel.queue
                  ? const QueueList()
                  : LyricsView(
                      key: ValueKey('${track.pluginId}/${track.id}'),
                      track: track,
                      size: 19),
            ),
          ]),
        ),
      );
}

/// A `/details` or `/browse` link to something to hear (a search result, a
/// saved show): its page opens in the shell, beside the menu. [page] null:
/// nothing to open, only to hear ([run]).
class DesktopAudioForward extends StatefulWidget {
  final Widget? page;
  final VoidCallback? run;
  const DesktopAudioForward({super.key, this.page, this.run});

  @override
  State<DesktopAudioForward> createState() => _DesktopAudioForwardState();
}

class _DesktopAudioForwardState extends State<DesktopAudioForward> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.run?.call();
      final page = widget.page;
      final router = GoRouter.of(context);
      if (page != null) {
        DesktopAudioUi.instance
            .open(context, MaterialPageRoute<void>(builder: (_) => page));
      } else {
        router.canPop() ? router.pop() : router.go('/home');
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
