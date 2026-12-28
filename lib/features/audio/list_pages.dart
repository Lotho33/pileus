import 'package:flutter/foundation.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart' show CatalogItem;
import '../media/data/media_repository.dart';

/// What an album, a playlist or a podcast holds, a page at a time: a show of
/// many years comes 150 episodes per answer, and reading only the first left
/// all the older ones out.
class ListPages extends ChangeNotifier {
  ListPages(this.pluginId, this.id);
  final String pluginId;
  final String id;

  /// A plugin that never says "that's all" stops here.
  static const maxPages = 40;

  final List<CatalogItem> items = [];
  final _ids = <String>{};
  int _page = 0;
  bool _more = false;
  bool _failed = false;
  bool _disposed = false;
  Future<void>? _loading;

  /// There are others after [items].
  bool get more => _more;

  /// The last page asked for didn't come: [next] tries again.
  bool get failed => _failed;

  /// The first page; throws when it doesn't come.
  Future<void> first() async {
    final r =
        await getIt<MediaRepository>().browse(pluginId, id, '', cache: true);
    items.clear();
    _ids.clear();
    _page = 1;
    _add(r.items, r.hasMore);
  }

  /// The page after; a call while one is on its way waits for that one.
  Future<void> next() =>
      _loading ??= _next().whenComplete(() => _loading = null);

  Future<void> _next() async {
    if (!_more) return;
    if (_failed) {
      _failed = false;
      _tell();
    }
    try {
      final r =
          await getIt<MediaRepository>().browsePage(pluginId, id, _page + 1);
      _page++;
      _add(r.items, r.hasMore);
    } catch (_) {
      _failed = true;
      _tell();
    }
  }

  /// Everything there is; stops at the first page that doesn't come.
  Future<void> all() async {
    do {
      await next();
    } while (_more && !_failed && !_disposed);
  }

  void _add(List<CatalogItem> page, bool more) {
    final fresh = [
      for (final i in page)
        if (_ids.add(i.id)) i
    ];
    items.addAll(fresh);
    // Nothing new: a plugin that doesn't page gives the same answer again.
    _more = more && fresh.isNotEmpty && _page < maxPages;
    _tell();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
