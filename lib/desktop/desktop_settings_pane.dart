import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../core/db/models/local_profile.dart';
import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/auth/bloc/auth_state.dart';
import '../features/media/bloc/plugin_bloc.dart';
import '../features/media/bloc/plugin_event.dart';
import '../features/media/data/media_repository.dart';
import '../features/media/data/plugin_prefs.dart';
import '../features/media/presentation/widgets/plugin_nav.dart'
    show pluginLabel;
import '../features/settings/bloc/profile_management_cubit.dart';
import '../features/settings/bloc/profile_management_state.dart';
import '../features/player/source_preference.dart' show PreferredLanguage;
import '../features/player/android_video_settings.dart';
import '../features/settings/data/settings_repository.dart';
import '../features/settings/presentation/server_info_dialog.dart';
import '../core/grpc/clients/media_client.dart' show PluginInfo;
import '../shared/widgets/avatar_picker_dialog.dart';
import '../shared/widgets/metrics_dialog.dart';
import '../shared/widgets/native_pin_dialogs.dart';
import '../shared/widgets/text_prompt_dialog.dart';
import '../shared/widgets/profile_avatar.dart';
import '../shared/widgets/settings/autoplay_choice_tiles.dart';
import 'widgets/desktop_top_bar.dart';

/// Native desktop settings: a left section list + the section content on the
/// right. Migrated from the mobile Preferenze / Plugin / Profilo screens.
class DesktopSettingsPane extends StatefulWidget {
  /// The computer app, as in DesktopShell.app: no box around the sections.
  final bool app;
  const DesktopSettingsPane({super.key, this.app = false});

  @override
  State<DesktopSettingsPane> createState() => _DesktopSettingsPaneState();
}

enum _Section { playback, subtitles, plugins, profile, advanced }

class _DesktopSettingsPaneState extends State<DesktopSettingsPane> {
  _Section _sel = _Section.playback;

  static const _labels = {
    _Section.playback: ('Riproduzione', Icons.play_circle_outline),
    _Section.subtitles: ('Sottotitoli', Icons.subtitles_outlined),
    _Section.plugins: ('Plugin', Icons.extension_outlined),
    _Section.profile: ('Profilo', Icons.person_outline),
    _Section.advanced: ('Avanzate', Icons.tune),
  };

  @override
  Widget build(BuildContext context) {
    final activeId = switch (context.read<AuthBloc>().state) {
      AuthenticatedState(:final activeProfileId) => activeProfileId,
      _ => '',
    };

    final app = widget.app;
    return BlocProvider(
      create: (_) => getIt<ProfileManagementCubit>()..load(activeId),
      child: Row(
        children: [
          Container(
            width: app ? 220 + DesktopTopBar.edge - 22 : 220,
            color: app ? null : AppTheme.surface.withValues(alpha: .4),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                  app ? DesktopTopBar.edge - 22 : 0, 16, 0, 16),
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(app ? 22 : 20, 0, 20, 12),
                  child: const Text('Impostazioni',
                      style: TextStyle(
                          color: AppTheme.textHigh,
                          fontSize: 20,
                          fontWeight: FontWeight.w800)),
                ),
                for (final s in _Section.values)
                  _NavRow(
                    label: _labels[s]!.$1,
                    icon: _labels[s]!.$2,
                    selected: _sel == s,
                    onTap: () => setState(() => _sel = s),
                  ),
              ],
            ),
          ),
          if (!app) const VerticalDivider(width: 1, color: AppTheme.border),
          Expanded(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(40, 32, 40, 48),
                  child: switch (_sel) {
                    _Section.playback => const _PlaybackSection(),
                    _Section.subtitles => const _SubtitleSection(),
                    _Section.plugins => const _PluginSection(),
                    _Section.profile => const _ProfileSection(),
                    _Section.advanced => const _AdvancedSection(),
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  const _NavRow({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: selected
              ? AppTheme.primary.withValues(alpha: .2)
              : Colors.transparent,
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 18,
                color: selected ? AppTheme.textHigh : AppTheme.textMid),
            const SizedBox(width: 12),
            Text(label,
                style: TextStyle(
                  color: selected ? AppTheme.textHigh : AppTheme.textMid,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 13.5,
                )),
          ],
        ),
      ),
    );
  }
}

// ── shared bits ────────────────────────────────────────────────────────────

Widget _sectionTitle(String t) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Text(t,
          style: const TextStyle(
              color: AppTheme.textHigh,
              fontSize: 22,
              fontWeight: FontWeight.w800)),
    );

class _SliderRow extends StatelessWidget {
  final String label;
  final String value;
  final double v;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  const _SliderRow({
    required this.label,
    required this.value,
    required this.v,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: const TextStyle(color: AppTheme.textHigh)),
              Text(value, style: const TextStyle(color: AppTheme.textMid)),
            ],
          ),
          Slider(
            value: v.clamp(min, max),
            min: min,
            max: max,
            activeColor: AppTheme.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

// ── Riproduzione ───────────────────────────────────────────────────────────

class _PlaybackSection extends StatefulWidget {
  const _PlaybackSection();
  @override
  State<_PlaybackSection> createState() => _PlaybackSectionState();
}

class _PlaybackSectionState extends State<_PlaybackSection> {
  final _s = getIt<SettingsRepository>();
  late int _vod = _s.getVodBufferSec();
  late int _live = _s.getLiveBufferSec();
  late bool _original =
      _s.getPreferredLanguage() == PreferredLanguage.original.id;
  late bool _hwVideo = _s.getLinuxHardwareVideo();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('Riproduzione'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _original,
          onChanged: (v) => setState(() {
            _original = v;
            _s.setPreferredLanguage(v
                ? PreferredLanguage.original.id
                : PreferredLanguage.italian.id);
          }),
          title: const Text('Preferisci la versione originale sottotitolata',
              style: TextStyle(color: AppTheme.textHigh)),
          subtitle: const Text(
              'Spenta: italiano. Al Play parte questa versione quando c\'è; si può sempre scegliere l\'altra dalla scheda del titolo.',
              style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
        ),
        AutoplayChoiceTiles(settings: _s, contentPadding: EdgeInsets.zero),
        // Linux renders video in software by default (PlayerEngine.
        // configureDesktopVideo): this tries the GPU instead.
        if (!kIsWeb && Platform.isLinux)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _hwVideo,
            onChanged: (v) => setState(() {
              _hwVideo = v;
              _s
                  .setLinuxHardwareVideo(v)
                  .then((_) => applyDesktopVideoSettings(_s));
            }),
            title: const Text('Accelerazione hardware del video',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text(
                'Decodifica e disegna il video con la scheda grafica invece che con il processore. Più fluido; disattivala se il video resta nero o il PC si blocca. Vale dal prossimo video.',
                style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
          ),
        _SliderRow(
          label: 'Riserva di riproduzione',
          value: '$_vod s',
          v: _vod.toDouble(),
          min: SettingsRepository.vodBufferSecMin.toDouble(),
          max: SettingsRepository.vodBufferSecMax.toDouble(),
          onChanged: (x) {
            final next = (x / 5).round() * 5;
            if (next == _vod) return;
            setState(() {
              _vod = next;
              _s.setVodBufferSec(_vod);
            });
          },
        ),
        _SliderRow(
          label: 'Riserva di riproduzione (live)',
          value: '$_live s',
          v: _live.toDouble(),
          min: SettingsRepository.liveBufferSecMin.toDouble(),
          max: SettingsRepository.liveBufferSecMax.toDouble(),
          onChanged: (x) {
            final next = x.round();
            if (next == _live) return;
            setState(() {
              _live = next;
              _s.setLiveBufferSec(_live);
            });
          },
        ),
        const SizedBox(height: 6),
        const Text(
            'Secondi di video tenuti pronti in anticipo. Più riserva = meno '
            'interruzioni, al costo di un po\' di memoria (per le dirette '
            'anche più ritardo). Si applica alla prossima riproduzione.',
            style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
      ],
    );
  }
}

// ── Sottotitoli ────────────────────────────────────────────────────────────

class _SubtitleSection extends StatefulWidget {
  const _SubtitleSection();
  @override
  State<_SubtitleSection> createState() => _SubtitleSectionState();
}

class _SubtitleSectionState extends State<_SubtitleSection> {
  final _s = getIt<SettingsRepository>();
  late double _size = _s.getSubtitleFontSize();
  late Color _color = _s.getSubtitleColor();
  late bool _bg = _s.getSubtitleBgEnabled();
  late double _pad = _s.getSubtitleBottomPadding();

  static const _swatches = <Color>[
    Colors.white,
    Color(0xFFFFEB3B),
    Color(0xFF00E5FF),
    Color(0xFF69F0AE),
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('Sottotitoli'),
        _SliderRow(
          label: 'Dimensione',
          value: _size.round().toString(),
          v: _size,
          min: 16,
          max: 48,
          onChanged: (x) => setState(() {
            _size = x;
            _s.setSubtitleFontSize(x);
          }),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Text('Colore testo',
                style: TextStyle(color: AppTheme.textMid)),
            const SizedBox(width: 18),
            for (final c in _swatches)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: GestureDetector(
                  onTap: () => setState(() {
                    _color = c;
                    _s.setSubtitleColor(c);
                  }),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _color.toARGB32() == c.toARGB32()
                            ? AppTheme.primary
                            : AppTheme.border,
                        width: 3,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _bg,
          onChanged: (v) => setState(() {
            _bg = v;
            _s.setSubtitleBgEnabled(v);
          }),
          title: const Text('Sfondo sottotitoli',
              style: TextStyle(color: AppTheme.textHigh)),
        ),
        _SliderRow(
          label: 'Posizione verticale',
          value: _pad.round().toString(),
          v: _pad,
          min: 0,
          max: 200,
          onChanged: (x) => setState(() {
            _pad = x;
            _s.setSubtitleBottomPadding(x);
          }),
        ),
      ],
    );
  }
}

// ── Plugin ─────────────────────────────────────────────────────────────────

class _PluginSection extends StatefulWidget {
  const _PluginSection();
  @override
  State<_PluginSection> createState() => _PluginSectionState();
}

class _PluginSectionState extends State<_PluginSection> {
  final _repo = getIt<MediaRepository>();
  List<PluginInfo> _all = const [];
  PluginPrefs _prefs = const PluginPrefs();
  List<String> _order = [];
  bool _loaded = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await _repo.listAllPlugins();
      final prefs = await _repo.loadPluginPrefs();
      if (!mounted) return;
      setState(() {
        _all = all;
        _prefs = prefs;
        _order = all.map((p) => p.pluginId).toList();
        _loaded = true;
        _failed = false;
      });
    } catch (_) {
      // A load that failed is not a section with no plugins: `_loaded` has to
      // go true so the spinner drops, but without `_failed` the pane is
      // indistinguishable from "the server has no plugins" and the only way
      // back is leaving the section and re-entering it — initState is the
      // only other caller of _load.
      if (mounted) {
        setState(() {
          _loaded = true;
          _failed = true;
        });
      }
    }
  }

  // `_order` is seeded from `_all` and only ever permuted, so today every id
  // resolves — but guard anyway: a future path that seeds `_order` from a
  // saved server order could carry an id for a since-removed plugin, and an
  // unguarded firstWhere would throw StateError and take down the whole list.
  PluginInfo? _byId(String id) =>
      _all.where((p) => p.pluginId == id).firstOrNull;

  void _reorder(int oldI, int newI) {
    setState(() {
      if (newI > oldI) newI--;
      _order.insert(newI, _order.removeAt(oldI));
    });
    _repo.savePluginOrder(_order);
    getIt<PluginBloc>().add(const RefreshPluginsEvent(force: true));
  }

  void _toggleHidden(String id) {
    setState(
        () => _prefs = _prefs.withPluginHidden(id, !_prefs.isPluginHidden(id)));
    _repo.savePluginPrefs(_prefs);
    getIt<PluginBloc>().add(const RefreshPluginsEvent(force: true));
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Padding(
        padding: EdgeInsets.only(top: 40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('Plugin'),
        // Same shape as _DesktopSeasons' failed-season row (desktop_details_
        // screen.dart): a failed load shows what happened and offers «Riprova»
        // instead of the drag hint over an empty list.
        if (_failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Plugin non caricati.',
                      style: TextStyle(color: AppTheme.textMid)),
                ),
                TextButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Riprova'),
                ),
              ],
            ),
          )
        else ...[
          const Text(
            'Trascina per riordinare. L\'occhio nasconde un plugin dalla home '
            'e dalla ricerca.',
            style: TextStyle(color: AppTheme.textLow, fontSize: 12),
          ),
          const SizedBox(height: 12),
        ],
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: _order.length,
          // onReorder->onReorderItem migration is post-release churn.
          // ignore: deprecated_member_use
          onReorder: _reorder,
          itemBuilder: (context, i) {
            final id = _order[i];
            final p = _byId(id);
            // Unknown id (see _byId) — render an empty keyed slot so
            // ReorderableListView's child count still matches _order.length.
            if (p == null) return SizedBox.shrink(key: ValueKey(id));
            final hidden = _prefs.isPluginHidden(id);
            return Container(
              key: ValueKey(id),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListTile(
                leading: ReorderableDragStartListener(
                  index: i,
                  child:
                      const Icon(Icons.drag_indicator, color: AppTheme.textLow),
                ),
                title: Text(
                  pluginLabel(p),
                  style: TextStyle(
                    color: hidden ? AppTheme.textLow : AppTheme.textHigh,
                  ),
                ),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Its rows and its own fields.
                  if (!kIsWeb)
                    IconButton(
                      icon: const Icon(Icons.tune_rounded,
                          color: AppTheme.textMid),
                      tooltip: 'Impostazioni del plugin',
                      onPressed: () => context.push('/plugin-settings/$id',
                          extra: {'pluginName': pluginLabel(p)}),
                    ),
                  IconButton(
                    icon: Icon(
                      hidden
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      color: hidden ? AppTheme.textLow : AppTheme.textMid,
                    ),
                    onPressed: () => _toggleHidden(id),
                  ),
                ]),
              ),
            );
          },
        ),
      ],
    );
  }
}

// ── Profilo ────────────────────────────────────────────────────────────────

class _ProfileSection extends StatelessWidget {
  const _ProfileSection();

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<ProfileManagementCubit, ProfileMgmtState>(
      listener: (context, state) {
        if (state is ProfileMgmtDeleted) {
          getIt<AuthBloc>().add(const SwitchProfileEvent());
        }
        if (state is ProfileMgmtError) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(state.message)));
        }
      },
      builder: (context, state) {
        if (state is ProfileMgmtLoading || state is ProfileMgmtInitial) {
          return const Padding(
            padding: EdgeInsets.only(top: 40),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (state is! ProfileMgmtLoaded) {
          return const Padding(
            padding: EdgeInsets.only(top: 40),
            child: Text('Profilo non disponibile',
                style: TextStyle(color: AppTheme.textMid)),
          );
        }
        final cubit = context.read<ProfileManagementCubit>();
        final p = state.profile;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionTitle('Profilo'),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 88,
                    height: 88,
                    child: ProfileAvatar(
                        url: p.avatarUrl, name: p.profileName, size: 88),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.profileName,
                          style: const TextStyle(
                              color: AppTheme.textHigh,
                              fontSize: 20,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        OutlinedButton.icon(
                          icon: const Icon(Icons.edit_outlined, size: 16),
                          label: const Text('Rinomina'),
                          onPressed: () async {
                            final name = await showTextPrompt(context,
                                title: 'Rinomina profilo',
                                initial: p.profileName,
                                confirmLabel: 'Salva');
                            if (name != null &&
                                name.isNotEmpty &&
                                name != p.profileName) {
                              cubit.rename(name);
                            }
                          },
                        ),
                        // Built-in avatars only — a photo is set from
                        // mycelium's dashboard (same as TV / mobile).
                        OutlinedButton.icon(
                          icon: const Icon(Icons.face_outlined, size: 16),
                          label: const Text('Avatar'),
                          onPressed: () async {
                            final url = await showAvatarPicker(context,
                                currentAvatarUrl: p.avatarUrl, tileSize: 64);
                            if (url != null &&
                                url.isNotEmpty &&
                                url != p.avatarUrl) {
                              cubit.updateAvatarUrl(url);
                            }
                          },
                        ),
                      ]),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: state.isDefault,
              onChanged: state.otherDefaultName != null && !state.isDefault
                  ? null
                  : (v) => cubit.setDefault(v),
              title: const Text('Profilo predefinito',
                  style: TextStyle(color: AppTheme.textHigh)),
              subtitle: state.otherDefaultName != null && !state.isDefault
                  ? Text('Predefinito attuale: ${state.otherDefaultName}',
                      style: const TextStyle(
                          color: AppTheme.textLow, fontSize: 12))
                  : const Text('Entra direttamente con questo profilo',
                      style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            ),
            const Divider(color: AppTheme.border, height: 32),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.pin_outlined, color: AppTheme.textMid),
              title: Text(p.pinProtected ? 'Cambia PIN' : 'Imposta PIN',
                  style: const TextStyle(color: AppTheme.textHigh)),
              subtitle: Text(p.pinProtected ? 'Attivo' : 'Non impostato',
                  style:
                      const TextStyle(color: AppTheme.textLow, fontSize: 12)),
              onTap: () => _managePin(context, cubit, p),
            ),
            if (p.pinProtected)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.lock_open_outlined,
                    color: AppTheme.textMid),
                title: const Text('Rimuovi PIN',
                    style: TextStyle(color: AppTheme.textHigh)),
                onTap: () => _removePin(context, cubit, p),
              ),
            if (p.deviceTrusted)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.phonelink_erase_outlined,
                    color: AppTheme.textMid),
                title: const Text('Dimentica questo dispositivo',
                    style: TextStyle(color: AppTheme.textHigh)),
                subtitle: const Text('Richiederà di nuovo il PIN qui',
                    style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
                onTap: () => _confirmForgetDevice(context, cubit),
              ),
            const Divider(color: AppTheme.border, height: 32),
            if (!state.isOnlyProfile)
              TextButton.icon(
                icon:
                    const Icon(Icons.delete_outline, color: Color(0xFFFF6B6B)),
                label: const Text('Elimina profilo',
                    style: TextStyle(color: Color(0xFFFF6B6B))),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: AppTheme.surface,
                      title: const Text('Eliminare il profilo?'),
                      content:
                          Text('Verrà rimosso "${p.profileName}" da questo '
                              'dispositivo.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Annulla')),
                        FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Elimina')),
                      ],
                    ),
                  );
                  if (ok == true) cubit.delete();
                },
              ),
          ],
        );
      },
    );
  }
}

Future<void> _managePin(BuildContext context, ProfileManagementCubit cubit,
    LocalProfile profile) async {
  final response = await showNativePinSetupDialog(context,
      profileId: profile.profileId, hasExistingPin: profile.pinProtected);
  if (response == null) return;
  await cubit.refresh();
  if (response.pinProtected && context.mounted) {
    // Setting/changing the PIN just revoked every device's trust for this
    // profile, this one included (see AuthRepository.setProfilePin's doc)
    // — offer to unlock again right away.
    final unlocked = await showNativePinUnlockDialog(context,
        profileId: profile.profileId, profileName: profile.profileName);
    if (unlocked) await cubit.refresh();
  }
}

Future<void> _removePin(BuildContext context, ProfileManagementCubit cubit,
    LocalProfile profile) async {
  final removed =
      await showNativePinRemoveDialog(context, profileId: profile.profileId);
  if (removed) await cubit.refresh();
}

Future<void> _confirmForgetDevice(
    BuildContext context, ProfileManagementCubit cubit) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.surface,
      title: const Text('Dimenticare questo dispositivo?'),
      content: const Text('Uscirai dal profilo, che non sarà più quello '
          'predefinito: per rientrare su questo dispositivo servirà di '
          'nuovo il PIN.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annulla')),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Dimentica'),
        ),
      ],
    ),
  );
  if (yes == true) cubit.forgetDevice();
}

// ── Avanzate ───────────────────────────────────────────────────────────────

class _AdvancedSection extends StatefulWidget {
  const _AdvancedSection();
  @override
  State<_AdvancedSection> createState() => _AdvancedSectionState();
}

class _AdvancedSectionState extends State<_AdvancedSection> {
  final _s = getIt<SettingsRepository>();
  late bool _diag = _s.getDiagnostics();

  void _confirm(String title, String body, VoidCallback onYes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annulla')),
          FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                onYes();
              },
              child: const Text('Conferma')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('Avanzate'),
        Card(
          color: AppTheme.surface,
          child: ListTile(
            leading: const Icon(Icons.lan_outlined, color: AppTheme.textMid),
            title: const Text('Server',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text('Indirizzo, porte, versione e stato',
                style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            onTap: () => showServerInfoDialog(context),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          color: AppTheme.surface,
          child: ListTile(
            leading: const Icon(Icons.dns_outlined, color: AppTheme.textMid),
            title: const Text('Cambia server',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text('Rifà discovery e abbinamento',
                style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            onTap: () => _confirm(
                'Cambiare server?',
                'Dovrai rifare discovery e abbinamento.',
                () => getIt<AuthBloc>().add(const ChangeServerEvent())),
          ),
        ),
        const SizedBox(height: 8),
        // Perf log to stdout — no console to read it on web.
        if (!kIsWeb)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _diag,
            onChanged: (v) => setState(() {
              _diag = v;
              _s.setDiagnostics(v);
            }),
            title: const Text('Diagnostica',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text('Log di performance. Richiede il riavvio.',
                style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
          ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.timer_outlined, color: AppTheme.textMid),
          title: const Text('Tempi di risposta',
              style: TextStyle(color: AppTheme.textHigh)),
          subtitle: const Text('Avvio, apertura titoli, Play → primo frame',
              style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
          onTap: () => showMetricsDialog(context),
        ),
      ],
    );
  }
}
