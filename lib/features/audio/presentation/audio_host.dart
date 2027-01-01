// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Around the computer app, whose player bar and menu stay where they are
/// while the audio pages change beside them ([open]). Nowhere else: without
/// it the pages are the phone's, each with its own mini player.
class AudioPageHost extends InheritedWidget {
  final void Function(Route<void> page) open;
  const AudioPageHost({super.key, required this.open, required super.child});

  static AudioPageHost? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AudioPageHost>();

  @override
  bool updateShouldNotify(AudioPageHost old) => false;
}

/// A menu over the page: from the bottom on a phone, in the middle of the
/// window on a computer. [scrolls]: it may be taller than half the screen.
Future<void> showAudioSheet(BuildContext context,
        {required WidgetBuilder builder, bool scrolls = true}) =>
    AudioPageHost.of(context) == null
        ? showModalBottomSheet<void>(
            context: context,
            backgroundColor: AppTheme.surface,
            showDragHandle: true,
            isScrollControlled: scrolls,
            builder: builder)
        : showDialog<void>(
            context: context,
            builder: (dialog) => Dialog(
              backgroundColor: AppTheme.surface,
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Builder(builder: builder),
                ),
              ),
            ),
          );
