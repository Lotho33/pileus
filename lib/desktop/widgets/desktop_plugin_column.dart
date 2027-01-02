// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart'
    show PluginIcon, pluginLabel;
import 'desktop_top_bar.dart';

/// Beside the home in the computer app: the plugins of the kind open
/// (DesktopTopBar), when there is a choice. Too many, they scroll.
class DesktopPluginColumn extends StatelessWidget {
  final List<PluginInfo> plugins;
  final String? activePluginId;
  final ValueChanged<String> onPlugin;

  /// false: icons only, in a small window or by choice ([onLabels]).
  final bool labels;

  /// The button that takes the names away, or back. null: no room for them.
  final ValueChanged<bool>? onLabels;

  const DesktopPluginColumn({
    super.key,
    required this.plugins,
    required this.activePluginId,
    required this.onPlugin,
    required this.labels,
    this.onLabels,
  });

  /// Around an icon: what the chosen one's background takes at its left.
  static const _pad = 12.0;

  /// In the window: the icons are under the logo, with or without names.
  static const left = DesktopTopBar.edge - _pad;

  static double width({required bool labels}) => labels ? 220 : 20 + 2 * _pad;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: FocusTraversalGroup(
          child: SizedBox(
            width: width(labels: labels),
            // The ink of the items, straight on the page.
            child: Material(
              type: MaterialType.transparency,
              // No scrollbar on the icons: it would lie over them.
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(scrollbars: labels),
                      child: ListView.builder(
                        padding: const EdgeInsets.only(bottom: 16),
                        itemCount: plugins.length,
                        itemBuilder: (_, i) => _item(plugins[i]),
                      ),
                    ),
                  ),
                  if (onLabels case final onLabels?)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: IconButton(
                        onPressed: () => onLabels(!labels),
                        tooltip: labels ? 'Comprimi' : 'Espandi',
                        iconSize: 20,
                        // Its icon under the plugins' own.
                        constraints: const BoxConstraints.tightFor(
                            width: 20 + 2 * _pad, height: 44),
                        visualDensity: VisualDensity.standard,
                        style: IconButton.styleFrom(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10))),
                        color: AppTheme.textMid,
                        icon: Icon(labels
                            ? Icons.keyboard_double_arrow_left_rounded
                            : Icons.keyboard_double_arrow_right_rounded),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _item(PluginInfo p) {
    final selected = p.pluginId == activePluginId;
    final ink = selected ? AppTheme.textHigh : AppTheme.textMid;
    final icon = SizedBox.square(
        dimension: 20,
        child: Center(
            child: PluginIcon(pluginId: p.pluginId, size: 20, color: ink)));
    final name = pluginLabel(p);
    final item = Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        label: labels ? null : name,
        selected: selected,
        button: true,
        child: Material(
          color: selected ? AppTheme.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onPlugin(p.pluginId),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: !labels
                  ? Center(child: icon)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(_pad, 6, 8, 6),
                      child: Row(spacing: 14, children: [
                        icon,
                        Expanded(
                          child: Text(name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: ink,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ]),
                    ),
            ),
          ),
        ),
      ),
    );
    return labels
        ? item
        : Tooltip(message: name, excludeFromSemantics: true, child: item);
  }
}
