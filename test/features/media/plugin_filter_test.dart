import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/core/grpc/clients/media_client.dart' show PluginInfo;
import 'package:pileus/features/media/plugin_filter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('PluginDirectory', () {
    final dir = PluginDirectory.from([
      PluginInfo(pluginId: 'zeta', name: 'Zeta'),
      PluginInfo(pluginId: 'alpha', name: 'Alpha'),
      PluginInfo(pluginId: 'mid', name: ''),
    ], {
      'hidden'
    });

    test('choices follow the side menu order, unknown ones last by id', () {
      expect(dir.choices(['alpha', 'x2', 'zeta', 'x1']),
          ['zeta', 'alpha', 'x1', 'x2']);
    });

    test('hidden plugins are neither choices nor shown', () {
      expect(dir.choices(['hidden', 'alpha']), ['alpha']);
      expect(dir.choices(['alpha'], remembered: 'hidden'), ['alpha']);
      expect(dir.shows('hidden'), isFalse);
      expect(dir.shows('alpha'), isTrue);
    });

    test('the remembered plugin stays a choice with nothing of it', () {
      expect(dir.choices(['alpha'], remembered: 'zeta'), ['zeta', 'alpha']);
    });

    test('names from the menu, the id otherwise', () {
      expect(dir.name('alpha'), 'Alpha');
      expect(dir.name('mid'), 'mid');
      expect(dir.name('nope'), 'nope');
    });

    test('unknown directory: hides nothing, sorts by id', () {
      expect(PluginDirectory.empty.choices(['b', 'a']), ['a', 'b']);
      expect(PluginDirectory.empty.shows('b'), isTrue);
    });
  });

  test('MyListFilter is remembered per profile', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await MyListFilter.write(prefs, 'p1', 'alpha');
    expect(MyListFilter.read(prefs, 'p1'), 'alpha');
    expect(MyListFilter.read(prefs, 'p2'), '');
  });
}
