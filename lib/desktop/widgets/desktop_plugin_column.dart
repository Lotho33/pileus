// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart'
    show PluginIcon, pluginLabel;

/// Beside the home in the computer app: the plugins of the kind open
/// (DesktopTopBar), when there is a choice. Too many, they scroll.
class DesktopPluginColumn extends StatelessWidget {
  final List<PluginInfo> plugins;
  final String? activePluginId;
  final ValueChanged<String> onPlugin;

  /// false: icons only, in a small window.
  final bool labels;

  const DesktopPluginColumn({
    super.key,
    required this.plugins,
    required this.activePluginId,
    required this.onPlugin,
    required this.labels,
  });

  static double width({required bool labels}) => labels ? 220 : 64;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: FocusTraversalGroup(
          child: SizedBox(
            width: width(labels: labels),
            child: Material(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (labels)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(26, 18, 12, 10),
                      child: Semantics(
                        header: true,
                        child: const Text('Plugin',
                            style: TextStyle(
                                color: AppTheme.textMid,
                                fontSize: 13,
                                fontWeight: FontWeight.w600)),
                      ),
                    )
                  else
                    const SizedBox(height: 10),
                  Expanded(
                    // No scrollbar on the icons: it would lie over them.
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context)
                          .copyWith(scrollbars: labels),
                      child: ListView.builder(
                        padding: EdgeInsets.fromLTRB(
                            labels ? 12 : 10, 0, labels ? 12 : 10, 8),
                        itemCount: plugins.length,
                        itemBuilder: (_, i) => _item(plugins[i]),
                      ),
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
                      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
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
