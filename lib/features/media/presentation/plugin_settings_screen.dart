import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../../core/motion.dart';
import '../../../core/di/injection.dart';
import '../../../core/perf_profile.dart' show tvUi;
import '../../../core/grpc/clients/media_client.dart'
    show CatalogDef, PluginInfo, PluginSettingField;
import '../../../core/theme/app_scale.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/utils/back_dispatch.dart';
import '../../../shared/utils/tap_guard.dart' show GuardedBackButton;
import '../../../shared/widgets/ambient_glow_background.dart';
import '../../../shared/widgets/error_retry_view.dart';
import '../../../shared/widgets/pileus_spinner.dart';
import '../../../shared/widgets/settings/settings_header.dart';
import '../../../shared/widgets/settings/settings_nav_row.dart';
import '../../../shared/widgets/settings/settings_section_header.dart';
import '../../../shared/widgets/settings/settings_text_dialog.dart';
import '../../../shared/widgets/settings/settings_toggle_row.dart';
import '../../../shared/widgets/tv_focusable.dart';
import 'widgets/plugin_nav.dart' show PluginStatusIndicator;
import '../bloc/plugin_bloc.dart';
import '../bloc/plugin_event.dart';
import '../data/media_repository.dart';
import '../data/plugin_prefs.dart';

/// Per-plugin, per-profile settings, the same page as pileus-vega's
/// PluginPage: show/hide the whole plugin, reorder / hide its catalogs
/// (carousels), the plugin's own per-profile configuration fields
/// (GetPluginSettings / SavePluginSetting) and "Aggiorna ora"
/// (TriggerRefresh). Styled like the rest of the Settings module
/// (SettingsHeader + AmbientGlowBackground + AppTheme).
class PluginSettingsScreen extends StatelessWidget {
  final String pluginId;
  final String pluginName;

  const PluginSettingsScreen({
    super.key,
    required this.pluginId,
    required this.pluginName,
  });

  @override
  Widget build(BuildContext context) {
    // Shared lazy singleton — value, not create, so popping this screen
    // doesn't close HomeScreen's copy.
    return BlocProvider.value(
      value: getIt<PluginBloc>(),
      child: _PluginSettingsBody(pluginId: pluginId, pluginName: pluginName),
    );
  }
}

class _PluginSettingsBody extends StatefulWidget {
  final String pluginId;
  final String pluginName;

  const _PluginSettingsBody({required this.pluginId, required this.pluginName});

  @override
  State<_PluginSettingsBody> createState() => _PluginSettingsBodyState();
}

class _PluginSettingsBodyState extends State<_PluginSettingsBody> {
  static const _grabbedColor = Color(0xFF34D399);

  final _repo = getIt<MediaRepository>();
  final _backFn = FocusNode();
  final _visibilityFn = FocusNode();
  final _catListFn = FocusNode();
  final _refreshFn = FocusNode();
  final List<FocusNode> _fieldFns = [];

  // The plugin's own per-profile configuration (null while loading).
  List<PluginSettingField>? _fields;
  // True only once the configuration actually arrived. Without it an empty
  // [_fields] would mean "not loaded" as well as "this plugin has no
  // settings", and the page would tell the user the latter after a failed
  // GetPluginSettings() — the very thing the user came here to type into.
  bool _fieldsFailed = false;
  String _note = '';

  bool _loading = true;
  // True only once the catalog list actually arrived. Without it an empty
  // [_rows] would mean "not loaded" as well as "this plugin has no
  // carousels", and the page would tell the user the latter after a failed
  // listAllPlugins(). Also guards the save: writing an empty
  // PluginCatalogPrefs would delete the saved order/hidden ids.
  bool _catalogsLoaded = false;
  // Was fetched in _load() and immediately discarded — this screen already
  // had reachable/statusLabel/statusDetail available and simply never
  // rendered them, unlike the home side-nav (plugin_nav.dart). See
  // PluginStatusIndicator in _content() below.
  PluginInfo? _plugin;
  bool _pluginVisible = true;
  List<_CatRow> _rows = [];
  final List<GlobalKey> _rowKeys = [];
  int _focusIdx = 0;
  bool _grabbed = false;
  // Coalesces a burst of moves (held D-pad while grabbed) into one write
  // instead of one per position stepped through.
  Timer? _persistDebounce;
  // The home only needs to be told to rebuild once, when we leave — doing it
  // per debounced edit fired a full listPlugins() gRPC round-trip and a
  // whole-home carousel rebuild while this (covering) screen was still open.
  bool _homeRefreshPending = false;

  @override
  void initState() {
    super.initState();
    // Focus the visibility toggle right away — it renders immediately,
    // before _load() resolves the catalog list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _visibilityFn.requestFocus();
    });
    _load();
    _loadFields();
  }

  // Empty profile id = the profile in the JWT (the active one).
  Future<void> _loadFields() async {
    List<PluginSettingField> fields;
    try {
      fields = await _repo.getPluginSettings(widget.pluginId, '');
    } catch (_) {
      // An empty list here would read as "this plugin has no settings".
      if (mounted) setState(() => _fieldsFailed = true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _fields = fields;
      _fieldsFailed = false;
      while (_fieldFns.length < fields.length) {
        _fieldFns.add(FocusNode());
      }
    });
  }

  static String _fieldValue(PluginSettingField f) {
    if (f.type == 'password') return f.isSet ? '••••••' : 'Non impostato';
    if (f.type == 'bool') return f.currentValue == 'true' ? 'Sì' : 'No';
    return f.currentValue.isNotEmpty ? f.currentValue : 'Non impostato';
  }

  Future<void> _saveField(PluginSettingField f, String value) async {
    setState(() => _note = '');
    bool ok;
    try {
      ok = await _repo.savePluginSetting(widget.pluginId, '', f.id, value);
    } catch (_) {
      ok = false;
    }
    // ok=false is a refusal that comes back without a gRPC error (locked
    // profile, key the plugin won't accept, quota): without this the page
    // would look unchanged and the user would believe the value was saved.
    if (!ok && mounted) setState(() => _note = 'Salvataggio non riuscito.');
    await _loadFields();
  }

  Future<void> _editField(PluginSettingField f) async {
    if (f.type == 'bool') {
      await _saveField(f, f.currentValue == 'true' ? 'false' : 'true');
      return;
    }
    final secret = f.type == 'password';
    final v = await showSettingsTextInputDialog(
      context,
      title: f.label.isNotEmpty ? f.label : f.id,
      initialValue: secret ? '' : f.currentValue,
      message: secret && f.isSet
          ? 'Lascia vuoto per cancellare il valore salvato.'
          : null,
      obscureText: secret,
      allowEmpty: true,
    );
    if (v == null || !mounted) return;
    await _saveField(f, v);
  }

  Future<void> _refreshNow() async {
    setState(() => _note = '');
    String note;
    try {
      final r = await _repo.triggerRefresh(widget.pluginId);
      note = r.message.isNotEmpty
          ? r.message
          : (r.ok ? 'Aggiornamento avviato.' : 'Aggiornamento già in corso.');
    } catch (_) {
      note = 'Impossibile raggiungere il server.';
    }
    if (mounted) setState(() => _note = note);
  }

  /// First row below the carousels: the first field, else "Aggiorna ora".
  void _focusBelowCatalogs() {
    final n = _fields?.length ?? 0;
    (n > 0 ? _fieldFns[0] : _refreshFn).requestFocus();
  }

  /// Last row above the configuration section.
  void _focusAboveConfig() {
    if (_pluginVisible && _rows.isNotEmpty) {
      _catListFn.requestFocus();
    } else {
      _visibilityFn.requestFocus();
    }
  }

  @override
  void dispose() {
    // Flush a pending write so a change made right before leaving isn't lost.
    if (_persistDebounce?.isActive ?? false) {
      _persistDebounce!.cancel();
      _persistNow();
    }
    // Single home refresh on the way out (see _homeRefreshPending).
    if (_homeRefreshPending) {
      getIt<PluginBloc>().add(const RefreshPluginsEvent(force: true));
    }
    _backFn.dispose();
    _visibilityFn.dispose();
    _catListFn.dispose();
    _refreshFn.dispose();
    for (final f in _fieldFns) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    // The visibility flag lives in the prefs, not in the plugin list: read it
    // on its own, so a failed listAllPlugins() can't leave the `true` default
    // on screen for a plugin that is hidden — its toggle would then save
    // hidden:true, the opposite of what the user asked for.
    PluginPrefs? prefs;
    try {
      prefs = await _repo.loadPluginPrefs();
    } catch (_) {
      prefs = null;
    }
    final hidden = prefs?.isPluginHidden(widget.pluginId) ?? false;
    if (prefs != null && mounted) {
      setState(() => _pluginVisible = !hidden);
    }

    try {
      final all = await _repo.listAllPlugins();
      final info = all.where((p) => p.pluginId == widget.pluginId).firstOrNull;
      final catalogs = info?.catalogs.toList() ?? const <CatalogDef>[];
      final cp =
          prefs?.catalogPrefs(widget.pluginId) ?? const PluginCatalogPrefs();

      final byId = {for (final c in catalogs) c.id: c};
      final ordered = <CatalogDef>[];
      final seen = <String>{};
      for (final id in cp.order) {
        final c = byId[id];
        if (c != null && seen.add(id)) ordered.add(c);
      }
      for (final c in catalogs) {
        if (seen.add(c.id)) ordered.add(c);
      }

      if (!mounted) return;
      setState(() {
        _plugin = info;
        _catalogsLoaded = true;
        _rows = [
          for (final c in ordered)
            _CatRow(
              id: c.id,
              name: c.name.isNotEmpty ? c.name : c.id,
              visible: !cp.isHidden(c.id),
            ),
        ];
        _rowKeys
          ..clear()
          ..addAll(List.generate(_rows.length, (_) => GlobalKey()));
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _visibilityFn.requestFocus();
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _visibilityFn.requestFocus();
        });
      }
    }
  }

  void _reloadCatalogs() {
    setState(() {
      _loading = true;
      _catalogsLoaded = false;
    });
    _load();
  }

  void _reloadFields() {
    setState(() => _fieldsFailed = false);
    _loadFields();
  }

  /// Stands in for the configuration list when GetPluginSettings failed: an
  /// empty list here means "not loaded", never "this plugin has none".
  Widget _fieldsLoadFailed() => ErrorRetryView(
        // Same as [_catalogsLoadFailed]: this screen drives focus itself, so
        // the retry button must not steal it.
        autofocus: false,
        title: 'Impostazioni non caricate',
        message: 'Le impostazioni di questo plugin non sono arrivate (il '
            'server non ha risposto): non significa che il plugin non ne '
            'ha. Riprova prima di modificarle.',
        onRetry: _reloadFields,
      );

  /// Stands in for the carousel list when [listAllPlugins] failed: an empty
  /// list here means "not loaded", never "this plugin has none".
  Widget _catalogsLoadFailed() => ErrorRetryView(
        // This screen drives focus itself (the visibility toggle owns it
        // while the list loads), so the retry button must not steal it.
        autofocus: false,
        title: 'Caroselli non caricati',
        message: 'La lista dei caroselli di questo plugin non è arrivata '
            '(il server non ha risposto): non significa che il plugin non ne '
            'ha. Riprova prima di modificarla.',
        onRetry: _reloadCatalogs,
      );

  void _persist() {
    _homeRefreshPending = true;
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 350), _persistNow);
  }

  Future<void> _persistNow() async {
    var prefs = await _repo.loadPluginPrefs();
    prefs = prefs.withPluginHidden(widget.pluginId, !_pluginVisible);
    if (_catalogsLoaded) {
      prefs = prefs.withCatalogPrefs(
        widget.pluginId,
        PluginCatalogPrefs(
          order: _rows.map((r) => r.id).toList(),
          hidden: {
            for (final r in _rows)
              if (!r.visible) r.id,
          },
        ),
      );
    }
    await _repo.savePluginPrefs(prefs);
  }

  void _setPluginVisible(bool v) {
    setState(() => _pluginVisible = v);
    _persist();
  }

  void _toggleRowVisible(int i) {
    if (i < 0 || i >= _rows.length) return;
    setState(() => _rows[i] = _rows[i].copyWith(visible: !_rows[i].visible));
    _persist();
  }

  void _move(int delta) {
    final target = _focusIdx + delta;
    if (_grabbed) {
      if (target < 0 || target >= _rows.length) return;
      setState(() {
        final row = _rows.removeAt(_focusIdx);
        _rows.insert(target, row);
        _focusIdx = target;
      });
      _persist();
      return;
    }
    if (target < 0) {
      _visibilityFn.requestFocus();
      return;
    }
    if (target >= _rows.length) {
      _focusBelowCatalogs();
      return;
    }
    setState(() => _focusIdx = target);
  }

  KeyEventResult _onListKey(FocusNode _, KeyEvent event) {
    final k = event.logicalKey;
    final isArrow = k == LogicalKeyboardKey.arrowUp ||
        k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight;
    // Handle held-key REPEATS as well as the initial press: without this a
    // grabbed row could only ever be nudged one position per physical press
    // (the repeats fell through to Flutter's default focus traversal, which
    // stole focus off this list). Non-arrow keys stay press-only.
    if (event is KeyRepeatEvent) {
      if (isArrow) {
        _handleArrow(k);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (isArrow) {
      _handleArrow(k);
      return KeyEventResult.handled;
    }
    switch (k) {
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
        setState(() => _grabbed = !_grabbed);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.backspace:
        if (!_grabbed && !consumeBackEvent()) return KeyEventResult.handled;
        if (_grabbed) {
          setState(() => _grabbed = false);
        } else {
          context.pop();
        }
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _handleArrow(LogicalKeyboardKey k) {
    if (k == LogicalKeyboardKey.arrowUp) {
      _move(-1);
      _ensureRowVisible();
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _move(1);
      _ensureRowVisible();
    } else if (!_grabbed) {
      // Left / Right toggle the focused carousel's visibility.
      _toggleRowVisible(_focusIdx);
    }
  }

  void _ensureRowVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = (_focusIdx >= 0 && _focusIdx < _rowKeys.length)
          ? _rowKeys[_focusIdx]
          : null;
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            alignment: 0.3,
            duration: motionDuration(const Duration(milliseconds: 180)),
            curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!tvUi) return _pointerPage(context);
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => context.pop(),
      builder: (context, _) => Scaffold(
        backgroundColor: AppTheme.bg,
        body: AmbientGlowBackground(
          child: Column(
            children: [
              SettingsHeader(
                title: widget.pluginName,
                focusNode: _backFn,
                onBack: () => context.pop(),
                onFocusDown: () => _visibilityFn.requestFocus(),
              ),
              Expanded(child: _content()),
            ],
          ),
        ),
      ),
    );
  }

  /// Phone, web and desktop: the same page in the look of the phone's other
  /// settings pages (app bar, list tiles), driven by touch/mouse — drag by
  /// the handle, tap the eye. The D-pad grab/move of the TV page has no way
  /// in without arrow keys.
  Widget _pointerPage(BuildContext context) {
    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
          child: Text(t.toUpperCase(),
              style: const TextStyle(
                  color: AppTheme.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .8)),
        );
    Widget caption(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(t,
              style: const TextStyle(
                  color: AppTheme.textLow, fontSize: 13, height: 1.35)),
        );
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        leading: const GuardedBackButton(),
        backgroundColor: AppTheme.bg,
        title: Text(widget.pluginName),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (_plugin != null &&
              (_plugin!.needsConfig ||
                  !_plugin!.reachable ||
                  _plugin!.statusLabel.isNotEmpty))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: PluginStatusIndicator(plugin: _plugin!),
              ),
            ),
          header('Home'),
          SwitchListTile(
            title: const Text('Mostra nella home',
                style: TextStyle(color: AppTheme.textHigh)),
            value: _pluginVisible,
            activeTrackColor: AppTheme.primary,
            onChanged: _setPluginVisible,
          ),
          if (!_pluginVisible)
            caption('Il plugin è nascosto: non comparirà nel menù né nella '
                'home finché non lo riattivi qui.'),
          if (_pluginVisible) ...[
            header('Sezioni in home'),
            caption('Trascina dalla maniglia per riordinare, tocca l\'occhio '
                'per mostrare o nascondere.'),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (!_catalogsLoaded)
              _catalogsLoadFailed()
            else if (_rows.isEmpty)
              caption('Questo plugin non ha caroselli.')
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: _rows.length,
                onReorderItem: (from, to) {
                  setState(() => _rows.insert(to, _rows.removeAt(from)));
                  _persist();
                },
                itemBuilder: (context, i) {
                  final row = _rows[i];
                  return ListTile(
                    key: ValueKey(row.id),
                    leading: ReorderableDragStartListener(
                      index: i,
                      child: const Icon(Icons.drag_indicator_rounded,
                          color: AppTheme.textLow),
                    ),
                    title: Text(row.name,
                        style: TextStyle(
                          color: row.visible
                              ? AppTheme.textHigh
                              : AppTheme.textLow,
                          decoration:
                              row.visible ? null : TextDecoration.lineThrough,
                        )),
                    trailing: IconButton(
                      tooltip: row.visible ? 'Nascondi' : 'Mostra',
                      icon: Icon(
                          row.visible
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          color: row.visible
                              ? AppTheme.textMid
                              : AppTheme.textLow),
                      onPressed: () => _toggleRowVisible(i),
                    ),
                  );
                },
              ),
          ],
          header('Configurazione'),
          if (_fieldsFailed)
            _fieldsLoadFailed()
          else if (_fields == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_fields!.isEmpty)
            caption('Questo plugin non ha impostazioni per il profilo.')
          else
            for (final f in _fields!)
              ListTile(
                title: Text(
                    '${f.label.isNotEmpty ? f.label : f.id}'
                    '${f.required ? ' *' : ''}',
                    style: const TextStyle(color: AppTheme.textHigh)),
                subtitle: Text(_fieldValue(f),
                    style: const TextStyle(color: AppTheme.textLow)),
                onTap: () => _editField(f),
              ),
          header('Dati'),
          ListTile(
            leading: const Icon(Icons.refresh_rounded, color: AppTheme.textMid),
            title: const Text('Aggiorna ora',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text('Avvia subito la sincronizzazione del plugin',
                style: TextStyle(color: AppTheme.textLow)),
            onTap: _refreshNow,
          ),
          if (_note.isNotEmpty) caption(_note),
        ],
      ),
    );
  }

  Widget _content() {
    return ListView(
      // Horizontal inset matches the other Settings screens: combined with
      // each row's own ~16px margin it clears Google's TV safe margin AND
      // gives the focus scale/glow room to paint without hitting the screen
      // edge (see AppScale.screenHPad's doc).
      padding: EdgeInsets.fromLTRB(
        AppScale.screenHPad(context),
        0,
        AppScale.screenHPad(context),
        AppScale.space(context, 24),
      ),
      children: [
        if (_plugin != null &&
            (_plugin!.needsConfig ||
                !_plugin!.reachable ||
                _plugin!.statusLabel.isNotEmpty))
          Padding(
            padding: EdgeInsets.only(bottom: AppScale.space(context, 14)),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PluginStatusIndicator(plugin: _plugin!),
            ),
          ),
        const SettingsSectionHeader('Home'),
        SettingsToggleRow(
          label: 'Mostra nella home',
          value: _pluginVisible,
          focusNode: _visibilityFn,
          onChanged: _setPluginVisible,
          onFocusUp: () => _backFn.requestFocus(),
          onFocusDown: () {
            if (_pluginVisible && _rows.isNotEmpty) {
              _catListFn.requestFocus();
            } else {
              _focusBelowCatalogs();
            }
          },
        ),
        if (!_pluginVisible)
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppScale.space(context, 8),
              AppScale.space(context, 6),
              AppScale.space(context, 8),
              0,
            ),
            child: Text(
              'Il plugin è nascosto: non comparirà nel menù né nella home '
              'finché non lo riattivi qui.',
              style: TextStyle(
                color: AppTheme.textLow,
                fontSize: AppScale.caption(context),
                height: 1.4,
              ),
            ),
          ),
        if (_pluginVisible) ...[
          const SettingsSectionHeader('Sezioni in home'),
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppScale.space(context, 8),
              0,
              AppScale.space(context, 8),
              AppScale.space(context, 10),
            ),
            child: Text(
              _grabbed
                  ? 'Su / Giù per spostare · OK per rilasciare'
                  : 'OK per afferrare e riordinare · Sinistra / Destra per '
                      'mostrare o nascondere',
              style: TextStyle(
                color: _grabbed ? _grabbedColor : AppTheme.textLow,
                fontSize: AppScale.caption(context),
                height: 1.4,
              ),
            ),
          ),
          if (_loading)
            Padding(
              padding:
                  EdgeInsets.symmetric(vertical: AppScale.space(context, 24)),
              child: Center(
                  child: PileusSpinner(
                      size: AppScale.spinnerL(context),
                      color: AppTheme.primary)),
            )
          else if (!_catalogsLoaded)
            _catalogsLoadFailed()
          else if (_rows.isEmpty)
            Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: AppScale.space(context, 8)),
              child: const Text('Questo plugin non ha caroselli.',
                  style: TextStyle(color: AppTheme.textLow)),
            )
          else
            Focus(
              focusNode: _catListFn,
              onKeyEvent: _onListKey,
              onFocusChange: (_) => setState(() {}),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < _rows.length; i++)
                    _CatRowView(
                      key: i < _rowKeys.length ? _rowKeys[i] : null,
                      row: _rows[i],
                      focused: _catListFn.hasFocus && i == _focusIdx,
                      grabbed: _grabbed && i == _focusIdx,
                      grabbedColor: _grabbedColor,
                      onTap: () {
                        _catListFn.requestFocus();
                        setState(() {
                          if (i == _focusIdx) {
                            _grabbed = !_grabbed;
                          } else if (!_grabbed) {
                            _focusIdx = i;
                          }
                        });
                      },
                    ),
                ],
              ),
            ),
        ],
        ..._configSection(context),
      ],
    );
  }

  List<Widget> _configSection(BuildContext context) {
    final fields = _fields;
    final hint = TextStyle(
      color: AppTheme.textLow,
      fontSize: AppScale.caption(context),
      height: 1.4,
    );
    final pad = EdgeInsets.symmetric(horizontal: AppScale.space(context, 8));
    return [
      const SettingsSectionHeader('Configurazione'),
      if (_fieldsFailed)
        _fieldsLoadFailed()
      else if (fields == null)
        Padding(
          padding: EdgeInsets.symmetric(vertical: AppScale.space(context, 16)),
          child: Center(
              child: PileusSpinner(
                  size: AppScale.spinnerL(context), color: AppTheme.primary)),
        )
      else if (fields.isEmpty)
        Padding(
          padding: pad,
          child: Text('Questo plugin non ha impostazioni per il profilo.',
              style: hint),
        )
      else
        for (var i = 0; i < fields.length; i++)
          SettingsNavRow(
            icon: fields[i].type == 'password'
                ? Icons.key_rounded
                : fields[i].type == 'bool'
                    ? Icons.toggle_on_rounded
                    : Icons.edit_rounded,
            label:
                '${fields[i].label.isNotEmpty ? fields[i].label : fields[i].id}'
                '${fields[i].required ? ' *' : ''}',
            subtitle: _fieldValue(fields[i]),
            focusNode: _fieldFns[i],
            onFocusUp: () =>
                i == 0 ? _focusAboveConfig() : _fieldFns[i - 1].requestFocus(),
            onFocusDown: () =>
                (i == fields.length - 1 ? _refreshFn : _fieldFns[i + 1])
                    .requestFocus(),
            onTap: () => _editField(fields[i]),
          ),
      const SettingsSectionHeader('Dati'),
      SettingsNavRow(
        icon: Icons.refresh_rounded,
        label: 'Aggiorna ora',
        subtitle: 'Avvia subito la sincronizzazione del plugin',
        focusNode: _refreshFn,
        onFocusUp: () {
          final n = _fields?.length ?? 0;
          if (n > 0) {
            _fieldFns[n - 1].requestFocus();
          } else {
            _focusAboveConfig();
          }
        },
        onTap: _refreshNow,
      ),
      if (_note.isNotEmpty)
        Padding(
          padding: EdgeInsets.fromLTRB(AppScale.space(context, 8),
              AppScale.space(context, 6), AppScale.space(context, 8), 0),
          child: Text(_note, style: hint),
        ),
    ];
  }
}

class _CatRow {
  final String id;
  final String name;
  final bool visible;
  const _CatRow({required this.id, required this.name, required this.visible});

  _CatRow copyWith({bool? visible}) =>
      _CatRow(id: id, name: name, visible: visible ?? this.visible);
}

/// Styled to match SettingsToggleRow / SettingsNavRow: focus scale + purple
/// glow, AppTheme.surface2 base, AppScale sizing. Green accent while grabbed.
class _CatRowView extends StatelessWidget {
  final _CatRow row;
  final bool focused;
  final bool grabbed;
  final Color grabbedColor;
  final VoidCallback onTap;

  const _CatRowView({
    super.key,
    required this.row,
    required this.focused,
    required this.grabbed,
    required this.grabbedColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accent = grabbed ? grabbedColor : AppTheme.primary;
    final hi = focused || grabbed;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedScale(
        scale: hi ? AppScale.focusScaleRow : 1.0,
        duration: AppScale.focusDuration,
        curve: AppScale.focusCurve,
        child: AnimatedContainer(
          duration: AppScale.focusDuration,
          curve: AppScale.focusCurve,
          margin: EdgeInsets.symmetric(
            horizontal: AppScale.space(context, 16),
            vertical: AppScale.space(context, 8),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: AppScale.space(context, 20),
            vertical: AppScale.space(context, 16),
          ),
          decoration: BoxDecoration(
            color: hi
                ? accent.withValues(alpha: grabbed ? 0.20 : 0.16)
                : AppTheme.surface2,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: hi ? accent : Colors.transparent,
              width: 2,
            ),
            boxShadow: hi ? AppScale.focusGlow(accent) : const [],
          ),
          child: Row(
            children: [
              Icon(
                grabbed
                    ? Icons.open_with_rounded
                    : Icons.drag_indicator_rounded,
                size: AppScale.iconS(context),
                color: hi ? Colors.white : AppTheme.textLow,
              ),
              SizedBox(width: AppScale.space(context, 14)),
              Expanded(
                child: Text(
                  row.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: row.visible
                        ? (hi ? Colors.white : AppTheme.textMid)
                        : AppTheme.textLow,
                    fontSize: AppScale.label(context),
                    fontWeight: FontWeight.w600,
                    decoration: row.visible ? null : TextDecoration.lineThrough,
                  ),
                ),
              ),
              SizedBox(width: AppScale.space(context, 12)),
              Icon(
                row.visible
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_rounded,
                size: AppScale.iconS(context),
                color: row.visible
                    ? (hi ? accent : AppTheme.textMid)
                    : AppTheme.textLow,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
