import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import '../../core/theme/app_scale.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets/settings/dialog_action_button.dart';
import '../../shared/widgets/tv_focusable.dart';

// The TV side of the remote control's profile rule (mycelium "Remote
// control" → "Profiles"): a phone on another profile asks to drive this TV;
// the TV shows who and answers with AnswerRemoteAccess within 60 s. Left
// unanswered, the dialog closes by itself and the phone falls back to
// LOCKED when its request expires. It never pauses the player under it.

/// How long the request stays on screen: the server's own window.
const remoteAccessTimeout = Duration(seconds: 60);

/// The phones whose request is on screen now: one dialog per phone.
final _open = <String>{};

/// Shows [c]'s access request over whatever is on screen and answers it.
/// No-op for a phone whose request is already showing.
Future<void> showRemoteAccessRequest(
    BuildContext context, RemoteCommand c) async {
  final from = c.fromDeviceId;
  if (from.isEmpty || !_open.add(from)) return;
  try {
    final allow = await showDialog<bool>(
      animationStyle: AppScale.dialogAnimation,
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => RemoteAccessDialog(
        message:
            remoteAccessMessage(c.fromLabel, c.accessRequest.fromProfileName),
      ),
    );
    // null: closed by its timer — no answer, as the contract asks.
    if (allow == null) return;
    await getIt<MediaGrpcClient>().answerRemoteAccess(from, allow);
  } catch (_) {
    // Too late (FAILED_PRECONDITION) or offline: the phone's request
    // expires on the server by itself.
  } finally {
    _open.remove(from);
  }
}

/// "`label` (`profile`) vuole usare il telecomando".
String remoteAccessMessage(String label, String profile) {
  final who = label.trim().isEmpty ? 'Un telefono' : label.trim();
  final p = profile.trim();
  return p.isEmpty
      ? '$who vuole usare il telecomando'
      : '$who ($p) vuole usare il telecomando';
}

/// Consenti / Rifiuta, Rifiuta focused: pops true / false, or null when
/// [timeout] runs out. Back counts as Rifiuta.
class RemoteAccessDialog extends StatefulWidget {
  final String message;
  final Duration timeout;

  const RemoteAccessDialog({
    super.key,
    required this.message,
    this.timeout = remoteAccessTimeout,
  });

  @override
  State<RemoteAccessDialog> createState() => _RemoteAccessDialogState();
}

class _RemoteAccessDialogState extends State<RemoteAccessDialog> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.timeout, () {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _answer(bool allow) {
    _timer?.cancel();
    Navigator.of(context).pop(allow);
  }

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => _answer(false),
      builder: (context, _) => AlertDialog(
        backgroundColor: AppTheme.surface,
        icon: const Icon(Icons.settings_remote_rounded,
            color: AppTheme.primary, size: 32),
        title: const Text('Telecomando'),
        content: Text(widget.message),
        actions: [
          DialogActionButton(
            label: 'Consenti',
            primary: true,
            onPressed: () => _answer(true),
          ),
          DialogActionButton(
            label: 'Rifiuta',
            autofocus: true,
            onPressed: () => _answer(false),
          ),
        ],
      ),
    );
  }
}
