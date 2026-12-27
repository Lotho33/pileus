// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/media_type.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart';

/// Video · Musica · Podcast, only those the server has plugins for.
class KindSelector extends StatelessWidget {
  /// Plugin ids by kind; a kind with none isn't shown.
  final Map<MediaKind, List<String>> plugins;
  final MediaKind? active;
  final ValueChanged<MediaKind> onSelect;
  const KindSelector(
      {super.key,
      required this.plugins,
      required this.active,
      required this.onSelect});

  static const _all = [
    (MediaKind.standard, 'Video'),
    (MediaKind.music, 'Musica'),
    (MediaKind.podcast, 'Podcast'),
  ];

  // The plugin's own when it is the only one of its kind (the pill, which
  // shows it otherwise, isn't there); a sign of the kind when there are more,
  // and always for the videos: no kind is left without an icon.
  Widget _icon(MediaKind kind) {
    final color = kind == active ? AppTheme.bg : AppTheme.textHigh;
    final of = plugins[kind] ?? const [];
    if (kind != MediaKind.standard && of.length == 1) {
      return PluginIcon(pluginId: of.first, size: 18, color: color);
    }
    return Icon(
        switch (kind) {
          MediaKind.music => Icons.music_note_rounded,
          MediaKind.podcast => Icons.podcasts_rounded,
          _ => Icons.movie_rounded,
        },
        size: 18,
        color: color);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        // Centred under the pill; shrunk rather than cut on a narrow phone
        // or with large text.
        child: Center(
          heightFactor: 1,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
              for (final (kind, label) in _all)
                if (plugins[kind]?.isNotEmpty ?? false)
                  ChoiceChip(
                    avatar: _icon(kind),
                    label: Text(label),
                    selected: kind == active,
                    showCheckmark: false,
                    onSelected: (_) {
                      if (kind != active) onSelect(kind);
                    },
                    labelStyle: TextStyle(
                        color: kind == active ? AppTheme.bg : AppTheme.textHigh,
                        fontSize: 13,
                        fontWeight: FontWeight.w600),
                    backgroundColor: AppTheme.surface,
                    selectedColor: AppTheme.textHigh,
                    side: BorderSide.none,
                    shape: const StadiumBorder(),
                  ),
            ]),
          ),
        ),
      );
}
