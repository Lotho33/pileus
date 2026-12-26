// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../core/utils/media_type.dart';
import '../features/audio/presentation/audio_library.dart';
import '../features/media/active_plugin_controller.dart';
import '../features/media/my_list.dart';
import '../features/media/plugin_filter.dart';
import '../features/media/plugin_kinds.dart';
import '../shared/widgets/plugin_filter.dart';
import 'widgets/mobile_poster_card.dart';

/// "La mia lista" tab: every saved title of the profile, whatever the
/// plugin — the home row only shows the active plugin's. The calendar's
/// plugin pill narrows it to one. Music and podcasts have their own part,
/// the library: albums and songs among film posters are neither found nor
/// opened well.
class MobileMyListScreen extends StatefulWidget {
  const MobileMyListScreen({super.key});

  @override
  State<MobileMyListScreen> createState() => _MobileMyListScreenState();
}

class _MobileMyListScreenState extends State<MobileMyListScreen>
    with MyListPluginFilter {
  final ActivePluginController? _home =
      getIt.isRegistered<ActivePluginController>()
          ? getIt<ActivePluginController>()
          : null;
  MediaKind _kind = MediaKind.standard;
  String _audioPlugin = '';

  @override
  void initState() {
    super.initState();
    // Chosen when the list still mixed everything.
    if (PluginKinds.isAudio(filterPlugin)) filterPlugin = '';
    _home?.addListener(_followHome);
    _kind = _homeKind;
  }

  @override
  void dispose() {
    _home?.removeListener(_followHome);
    super.dispose();
  }

  // Listening to music on the home, the list to show is the music one.
  MediaKind get _homeKind => PluginKinds.ofId(_home?.value ?? '');
  void _followHome() {
    if (mounted && _homeKind != _kind) setState(() => _kind = _homeKind);
  }

  List<String> _audioOf(MediaKind kind) => [
        for (final id in pluginDir.order)
          if (PluginKinds.ofId(id) == kind) id
      ];

  Widget _library(MediaKind kind, List<String> plugins, Widget kinds) {
    final id = plugins.contains(_audioPlugin) ? _audioPlugin : plugins.first;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Row(children: [
          const Text('La tua libreria', style: _titleStyle),
          const SizedBox(width: 16),
          if (plugins.length > 1)
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: PluginFilterPill(
                  plugin: id,
                  plugins: plugins,
                  name: pluginDir.name,
                  onPlugin: (p) => setState(() => _audioPlugin = p),
                ),
              ),
            ),
        ]),
      ),
      kinds,
      Expanded(
        child: AudioLibrary(
            key: ValueKey(id),
            pluginId: id,
            podcast: kind == MediaKind.podcast),
      ),
    ]);
  }

  static const _titleStyle = TextStyle(
      color: AppTheme.textHigh, fontSize: 22, fontWeight: FontWeight.w700);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: MyList.instance,
        builder: (context, _) {
          final list = MyList.instance;
          final music = _audioOf(MediaKind.music);
          final podcasts = _audioOf(MediaKind.podcast);
          final kinds = music.isEmpty && podcasts.isEmpty
              ? const SizedBox.shrink()
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                  child: Row(children: [
                    for (final (kind, label, there) in [
                      (MediaKind.standard, 'Video', true),
                      (MediaKind.music, 'Musica', music.isNotEmpty),
                      (MediaKind.podcast, 'Podcast', podcasts.isNotEmpty),
                    ])
                      if (there)
                        AudioChip(
                            label: label,
                            on: _kind == kind,
                            onTap: () => setState(() => _kind = kind)),
                  ]),
                );
          if (_kind == MediaKind.music && music.isNotEmpty) {
            return _library(_kind, music, kinds);
          }
          if (_kind == MediaKind.podcast && podcasts.isNotEmpty) {
            return _library(_kind, podcasts, kinds);
          }
          final videos = [
            for (final i in list.items)
              if (!isAudioMediaType(i.mediaType)) i
          ];
          final items = filterItems(videos);
          final choices = filterChoices(videos)
              .where((p) => !PluginKinds.isAudio(p))
              .toList();
          final title =
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Row(children: [
                const Text('La mia lista', style: _titleStyle),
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
            ),
            kinds,
          ]);
          // A load that failed is not a list with nothing in it: the phone
          // loads it once (MobileHomeScreen's initState), so without a retry
          // here the saved titles stay invisible for the whole session.
          if (items.isEmpty && list.failed) {
            return Column(children: [
              title,
              Expanded(
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('La mia lista non caricata.',
                        style: TextStyle(color: AppTheme.textMid)),
                    TextButton.icon(
                      onPressed: () => list.refresh(),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Riprova'),
                    ),
                  ]),
                ),
              ),
            ]);
          }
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
            return Column(children: [
              title,
              Expanded(
                child: Center(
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
                ),
              ),
            ]);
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
