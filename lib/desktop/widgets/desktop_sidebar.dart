// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../core/utils/media_type.dart';
import '../../features/media/plugin_kinds.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart'
    show PluginIcon, pluginKindIcon, pluginKindLabels, pluginLabel;
import 'desktop_nav_rail.dart' show DesktopSection;

/// The menu at the left of the computer app: Video, Musica and Podcast, with
/// the plugins of the one open under it, then the rest. What doesn't fit
/// scrolls; the remote, the settings and the profile stay at the bottom.
/// Folded ([extended] false) it is icons only.
class DesktopSidebar extends StatelessWidget {
  final bool extended;

  /// null: the window is too small for the words, there is nothing to unfold.
  final VoidCallback? onToggleExtended;
  final DesktopSection section;
  final ValueChanged<DesktopSection> onSection;
  final List<PluginInfo> plugins;
  final PluginInfo? active;
  final ValueChanged<MediaKind> onKind;
  final ValueChanged<String> onPlugin;
  final VoidCallback onProfile;

  const DesktopSidebar({
    super.key,
    required this.extended,
    required this.onToggleExtended,
    required this.section,
    required this.onSection,
    required this.plugins,
    required this.active,
    required this.onKind,
    required this.onPlugin,
    required this.onProfile,
  });

  @override
  Widget build(BuildContext context) {
    final home = section == DesktopSection.home;
    final open = active == null ? MediaKind.standard : PluginKinds.of(active!);
    Widget item(IconData icon, String label, DesktopSection s) => _Item(
        icon: Icon(icon),
        label: label,
        extended: extended,
        selected: section == s,
        onTap: () => onSection(s));
    Widget toggle(IconData icon, String tip) => IconButton(
        tooltip: tip,
        iconSize: 18,
        onPressed: onToggleExtended,
        icon: Icon(icon, color: AppTheme.textMid));

    return RepaintBoundary(
      child: SizedBox(
        // Snapped, not tweened: a tween would lay the whole page out again at
        // every frame.
        width: extended ? 216 : 68,
        child: Material(
          color: AppTheme.surface,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: extended ? 12 : 10),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (extended)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 16, 0, 10),
                      child: Row(children: [
                        SvgPicture.asset(
                          'assets/branding/pileus_wordmark.svg',
                          height: 34,
                          colorFilter: const ColorFilter.mode(
                              AppTheme.textHigh, BlendMode.srcIn),
                        ),
                        const Spacer(),
                        toggle(Icons.chevron_left_rounded, 'Comprimi'),
                      ]),
                    )
                  else ...[
                    const SizedBox(height: 18),
                    Center(
                      child: SvgPicture.asset(
                        'assets/branding/pileus_icon.svg',
                        height: 26,
                        colorFilter: const ColorFilter.mode(
                            AppTheme.textHigh, BlendMode.srcIn),
                      ),
                    ),
                    if (onToggleExtended != null)
                      toggle(Icons.chevron_right_rounded, 'Espandi')
                    else
                      const SizedBox(height: 14),
                  ],
                  Expanded(
                    // No scrollbar on the folded one: it would lie on the
                    // icons.
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(scrollbars: extended),
                      child: ListView(padding: EdgeInsets.zero, children: [
                        for (final (kind, label) in pluginKindLabels)
                          ..._kind(kind, label, home && kind == open),
                        const Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: 10, vertical: 12),
                          child: Divider(height: 1, color: AppTheme.border),
                        ),
                        item(Icons.search_rounded, 'Cerca',
                            DesktopSection.search),
                        item(Icons.bookmark_border_rounded, 'La mia lista',
                            DesktopSection.myList),
                        item(Icons.event_outlined, 'Calendario',
                            DesktopSection.calendar),
                        item(Icons.download_rounded, 'Download',
                            DesktopSection.downloads),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 8),
                  item(Icons.settings_remote_outlined, 'Telecomando',
                      DesktopSection.remote),
                  item(Icons.settings_outlined, 'Impostazioni',
                      DesktopSection.settings),
                  _Item(
                      icon: const Icon(Icons.person_outline_rounded),
                      label: 'Profilo',
                      extended: extended,
                      onTap: onProfile),
                  const SizedBox(height: 14),
                ]),
          ),
        ),
      ),
    );
  }

  /// Nothing for a kind the server has no plugins of; the plugins under the
  /// one open, when there is a choice.
  List<Widget> _kind(MediaKind kind, String label, bool open) {
    final of = [
      for (final p in plugins)
        if (PluginKinds.of(p) == kind) p
    ];
    if (of.isEmpty && (kind != MediaKind.standard || plugins.isNotEmpty)) {
      return const [];
    }
    return [
      _Item(
          icon: Icon(pluginKindIcon(kind)),
          label: label,
          extended: extended,
          selected: open,
          onTap: () => onKind(kind)),
      if (open && of.length > 1)
        for (final p in of)
          _Item(
              icon: PluginIcon(
                  pluginId: p.pluginId,
                  size: 18,
                  color:
                      p.pluginId == active?.pluginId ? _lit : AppTheme.textMid),
              label: pluginLabel(p),
              extended: extended,
              child: true,
              selected: p.pluginId == active?.pluginId,
              onTap: () => onPlugin(p.pluginId)),
    ];
  }
}

const _lit = Color(0xFFB3A9FF);

class _Item extends StatelessWidget {
  final Widget icon;
  final String label;
  final bool extended, selected, child;
  final VoidCallback onTap;
  const _Item(
      {required this.icon,
      required this.label,
      required this.extended,
      required this.onTap,
      this.selected = false,
      this.child = false});

  @override
  Widget build(BuildContext context) {
    final color = child && selected
        ? _lit
        : selected
            ? AppTheme.textHigh
            : AppTheme.textMid;
    final glyph = IconTheme(
        data: IconThemeData(size: child ? 18 : 20, color: color),
        child: SizedBox.square(dimension: 20, child: Center(child: icon)));
    final box = Padding(
      padding: EdgeInsets.only(bottom: child ? 2 : 4),
      child: Material(
        // A plugin is told by its colour: the block is the section's.
        color: selected && !child
            ? AppTheme.primaryContainer
            : selected && !extended
                ? Colors.white10
                : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: child ? 36 : 44),
            child: extended
                ? Padding(
                    padding: EdgeInsets.only(left: child ? 24 : 14, right: 8),
                    child: Row(children: [
                      glyph,
                      SizedBox(width: child ? 10 : 14),
                      Expanded(
                        child: Text(label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: color,
                                fontSize: child ? 13.5 : 14.5,
                                fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  )
                : Center(child: glyph),
          ),
        ),
      ),
    );
    final said = Semantics(selected: selected, button: true, child: box);
    return extended ? said : Tooltip(message: label, child: said);
  }
}
