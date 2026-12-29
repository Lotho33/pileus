import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../core/utils/web_render_scale.dart';
import '../features/player/android_video_settings.dart';
import '../features/player/source_preference.dart' show PreferredLanguage;
import '../features/settings/data/settings_repository.dart';
import '../shared/utils/tap_guard.dart';
import '../shared/widgets/metrics_dialog.dart';
import '../shared/widgets/settings/autoplay_choice_tiles.dart';

class MobilePreferencesScreen extends StatefulWidget {
  const MobilePreferencesScreen({super.key});

  @override
  State<MobilePreferencesScreen> createState() =>
      _MobilePreferencesScreenState();
}

class _MobilePreferencesScreenState extends State<MobilePreferencesScreen> {
  final _s = getIt<SettingsRepository>();

  late int _vodBuf = _s.getVodBufferSec();
  late int _liveBuf = _s.getLiveBufferSec();
  late double _subSize = _s.getSubtitleFontSize();
  late Color _subColor = _s.getSubtitleColor();
  late bool _subBg = _s.getSubtitleBgEnabled();
  late double _subPad = _s.getSubtitleBottomPadding();
  late bool _diag = _s.getDiagnostics();
  late bool _original =
      _s.getPreferredLanguage() == PreferredLanguage.original.id;
  late int _maxHeight = _s.getMaxVideoHeight();
  final bool? _fluid = webFluidRendering();

  static const _swatches = <Color>[
    Colors.white,
    Color(0xFFFFEB3B),
    Color(0xFF00E5FF),
    Color(0xFF69F0AE),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        leading: const GuardedBackButton(),
        backgroundColor: AppTheme.bg,
        title: const Text('Preferenze'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _header('Riproduzione'),
          AutoplayChoiceTiles(settings: _s),
          _header('Player'),
          SwitchListTile(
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
          _sliderTile(
            'Riserva di riproduzione',
            '$_vodBuf s',
            _vodBuf.toDouble(),
            SettingsRepository.vodBufferSecMin.toDouble(),
            SettingsRepository.vodBufferSecMax.toDouble(),
            (v) => setState(() {
              _vodBuf = (v / 5).round() * 5;
              _s.setVodBufferSec(_vodBuf);
            }),
          ),
          _sliderTile(
            'Riserva di riproduzione (live)',
            '$_liveBuf s',
            _liveBuf.toDouble(),
            SettingsRepository.liveBufferSecMin.toDouble(),
            SettingsRepository.liveBufferSecMax.toDouble(),
            (v) => setState(() {
              _liveBuf = v.round();
              _s.setLiveBufferSec(_liveBuf);
            }),
          ),
          _note('Secondi di video tenuti pronti in anticipo. Più riserva = '
              'meno interruzioni, al costo di un po\' di memoria (per le '
              'dirette anche più ritardo).'),
          // ExoPlayer-only (patched better_player_plus): no effect on iOS.
          // kIsWeb first: dart:io's Platform throws on the web, which turned
          // this whole page grey in the PWA.
          if (!kIsWeb && Platform.isAndroid)
            ListTile(
              title: const Text('Qualità video massima',
                  style: TextStyle(color: AppTheme.textHigh)),
              subtitle: const Text(
                  'Limita la qualità scelta in automatico (connessione lenta).',
                  style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
              trailing: DropdownButton<int>(
                value: _maxHeight,
                dropdownColor: AppTheme.bg,
                underline: const SizedBox.shrink(),
                items: [
                  for (final h in SettingsRepository.maxVideoHeightOptions)
                    DropdownMenuItem(
                      value: h,
                      child: Text(h == 0 ? 'Automatica' : '${h}p',
                          style: const TextStyle(color: AppTheme.textHigh)),
                    ),
                ],
                onChanged: (v) async {
                  if (v == null) return;
                  setState(() => _maxHeight = v);
                  await _s.setMaxVideoHeight(v);
                  applyAndroidVideoSettings(_s, tvSwitches: false);
                },
              ),
            ),
          _note('Si applica alla prossima riproduzione.'),
          _header('Sottotitoli'),
          _sliderTile(
            'Dimensione',
            _subSize.round().toString(),
            _subSize,
            16,
            48,
            (v) => setState(() {
              _subSize = v;
              _s.setSubtitleFontSize(v);
            }),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            // Wrap for the same reason as the slider rows: with the system
            // text enlarged the swatches — the only way to pick the colour —
            // used to run off the right edge of the phone.
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Colore testo',
                    style: TextStyle(color: AppTheme.textMid)),
                const SizedBox(width: 16),
                for (final c in _swatches)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: GestureDetector(
                      onTap: () => setState(() {
                        _subColor = c;
                        _s.setSubtitleColor(c);
                      }),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _subColor.toARGB32() == c.toARGB32()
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
          ),
          SwitchListTile(
            value: _subBg,
            onChanged: (v) => setState(() {
              _subBg = v;
              _s.setSubtitleBgEnabled(v);
            }),
            title: const Text('Sfondo sottotitoli',
                style: TextStyle(color: AppTheme.textHigh)),
          ),
          _sliderTile(
            'Posizione verticale',
            _subPad.round().toString(),
            _subPad,
            0,
            200,
            (v) => setState(() {
              _subPad = v;
              _s.setSubtitleBottomPadding(v);
            }),
          ),
          _header('Avanzate'),
          // Web on a touch screen only (web_render_scale.dart): the rendering
          // resolution, the one thing that decides how smooth the home
          // scrolls in the browser. Reloads the page to apply.
          if (_fluid case final fluid?)
            SwitchListTile(
              value: fluid,
              onChanged: (v) => setWebFluidRendering(v),
              title: const Text('Resa fluida',
                  style: TextStyle(color: AppTheme.textHigh)),
              subtitle: const Text(
                  'Disegna l\'app a una risoluzione un po\' più bassa: scorre più leggera, testi e copertine sono appena meno nitidi. Cambiandola l\'app si ricarica.',
                  style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            ),
          // The perf log goes to adb logcat: nothing to read it with on web.
          if (!kIsWeb)
            SwitchListTile(
              value: _diag,
              onChanged: (v) => setState(() {
                _diag = v;
                _s.setDiagnostics(v);
              }),
              title: const Text('Diagnostica (log su adb)',
                  style: TextStyle(color: AppTheme.textHigh)),
              subtitle: const Text('Richiede il riavvio dell\'app.',
                  style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            ),
          ListTile(
            leading: const Icon(Icons.timer_outlined, color: AppTheme.textMid),
            title: const Text('Tempi di risposta',
                style: TextStyle(color: AppTheme.textHigh)),
            subtitle: const Text('Avvio, apertura titoli, Play → primo frame',
                style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
            onTap: () => showMetricsDialog(context),
          ),
        ],
      ),
    );
  }

  Widget _header(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
        child: Text(t.toUpperCase(),
            style: const TextStyle(
                color: AppTheme.primary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: .8)),
      );

  Widget _note(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
        child: Text(t,
            style: const TextStyle(color: AppTheme.textLow, fontSize: 12)),
      );

  Widget _sliderTile(String label, String value, double v, double min,
      double max, ValueChanged<double> onChanged) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Wrap, not Row: at a larger system text scale the two no longer
          // fit side by side and the value — the number being adjusted —
          // used to be pushed off the right edge. One line at 100%, exactly
          // as before; below that the value drops to the next line.
          // Full width, or the Wrap shrinks and the value sticks to the label.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(label, style: const TextStyle(color: AppTheme.textHigh)),
                Text(value, style: const TextStyle(color: AppTheme.textMid)),
              ],
            ),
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
