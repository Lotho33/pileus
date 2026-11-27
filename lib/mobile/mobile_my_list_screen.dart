// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../features/media/my_list.dart';
import '../features/media/plugin_filter.dart';
import '../shared/widgets/plugin_filter.dart';
import 'widgets/mobile_poster_card.dart';

/// "La mia lista" tab: every saved title of the profile, whatever the
/// plugin — the home row only shows the active plugin's. The calendar's
/// plugin pill narrows it to one.
class MobileMyListScreen extends StatefulWidget {
  const MobileMyListScreen({super.key});

  @override
  State<MobileMyListScreen> createState() => _MobileMyListScreenState();
}

class _MobileMyListScreenState extends State<MobileMyListScreen>
    with MyListPluginFilter {
  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          final list = MyList.instance;
          final items = filterItems(list.items);
          final choices = filterChoices(list.items);
          final title = Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(children: [
              const Text('La mia lista',
                  style: TextStyle(
                      color: AppTheme.textHigh,
                      fontSize: 22,
                      fontWeight: FontWeight.w700)),
              const SizedBox(width: 16),
              if (showsFilter(choices))
                Flexible(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: PluginFilterPill(
                      plugin: filterPlugin,
                      plugins: choices,
                      name: pluginDir.name,
                      onPlugin: setFilterPlugin,
                    ),
                  ),
                ),
            ]),
          );
          if (items.isEmpty && filterPlugin.isNotEmpty) {
            return Column(children: [
              title,
              Expanded(
                child: Center(
                  child: Text(emptyFilterText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppTheme.textMid)),
                ),
              ),
            ]);
          }
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  list.supported
                      ? 'Non hai ancora salvato nessun titolo.'
                      : 'Questo server non supporta ancora La mia lista.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.textMid),
                ),
              ),
            );
          }
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: title),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 118,
                    childAspectRatio: 0.48,
                    mainAxisSpacing: 20,
                    crossAxisSpacing: 14,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => MobilePosterCard(
                      pluginId: items[i].pluginId,
                      item: MyList.toCatalogItem(items[i]),
                      width: 118,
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
