// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/error_retry_view.dart';
import '../../../shared/widgets/media_catalog_card.dart';
import '../../../shared/widgets/open_catalog_item.dart';
import '../../../shared/widgets/plugin_filter.dart';
import '../../../shared/widgets/tv_back_button.dart';
import '../../../shared/widgets/tv_focusable.dart';
import '../my_list.dart';
import '../plugin_filter.dart';

/// "La mia lista" on the TV: every saved title of the profile, whatever the
/// plugin — the home row only shows the active plugin's. Reached from the
/// single entry above Impostazioni in the side menu. A row of plugin chips
/// (the calendar's) narrows it to one plugin.
class MyListScreen extends StatefulWidget {
  const MyListScreen({super.key});

  @override
  State<MyListScreen> createState() => _MyListScreenState();
}

class _MyListScreenState extends State<MyListScreen> with MyListPluginFilter {
  static const _columns = 7;

  final _backFn = FocusNode();
  final _chipsFn = FocusNode();
  final _firstCardFn = FocusNode();
  // The «Riprova» of a failed load: handed down to ErrorRetryView so Back's
  // Down reaches it (the view itself must not autofocus over the header).
  final _retryFn = FocusNode();

  @override
  void dispose() {
    _backFn.dispose();
    _chipsFn.dispose();
    _firstCardFn.dispose();
    _retryFn.dispose();
    super.dispose();
  }

  // With nothing in the grid the header is the only stop (the chips, else
  // Back): on opening, and when the last title was removed from its
  // details page. autofocus alone loses to the menu entry still holding
  // focus while the route comes in. Not while a chip has it (a plugin
  // with nothing saved is a fine place to be).
  void _focusHeaderIfEmpty(bool empty, FocusNode node) {
    if (!empty || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final f = FocusManager.instance.primaryFocus;
      if (f == _backFn || f == node) return;
      final onChip =
          f?.context?.findAncestorWidgetOfExactType<FilterChipButton>() != null;
      if (node == _chipsFn && onChip) return;
      node.requestFocus();
    });
  }

  // Activating a chip moves the shared node onto it, which unregisters the
  // node that was focused: Flutter then puts the focus back on the chip
  // focused before it, not on the one just chosen. Take it to the chosen
  // chip once the row has been rebuilt around the shared node.
  void _pickPlugin(String plugin) {
    setFilterPlugin(plugin);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chipsFn.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final hPad = AppScale.catalogHPadRatio(size.width);
    final gap = AppScale.catalogGapRatio(size.width);
    final cardW = (size.width - hPad * 2 - gap * (_columns - 1)) / _columns;
    final cardH = cardW * 3 / 2;
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => context.pop(),
      builder: (context, _) => Scaffold(
        backgroundColor: Colors.black,
        body: ListenableBuilder(
          listenable: MyList.instance,
          builder: (context, _) {
            final all = MyList.instance.items;
            final items = filterItems(all);
            final choices = filterChoices(all);
            final chips = showsFilter(choices);
            // A load that failed is not a list with nothing in it: the TV
            // loads it once (home_view.dart's initState), so without a retry
            // here the saved titles stay invisible for the whole session.
            final failed = items.isEmpty && MyList.instance.failed;
            // Above the grid: the chips when there are, else Back.
            final above = chips ? _chipsFn : _backFn;
            _focusHeaderIfEmpty(items.isEmpty, above);
            // The calendar's unit, so the chips match it.
            final u = (size.height / 1080).clamp(0.45, 0.75);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                      hPad, AppScale.space(context, 40), hPad, 0),
                  child: Row(
                    children: [
                      TvBackButton(
                        focusNode: _backFn,
                        autofocus: items.isEmpty && !chips,
                        onTap: () => context.pop(),
                        onFocusDown: chips
                            ? _chipsFn.requestFocus
                            : failed
                                ? _retryFn.requestFocus
                                : items.isEmpty
                                    ? null
                                    : _firstCardFn.requestFocus,
                      ),
                      SizedBox(width: AppScale.space(context, 16)),
                      Text('La mia lista',
                          style: TextStyle(
                              color: AppTheme.textHigh,
                              fontSize: AppScale.title(context),
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                if (chips)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                        hPad, AppScale.space(context, 20), hPad, 0),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      child: Row(
                        children: pluginFilterChips(
                          u: u,
                          plugin: filterPlugin,
                          choices: choices,
                          name: pluginDir.name,
                          onPlugin: _pickPlugin,
                          selectedFocusNode: _chipsFn,
                          onUp: _backFn.requestFocus,
                          onDown:
                              items.isEmpty ? null : _firstCardFn.requestFocus,
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: failed
                      ? ErrorRetryView(
                          title: 'La mia lista non caricata.',
                          icon: Icons.cloud_off_rounded,
                          onRetry: () => MyList.instance.refresh(),
                          autofocus: false,
                          retryFocusNode: _retryFn,
                        )
                      : items.isEmpty
                      ? Center(
                          child: Text(
                            emptyFilterText,
                            style: TextStyle(
                                color: AppTheme.textMid,
                                fontSize: AppScale.label(context)),
                          ),
                        )
                      : FocusTraversalGroup(
                          child: GridView.builder(
                            // Top padding: a focused card grows and the
                            // scrollable clips hard at its own edge.
                            padding: EdgeInsets.fromLTRB(
                                hPad, cardH * 0.08, hPad, gap),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: _columns,
                              mainAxisSpacing: gap,
                              crossAxisSpacing: gap,
                              mainAxisExtent:
                                  MediaCatalogCard.cellHeight(context, cardH),
                            ),
                            itemCount: items.length,
                            itemBuilder: (context, i) {
                              final it = items[i];
                              return MediaCatalogCard(
                                key: ValueKey('${it.pluginId}|${it.mediaId}'),
                                title: it.title,
                                posterUrl: it.posterUrl,
                                badge: it.badge,
                                width: cardW,
                                height: cardH,
                                focusNode: i == 0 ? _firstCardFn : null,
                                autofocus: i == 0,
                                centerTitle: true,
                                onNavigateUp:
                                    i < _columns ? above.requestFocus : null,
                                onTap: () => openCatalogItem(context,
                                    it.pluginId, MyList.toCatalogItem(it)),
                              );
                            },
                          ),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
