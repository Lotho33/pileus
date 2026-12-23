// TV "Download" page — same SettingsHeader + vertical row list idiom as
// tv_download_options_screen.dart. Every row opens a small action dialog on
// Select (Guarda / Annulla / Elimina / Chiudi, whichever apply) rather than
// acting immediately — a D-pad remote has no reliable long-press, unlike
// touch, so this is the one interaction path for every action instead of
// splitting "tap = play" from "long-press = manage" the way the mobile CW
// card does.
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/di/injection.dart';
import '../../../core/grpc/clients/media_client.dart' show DownloadInfo;
import '../../../core/grpc/grpc_errors.dart' show grpcMessage;
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/back_dispatch.dart';
import '../../../shared/widgets/ambient_glow_background.dart';
import '../../../shared/widgets/pileus_spinner.dart';
import '../../../shared/widgets/settings/dialog_action_button.dart';
import '../../../shared/widgets/settings/settings_header.dart';
import '../../../shared/widgets/settings/settings_nav_row.dart';
import '../../../shared/widgets/tv_focusable.dart';
import '../../media/data/media_repository.dart';
import '../bloc/downloads_list_cubit.dart';
import '../bloc/downloads_list_state.dart';
import '../data/downloads_local_index.dart';
import '../download_format.dart';
import '../download_groups.dart';
import '../download_playback.dart';

class TvDownloadsScreen extends StatelessWidget {
  const TvDownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => DownloadsListCubit(
        getIt<MediaRepository>(),
        localIndex: DownloadsLocalIndex(getIt<SharedPreferences>()),
      )..start(),
      child: const _View(),
    );
  }
}

class _View extends StatefulWidget {
  const _View();

  @override
  State<_View> createState() => _ViewState();
}

class _ViewState extends State<_View> {
  final _backFn = FocusNode();
  final _nodes = <String, FocusNode>{};
  // The series whose downloaded episodes are shown (null = the list of
  // series and movies). Back closes it before leaving the page.
  DownloadGroup? _open;

  void _openGroup(DownloadGroup g) {
    setState(() => _open = g);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodeFor('ep_0').requestFocus();
    });
  }

  void _back() {
    final g = _open;
    if (g == null) {
      context.pop();
      return;
    }
    setState(() => _open = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodeFor('g_${g.key}').requestFocus();
    });
  }

  /// The poll can drop the series that is open — its last episode deleted
  /// here or on another device — and [_open] is only cleared by the user.
  /// Left as it is, the header keeps naming a series that is no longer on
  /// screen (next to "Nessun download") and the next Back press is spent
  /// re-closing a group that does not exist instead of leaving the page.
  void _dropGoneGroup(DownloadsListState state) {
    final open = _open;
    if (open == null || state is! DownloadsListLoaded) return;
    if (groupDownloads(state.downloads).any((g) => g.key == open.key)) return;
    setState(() => _open = null);
  }

  FocusNode _nodeFor(String key) => _nodes.putIfAbsent(key, () => FocusNode());

  @override
  void dispose() {
    _backFn.dispose();
    for (final n in _nodes.values.toSet()) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () {
        if (consumeBackEvent()) _back();
      },
      builder: (context, _) => Scaffold(
        backgroundColor: AppTheme.bg,
        body: AmbientGlowBackground(
          child: SafeArea(
            child: Column(
              children: [
                SettingsHeader(
                  title: _open?.title ?? 'Download',
                  focusNode: _backFn,
                  autofocus: true,
                  onBack: _back,
                  onFocusDown: () => _nodeFor(_open == null
                          ? 'row_0'
                          : 'ep_0')
                      .requestFocus(),
                ),
                Expanded(
                  child: BlocConsumer<DownloadsListCubit, DownloadsListState>(
                    listener: (_, state) => _dropGoneGroup(state),
                    builder: (context, state) => switch (state) {
                      DownloadsListLoading() =>
                        const Center(child: PileusSpinner(size: 48)),
                      DownloadsListInactive() => const _Message(
                          icon: Icons.cloud_off_rounded,
                          title: 'Download non attivi',
                          message:
                              'Il server non ha questa funzione attiva al momento.'),
                      DownloadsListError(:final message) => _Message(
                          icon: Icons.error_outline_rounded,
                          title: 'Impossibile caricare i download',
                          message: message),
                      DownloadsListLoaded(:final downloads) =>
                        downloads.isEmpty
                            ? const _Message(
                                icon: Icons.download_done_rounded,
                                title: 'Nessun download',
                                message:
                                    'I contenuti scaricati sul server compariranno qui.')
                            : _list(context, groupDownloads(downloads)),
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The series/movies, or — with a series open — its episodes by season.
  Widget _list(BuildContext context, List<DownloadGroup> groups) {
    final open = _open == null
        ? null
        : groups.where((g) => g.key == _open!.key).firstOrNull;
    final pad = EdgeInsets.symmetric(
        horizontal: AppScale.screenHPad(context),
        vertical: AppScale.space(context, 8));
    if (open != null) {
      final eps = open.items;
      return ListView.builder(
        padding: pad,
        itemCount: eps.length,
        itemBuilder: (context, i) => _DownloadRow(
          info: eps[i],
          label: episodeRowLabel(eps[i]),
          focusNode: _nodeFor('ep_$i'),
          onFocusUp: () => (i == 0 ? _backFn : _nodeFor('ep_${i - 1}'))
              .requestFocus(),
          onFocusDown: i < eps.length - 1
              ? () => _nodeFor('ep_${i + 1}').requestFocus()
              : null,
        ),
      );
    }
    return ListView.builder(
      padding: pad,
      itemCount: groups.length,
      itemBuilder: (context, i) {
        final g = groups[i];
        final up = i == 0 ? _backFn : _nodeFor('row_${i - 1}');
        final down = i < groups.length - 1 ? _nodeFor('row_${i + 1}') : null;
        // Same node under two names: row_i for up/down, g_key to land back
        // on it after closing the series.
        final node = _nodes.putIfAbsent('row_$i', () => FocusNode());
        _nodes['g_${g.key}'] = node;
        if (!g.isSeries) {
          return _DownloadRow(
            info: g.items.first,
            focusNode: node,
            onFocusUp: () => up.requestFocus(),
            onFocusDown: down == null ? null : () => down.requestFocus(),
          );
        }
        final sub = [
          '${g.items.length} ${g.items.length == 1 ? 'episodio' : 'episodi'}',
          if (g.totalBytes > 0) formatBytes(g.totalBytes),
          if (g.anyInProgress) 'in preparazione',
        ].join(' · ');
        return SettingsNavRow(
          icon: Icons.video_library_rounded,
          label: g.title,
          subtitle: sub,
          focusNode: node,
          onFocusUp: () => up.requestFocus(),
          onFocusDown: down == null ? null : () => down.requestFocus(),
          onTap: () => _openGroup(g),
        );
      },
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  const _Message(
      {required this.icon, required this.title, required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(AppScale.space(context, 32)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: AppScale.iconL(context), color: AppTheme.textMid),
            const SizedBox(height: 12),
            Text(title,
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: AppScale.title(context),
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(message,
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: AppTheme.textMid,
                    fontSize: AppScale.label(context))),
          ],
        ),
      ),
    );
  }
}

class _DownloadRow extends StatelessWidget {
  final DownloadInfo info;
  final FocusNode focusNode;
  final VoidCallback onFocusUp;
  final VoidCallback? onFocusDown;
  // Inside a series: "S1 · E3 — Titolo".
  final String? label;
  const _DownloadRow({
    required this.info,
    required this.focusNode,
    required this.onFocusUp,
    this.onFocusDown,
    this.label,
  });

  String _fmtTime(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final ready = info.status == 'completed';
    final size = info.fileBytes > 0 ? info.fileBytes : info.estimatedBytes;
    final parts = [
      downloadStatusLabel(info, formatTime: _fmtTime),
      if (size > 0) formatBytes(size.toInt()),
      if (info.shared) sharedIndicatorLabel,
      if (info.upgradePending) upgradePendingLabel(''),
    ];
    return SettingsNavRow(
      icon: ready ? Icons.play_circle_fill_rounded : Icons.download_rounded,
      label: label ??
          (info.seriesTitle.isNotEmpty
              ? '${info.seriesTitle} · ${info.title}'
              : info.title),
      subtitle: parts.join(' · '),
      focusNode: focusNode,
      onFocusUp: onFocusUp,
      onFocusDown: onFocusDown,
      onTap: () => _openActions(context),
    );
  }

  void _openActions(BuildContext context) {
    final cubit = context.read<DownloadsListCubit>();
    final ready = info.status == 'completed';
    final cancellable = info.status == 'queued' ||
        info.status == 'scheduled' ||
        info.status == 'running' ||
        info.status == 'paused';
    showDialog<void>(animationStyle: AppScale.dialogAnimation,
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogCtx) => _ActionDialog(
        title: info.title,
        onWatch: ready
            ? () {
                Navigator.of(dialogCtx).pop();
                _watch(context, info);
              }
            : null,
        onCancel: cancellable
            ? () {
                Navigator.of(dialogCtx).pop();
                _run(context, () => cubit.cancelDownload(info.downloadId),
                    'Impossibile annullare il download');
              }
            : null,
        onDelete: !cancellable
            ? () {
                Navigator.of(dialogCtx).pop();
                _run(context, () => cubit.deleteDownload(info.downloadId),
                    'Impossibile eliminare il download');
              }
            : null,
      ),
    );
  }

  /// Same failure surfacing as the mobile page's `_run`
  /// (downloads_page.dart): these two used to be fire-and-forget, so a
  /// refused cancel/delete was dropped with no trace at all.
  Future<void> _run(BuildContext context, Future<void> Function() action,
      String failure) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (e) {
      messenger
          .showSnackBar(SnackBar(content: Text('$failure: ${grpcMessage(e)}')));
    }
  }

  // Resume point + progressive-format hint: see downloadPlaybackExtra.
  Future<void> _watch(BuildContext context, DownloadInfo info) async {
    final extra = await downloadPlaybackExtra(info);
    if (!context.mounted) return;
    context.push(
      '/player/${info.pluginId}/${Uri.encodeComponent(info.mediaId)}',
      extra: extra,
    );
  }
}

class _ActionDialog extends StatelessWidget {
  final String title;
  final VoidCallback? onWatch;
  final VoidCallback? onCancel;
  final VoidCallback? onDelete;
  const _ActionDialog({
    required this.title,
    this.onWatch,
    this.onCancel,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    // No explicit FocusNode passed to the buttons below — TvFocusable
    // manages its own internal node when none is given, tied correctly to
    // this dialog's own widget lifecycle (see the same reasoning
    // dialog_controller_dispose_race fixed elsewhere: a node/controller
    // scoped to this build() method, not a State, would leak and could
    // detach mid-transition). Left/Right between the action buttons relies
    // on Flutter's own default focus traversal, same as this app's other
    // DialogActionButton rows (settings_text_dialog.dart's Annulla/Salva).
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => Navigator.of(context).pop(),
      builder: (context, _) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
        actions: [
          if (onWatch != null)
            DialogActionButton(
              label: 'Guarda',
              primary: true,
              autofocus: true,
              onPressed: onWatch,
            ),
          if (onCancel != null)
            DialogActionButton(
              label: 'Annulla download',
              autofocus: onWatch == null,
              onPressed: onCancel,
            ),
          if (onDelete != null)
            DialogActionButton(
              label: 'Elimina',
              autofocus: onWatch == null,
              onPressed: onDelete,
            ),
          DialogActionButton(
            label: 'Chiudi',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}
