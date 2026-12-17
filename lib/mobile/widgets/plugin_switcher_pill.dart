// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/grpc/clients/media_client.dart' show PluginInfo;
import '../../core/theme/app_theme.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart'
    show pluginLabel, PluginIcon;
import '../../shared/utils/tap_guard.dart';

/// Compact "current plugin" control for the mobile top bar: the active
/// plugin's icon + name, tap opens a bottom sheet to switch. Sits inline in
/// _HomeTopBar's own Row, between the wordmark and the profile button
/// — centered there via the caller's `Expanded(child: Center(…))`,
/// this widget itself carries no outer positioning so it drops cleanly into
/// that Row instead of claiming a second row of its own like the original
/// version below it did.
///
/// Replaces the horizontal `ChoiceChip` row both Home and Cerca used to
/// render independently — reported uncomfortable to hit precisely once
/// there are more than a handful of plugins, and required scrolling to find
/// one that wasn't currently in view. Same
/// `showModalBottomSheet` pattern the profile menu already uses
/// (`_profileSheet` in mobile_home_screen.dart), not a side drawer — this
/// is an occasional action, not primary navigation, and the app has no
/// drawer pattern elsewhere on mobile to match.
///
/// Home-only now: switching plugin is meant to be one shared, atomic choice
/// (`ActivePluginController`) rather than something every screen that reads
/// it can also change — Cerca dropped its own copy of this picker
/// and just reads the active plugin (its search-field hint
/// still names it) without offering to change it.
class PluginSwitcherPill extends StatelessWidget {
  final List<PluginInfo> plugins;
  final PluginInfo? active;
  final ValueChanged<String> onSelect;

  const PluginSwitcherPill({
    super.key,
    required this.plugins,
    required this.active,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    // Nothing to switch between — same gate the old chip row used.
    if (plugins.length <= 1 || active == null) return const SizedBox.shrink();
    final a = active!;
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _openPicker(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PluginIcon(
                  pluginId: a.pluginId, size: 18, color: AppTheme.textHigh),
              const SizedBox(width: 8),
              // Flexible: on a narrow phone the label gives way (ellipsis)
              // instead of overflowing the centred slot in the top bar.
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    pluginLabel(a),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textHigh,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.expand_more_rounded,
                  size: 18, color: AppTheme.textMid),
            ],
          ),
        ),
      ),
    );
  }

  void _openPicker(BuildContext context) {
    if (!TapGuard.acquire()) return; // double tap — see tap_guard.dart
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'PLUGIN',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textLow,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final p in plugins)
                    ListTile(
                      leading: PluginIcon(
                          pluginId: p.pluginId,
                          size: 22,
                          color: AppTheme.textHigh),
                      title: Text(
                        pluginLabel(p),
                        style: const TextStyle(
                          color: AppTheme.textHigh,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: p.pluginId == active?.pluginId
                          ? const Icon(Icons.check_rounded,
                              color: AppTheme.primary)
                          : null,
                      onTap: () {
                        if (!popIfCurrent(ctx)) return;
                        if (p.pluginId != active?.pluginId) {
                          onSelect(p.pluginId);
                        }
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
