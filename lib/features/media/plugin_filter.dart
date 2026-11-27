// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' show MyListItem, PluginInfo;
import 'data/media_repository.dart';
import 'presentation/widgets/plugin_nav.dart' show pluginLabel;

/// What a "one plugin" filter (Calendario, La mia lista) offers, the way the
/// side menu shows the plugins: in the profile's order, without the plugins
/// hidden from it — neither as a choice nor among "Tutti".
class PluginDirectory {
  /// The side menu's order (visible plugins only).
  final List<String> order;
  final Set<String> hidden;
  final Map<String, String> names;
  const PluginDirectory(
      {this.order = const [], this.hidden = const {}, this.names = const {}});

  static const empty = PluginDirectory();

  static PluginDirectory from(List<PluginInfo> listed, Set<String> hidden) =>
      PluginDirectory(
        order: [for (final p in listed) p.pluginId],
        hidden: hidden,
        names: {for (final p in listed) p.pluginId: pluginLabel(p)},
      );

  /// The side menu's plugins and the hidden ones. Unknown (no answer):
  /// [empty], which hides nothing and keeps the ids' order.
  static Future<PluginDirectory> load(MediaRepository repo) async {
    try {
      final listed = await repo.listPlugins();
      var hidden = const <String>{};
      try {
        hidden = (await repo.loadPluginPrefs()).hiddenPlugins.toSet();
      } catch (_) {}
      return from(listed, hidden);
    } catch (_) {
      return empty;
    }
  }

  bool shows(String pluginId) => !hidden.contains(pluginId);

  String name(String pluginId) => names[pluginId] ?? pluginId;

  /// The choices for [present] (the plugins with something to show) and the
  /// [remembered] one (kept even with nothing to show): no hidden plugin, in
  /// the menu's order, the ones the menu doesn't know last by id.
  List<String> choices(Iterable<String> present, {String remembered = ''}) {
    final ids = {...present, if (remembered.isNotEmpty) remembered}
      ..removeWhere(hidden.contains);
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    return ids.toList()
      ..sort((a, b) {
        final ra = rank[a], rb = rank[b];
        if (ra != null && rb != null) return ra.compareTo(rb);
        if (ra != null) return -1;
        if (rb != null) return 1;
        return a.compareTo(b);
      });
  }
}

/// La mia lista's plugin filter, remembered per profile like the
/// calendar's ('' = every plugin).
class MyListFilter {
  static String _key(String profileId) => 'mylist.plugin:$profileId';

  static String read(SharedPreferences prefs, String profileId) =>
      prefs.getString(_key(profileId)) ?? '';

  static Future<void> write(
          SharedPreferences prefs, String profileId, String plugin) =>
      prefs.setString(_key(profileId), plugin);
}

/// La mia lista's plugin filter on a screen (TV, phone, desktop): the
/// remembered choice and the side menu's order/hidden plugins.
mixin MyListPluginFilter<T extends StatefulWidget> on State<T> {
  PluginDirectory pluginDir = PluginDirectory.empty;
  String filterPlugin = ''; // '' = every plugin

  String get _profileId {
    try {
      return getIt<AuthInterceptor>().profileId ?? '';
    } catch (_) {
      return '';
    }
  }

  @override
  void initState() {
    super.initState();
    try {
      filterPlugin = MyListFilter.read(getIt<SharedPreferences>(), _profileId);
    } catch (_) {}
    PluginDirectory.load(getIt<MediaRepository>()).then((d) {
      if (!mounted) return;
      setState(() {
        pluginDir = d;
        // Hidden from the side menu since it was chosen: back to "Tutti".
        if (!d.shows(filterPlugin)) filterPlugin = '';
      });
    });
  }

  void setFilterPlugin(String p) {
    setState(() => filterPlugin = p);
    try {
      MyListFilter.write(getIt<SharedPreferences>(), _profileId, p)
          .catchError((_) {});
    } catch (_) {}
  }

  /// The saved titles of the visible plugins (all, or the chosen one's).
  List<MyListItem> filterItems(List<MyListItem> items) => [
        for (final i in items)
          if (pluginDir.shows(i.pluginId) &&
              (filterPlugin.isEmpty || i.pluginId == filterPlugin))
            i
      ];

  /// The plugins to choose from, in the side menu's order.
  List<String> filterChoices(List<MyListItem> items) =>
      pluginDir.choices(items.map((i) => i.pluginId), remembered: filterPlugin);

  /// Whether to offer the choice at all: more than one plugin, or one
  /// chosen (so it can go back to "Tutti").
  bool showsFilter(List<String> choices) =>
      choices.length > 1 || filterPlugin.isNotEmpty;

  String get emptyFilterText => filterPlugin.isEmpty
      ? 'Non hai ancora salvato nessun titolo.'
      : 'Nessun titolo salvato da ${pluginDir.name(filterPlugin)}.';
}
