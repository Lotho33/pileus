import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../di/injection.dart';
import '../theme/app_scale.dart';
import '../theme/app_theme.dart';
import '../../shared/widgets/settings/dialog_action_button.dart';
import '../../shared/widgets/tv_focusable.dart';
import 'update_service.dart';

/// Runs an update check and, if a newer release is out (and the user hasn't
/// dismissed that exact version), shows a one-shot informational dialog.
///
/// Non-blocking and best-effort: any failure — feature disabled, offline,
/// rate-limited — is a silent no-op. Safe to call unconditionally from a
/// screen's post-frame callback.
///
/// [download]: a "Scarica" button — on Windows the new installer itself
/// (the browser downloads it; run, it updates in place), elsewhere the
/// release page. Off on a TV: no browser to send it to.
Future<void> maybePromptForUpdate(BuildContext context,
    {bool download = false}) async {
  // The web app is served by mycelium: it updates with the server.
  if (kIsWeb) return;
  final UpdateService service;
  try {
    service = getIt<UpdateService>();
  } catch (_) {
    return; // not registered (shouldn't happen) — bail quietly
  }

  final info = await service.check();
  if (info == null || !info.updateAvailable) return;
  if (service.dismissedVersion == info.latestVersion) return;
  if (!context.mounted) return;

  await showDialog<void>(
    animationStyle: AppScale.dialogAnimation,
    context: context,
    barrierColor: Colors.black54,
    builder: (dialogCtx) => TvFocusable(
      canRequestFocus: false,
      onEsc: () => Navigator.of(dialogCtx).pop(),
      builder: (_, __) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Row(
          children: [
            Icon(Icons.system_update_rounded,
                color: AppTheme.primary, size: 22),
            SizedBox(width: 10),
            Expanded(child: Text('Aggiornamento disponibile')),
          ],
        ),
        content: _UpdateBody(info: info, download: download),
        actions: [
          DialogActionButton(
            label: 'Ignora questa versione',
            onPressed: () {
              service.dismiss(info.latestVersion);
              Navigator.of(dialogCtx).pop();
            },
          ),
          DialogActionButton(
            label: 'Più tardi',
            primary: !download,
            autofocus: !download,
            onPressed: () => Navigator.of(dialogCtx).pop(),
          ),
          if (download)
            DialogActionButton(
              label: 'Scarica',
              primary: true,
              autofocus: true,
              onPressed: () {
                Navigator.of(dialogCtx).pop();
                launchUrl(Uri.parse(updateDownloadUrl(info)),
                        mode: LaunchMode.externalApplication)
                    .catchError((_) => false);
              },
            ),
        ],
      ),
    ),
  );
}

/// Where "Scarica" goes: on Windows the installer of the new version, else
/// (or without one) the release page.
String updateDownloadUrl(UpdateInfo info, {TargetPlatform? platform}) {
  if ((platform ?? defaultTargetPlatform) == TargetPlatform.windows) {
    final setup = info.assetEndingWith('-windows-x64-setup.exe');
    if (setup != null) return setup;
  }
  return info.releaseUrl;
}

/// How this install gets the new version.
String _howToUpdate(bool download) {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      return 'Scarica il nuovo installer e aprilo: aggiorna Pileus '
          'mantenendo profili e impostazioni.';
    case TargetPlatform.linux:
      return 'Con il Flatpak: «flatpak update» (o il tuo gestore software). '
          'Altrimenti scarica il nuovo archivio dalla pagina della versione.';
    default:
      return download
          ? 'Aggiorna da Obtainium, oppure scarica il nuovo APK dalla '
              'pagina della versione.'
          : 'Aggiorna dal gestore che usi per il sideload (es. Obtainium su '
              'Android).';
  }
}

class _UpdateBody extends StatelessWidget {
  final UpdateInfo info;
  final bool download;
  const _UpdateBody({required this.info, required this.download});

  @override
  Widget build(BuildContext context) {
    final notes = info.releaseNotes.isEmpty
        ? null
        : info.releaseNotes
            .split('\n')
            .map((l) => l.trimRight())
            .where((l) => l.isNotEmpty)
            .take(8)
            .join('\n');

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: AppScale.space(context, 520)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            info.isPrerelease
                ? '${info.releaseName}  ·  beta'
                : info.releaseName,
            style: const TextStyle(
                color: AppTheme.textHigh, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'Nuova versione ${info.latestVersion} — hai la ${info.currentVersion}.',
            style: const TextStyle(color: AppTheme.textMid),
          ),
          if (notes != null) ...[
            const SizedBox(height: 12),
            Text('Novità',
                style: TextStyle(
                    color: AppTheme.textLow,
                    fontSize: AppScale.caption(context),
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2)),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints:
                  BoxConstraints(maxHeight: AppScale.space(context, 220)),
              child: SingleChildScrollView(
                child: Text(notes,
                    style: TextStyle(
                        color: AppTheme.textMid,
                        fontSize: AppScale.caption(context),
                        height: 1.5)),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Text(
            _howToUpdate(download),
            style: TextStyle(
                color: AppTheme.textLow, fontSize: AppScale.caption(context)),
          ),
        ],
      ),
    );
  }
}
