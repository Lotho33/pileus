// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'tv_focusable.dart';

/// A filter chip of a TV/desktop header (Calendario, La mia lista): a D-pad
/// stop, tinted when [selected]. [u] is the screen's 1080p unit.
class FilterChipButton extends StatelessWidget {
  final double u;
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDown;
  final VoidCallback? onUp;
  final FocusNode? focusNode;
  final bool autofocus;
  const FilterChipButton({
    super.key,
    required this.u,
    required this.onTap,
    this.label = '',
    this.icon,
    this.selected = false,
    this.onDown,
    this.onUp,
    this.focusNode,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) => TvFocusable(
        focusNode: focusNode,
        autofocus: autofocus,
        onActivate: onTap,
        onDown: onDown,
        onUp: onUp,
        builder: (context, focused) => Container(
          padding: EdgeInsets.symmetric(
              horizontal: (label.isEmpty ? 12 : 22) * u, vertical: 12 * u),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.primary.withValues(alpha: 0.25)
                : Colors.white.withValues(alpha: focused ? 0.14 : 0.06),
            borderRadius: BorderRadius.circular(40 * u),
            border: Border.all(
              // The focus' alone, as in the side menu: on the chosen chip
              // too, it could not be told where the remote was.
              color: focused ? AppTheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null)
              Icon(icon, size: 26 * u, color: AppTheme.textHigh),
            if (icon != null && label.isNotEmpty) SizedBox(width: 10 * u),
            if (label.isNotEmpty)
              Text(label,
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 22 * u,
                      fontWeight: FontWeight.w600)),
          ]),
        ),
      );
}

/// "Tutti" and one chip per plugin of [choices], for a header's chip row.
/// [selectedFocusNode] goes on the chosen one: where ↑ from below lands.
List<Widget> pluginFilterChips({
  required double u,
  required String plugin,
  required List<String> choices,
  required String Function(String pluginId) name,
  required ValueChanged<String> onPlugin,
  VoidCallback? onDown,
  VoidCallback? onUp,
  FocusNode? selectedFocusNode,
}) =>
    [
      FilterChipButton(
        u: u,
        focusNode: plugin.isEmpty ? selectedFocusNode : null,
        label: 'Tutti',
        selected: plugin.isEmpty,
        onTap: () => onPlugin(''),
        onDown: onDown,
        onUp: onUp,
      ),
      for (final p in choices) ...[
        SizedBox(width: 10 * u),
        FilterChipButton(
          u: u,
          focusNode: plugin == p ? selectedFocusNode : null,
          label: name(p),
          selected: plugin == p,
          onTap: () => onPlugin(p),
          onDown: onDown,
          onUp: onUp,
        ),
      ],
    ];

/// The phone's plugin filter: a pill with "Tutti i plugin" or the chosen
/// one, opening the plugins as a bottom sheet (like the app's other phone
/// choices).
class PluginFilterPill extends StatelessWidget {
  final String plugin;
  final List<String> plugins;
  final String Function(String pluginId) name;
  final ValueChanged<String> onPlugin;
  const PluginFilterPill({
    super.key,
    required this.plugin,
    required this.plugins,
    required this.name,
    required this.onPlugin,
  });

  void _pick(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        Widget option(String id, String label) => ListTile(
              title: Text(label,
                  style: TextStyle(
                      color:
                          id == plugin ? AppTheme.textHigh : AppTheme.textMid,
                      fontWeight:
                          id == plugin ? FontWeight.w700 : FontWeight.w400)),
              trailing: id == plugin
                  ? const Icon(Icons.check_rounded, color: AppTheme.primary)
                  : null,
              onTap: () {
                Navigator.of(ctx).pop();
                onPlugin(id);
              },
            );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              option('', 'Tutti i plugin'),
              for (final p in plugins) option(p, name(p)),
            ]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => Material(
        color: AppTheme.surface2,
        shape: const StadiumBorder(side: BorderSide(color: AppTheme.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _pick(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                child: Text(plugin.isEmpty ? 'Tutti i plugin' : name(plugin),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppTheme.textHigh,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.expand_more_rounded,
                  size: 20, color: AppTheme.textMid),
            ]),
          ),
        ),
      );
}
