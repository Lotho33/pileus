// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_scale.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/settings/dialog_action_button.dart';
import '../../../../shared/widgets/tv_focusable.dart';
import '../../bloc/auth_bloc.dart';
import '../../bloc/auth_event.dart';

/// Asks first, with the focus on «Annulla»: changing server wipes the cached
/// host + TLS pin + device pairing (AuthBloc.forgetServer) and drops back to
/// server discovery — navigation is handled by the
/// app-wide listener in main.dart, not here.
Future<void> showChangeServerDialog(BuildContext context) async {
  final authBloc = context.read<AuthBloc>();
  await showDialog<void>(
    animationStyle: AppScale.dialogAnimation,
    context: context,
    barrierColor: Colors.black54,
    builder: (dialogCtx) => TvFocusable(
      canRequestFocus: false,
      onEsc: () => Navigator.of(dialogCtx).pop(),
      builder: (context, _) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Cambiare server?'),
        content: const Text(
          'Tornerai alla ricerca del server. Dovrai abbinare di nuovo questo '
          'dispositivo al nuovo server.',
          style: TextStyle(color: AppTheme.textMid),
        ),
        actions: [
          DialogActionButton(
            label: 'Annulla',
            autofocus: true,
            onPressed: () => Navigator.of(dialogCtx).pop(),
          ),
          DialogActionButton(
            label: 'Cambia server',
            primary: true,
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              authBloc.add(const ChangeServerEvent());
            },
          ),
        ],
      ),
    ),
  );
}
