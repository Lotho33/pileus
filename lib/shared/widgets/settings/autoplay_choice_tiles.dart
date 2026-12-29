// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../features/settings/data/autoplay_options.dart';
import '../../../features/settings/data/settings_repository.dart';

/// «Salta la sigla da solo» and «Prossimo episodio» in the phone, web and
/// computer settings (the TV has its own rows, for the remote).
class AutoplayChoiceTiles extends StatefulWidget {
  final SettingsRepository settings;
  final EdgeInsetsGeometry? contentPadding;

  const AutoplayChoiceTiles(
      {super.key, required this.settings, this.contentPadding});

  @override
  State<AutoplayChoiceTiles> createState() => _AutoplayChoiceTilesState();
}

class _AutoplayChoiceTilesState extends State<AutoplayChoiceTiles> {
  late int? _skip = widget.settings.getSkipIntroSec();
  late int? _next = widget.settings.getNextEpisodeSec();

  Widget _tile(String title, String caption, int? value, List<int?> options,
          String Function(int?) label, ValueChanged<int?> onChanged) =>
      ListTile(
        contentPadding: widget.contentPadding,
        title: Text(title, style: const TextStyle(color: AppTheme.textHigh)),
        // Under the text, not beside it: with the system text enlarged the
        // two don't fit a phone's width.
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(caption,
                style: const TextStyle(color: AppTheme.textLow, fontSize: 12)),
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: MediaQuery.textScalerOf(context).scale(170)),
              child: DropdownButton<int?>(
                isExpanded: true,
                value: value,
                dropdownColor: AppTheme.bg,
                underline: const SizedBox.shrink(),
                items: [
                  for (final o in options)
                    DropdownMenuItem(
                      value: o,
                      child: Text(label(o),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppTheme.textHigh)),
                    ),
                ],
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _tile(kSkipIntroTitle, kSkipIntroCaption, _skip, kSkipIntroOptions,
            skipIntroOptionLabel, (v) {
          setState(() => _skip = v);
          widget.settings.setSkipIntroSec(v);
        }),
        _tile(kNextEpisodeTitle, kNextEpisodeCaption, _next,
            kNextEpisodeOptions, nextEpisodeOptionLabel, (v) {
          setState(() => _next = v);
          widget.settings.setNextEpisodeSec(v);
        }),
      ],
    );
  }
}
