// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../features/media/my_list.dart';
import '../features/media/plugin_filter.dart';
import '../shared/responsive.dart';
import '../shared/widgets/plugin_filter.dart';
import 'widgets/desktop_card.dart';

/// "La mia lista" pane: every saved title of the profile, whatever the
/// plugin — the home row only shows the active plugin's. The calendar's
/// plugin chips narrow it to one.
class DesktopMyListPane extends StatefulWidget {
  const DesktopMyListPane({super.key});

  @override
  State<DesktopMyListPane> createState() => _DesktopMyListPaneState();
}

class _DesktopMyListPaneState extends State<DesktopMyListPane>
    with MyListPluginFilter {
  @override
  Widget build(BuildContext context) {
    return ResponsiveBuilder(
      builder: (context, bp, _) => ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          final list = MyList.instance;
          final items = filterItems(list.items);
          final choices = filterChoices(list.items);
          // The calendar's unit, so the chips match it.
          final u =
              (MediaQuery.sizeOf(context).height / 1080).clamp(0.45, 0.75);
          final header = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('La mia lista',
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 26,
                      fontWeight: FontWeight.w700)),
              if (showsFilter(choices)) ...[
                const SizedBox(height: 16),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  child: Row(
                    children: pluginFilterChips(
                      u: u,
                      plugin: filterPlugin,
                      choices: choices,
                      name: pluginDir.name,
                      onPlugin: setFilterPlugin,
                    ),
                  ),
                ),
              ],
            ],
          );
          // A load that failed is not a list with nothing in it: the desktop
          // loads it once (desktop_shell.dart's initState), so without a retry
          // here the saved titles stay invisible for the whole session.
          if (items.isEmpty && list.failed) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('La mia lista non caricata.',
                      style: TextStyle(color: AppTheme.textMid)),
                  TextButton.icon(
                    onPressed: () => list.refresh(),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Riprova'),
                  ),
                ],
              ),
            );
          }
          if (items.isEmpty && filterPlugin.isNotEmpty) {
            return Padding(
              padding: EdgeInsets.fromLTRB(bp.gutter, 28, bp.gutter, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  header,
                  Expanded(
                    child: Center(
                      child: Text(emptyFilterText,
                          style: const TextStyle(color: AppTheme.textMid)),
                    ),
                  ),
                ],
              ),
            );
          }
          if (items.isEmpty) {
            return Center(
              child: Text(
                list.supported
                    ? 'Non hai ancora salvato nessun titolo.'
                    : 'Questo server non supporta ancora La mia lista.',
                style: const TextStyle(color: AppTheme.textMid),
              ),
            );
          }
          final capH = captionBoxHeight(context, bp.cardTitleSize);
          final cellH = bp.cardWidth * 1.5 + 8 + capH + 20;
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(bp.gutter, 28, bp.gutter, 16),
                sliver: SliverToBoxAdapter(child: header),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(bp.gutter, 0, bp.gutter, 24),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: bp.cardWidth + 24,
                    mainAxisExtent: cellH,
                    mainAxisSpacing: 20,
                    crossAxisSpacing: 18,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => Center(
                      child: DesktopCard(
                        pluginId: items[i].pluginId,
                        item: MyList.toCatalogItem(items[i]),
                        width: bp.cardWidth,
                        titleSize: bp.cardTitleSize,
                        captionHeight: capH,
                      ),
                    ),
                    childCount: items.length,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
