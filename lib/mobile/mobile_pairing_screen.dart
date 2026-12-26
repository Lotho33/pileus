import 'dart:async';

// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/di/injection.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/auth/bloc/auth_event.dart';
import '../features/auth/bloc/auth_state.dart';
import '../features/auth/friendly_error.dart';
import '../shared/utils/upper_case_text_formatter.dart';

/// Mobile device pairing: the short-lived code from the Mycelium admin
/// dashboard, typed with the system keyboard.
class MobilePairingScreen extends StatefulWidget {
  const MobilePairingScreen({super.key});

  @override
  State<MobilePairingScreen> createState() => _MobilePairingScreenState();
}

class _MobilePairingScreenState extends State<MobilePairingScreen> {
  final _ctrl = TextEditingController();
  bool _busy = false;
  String? _error;
  // The pairing RPC is only bounded by AuthGrpcClient's 20 s deadline, so
  // against a server that accepts the connection and never answers the
  // «Conferma» button is a silent spinner for that whole window. Say
  // something after a few seconds — and point at the escape the screen
  // already offers — instead of leaving the user with nothing to read.
  static const _slowPairing = Duration(seconds: 6);
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void dispose() {
    _slowTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final code = _ctrl.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _slow = false;
    });
    _slowTimer?.cancel();
    _slowTimer = Timer(_slowPairing, () {
      if (!mounted || !_busy) return;
      setState(() => _slow = true);
    });
    getIt<AuthBloc>().add(AuthenticateDeviceEvent(code));
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<AuthBloc, AuthState>(
      bloc: getIt<AuthBloc>(),
      listener: (context, state) {
        if (state is AuthError) {
          _slowTimer?.cancel();
          setState(() {
            _busy = false;
            _slow = false;
            _error = friendlyPairingErrorMessage(state.message);
          });
        }
      },
      child: Scaffold(
        backgroundColor: AppTheme.bg,
        appBar: AppBar(
          backgroundColor: AppTheme.bg,
          title: const Text('Abbina il dispositivo'),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Genera un codice di abbinamento dalla dashboard admin di '
                  'Mycelium e inseriscilo qui.',
                  style: TextStyle(color: AppTheme.textMid),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _ctrl,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  // Up from the implicit unbounded length, and actually
                  // enforced — see UpperCaseTextFormatter's own doc for why
                  // TextCapitalization alone isn't enough. 16:
                  // the demo instance store reviewers connect to uses a
                  // longer static code, not the usual short rotating one.
                  inputFormatters: const [UpperCaseTextFormatter()],
                  maxLength: 16,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) {
                    if (!_busy) _submit();
                  },
                  decoration: InputDecoration(
                    hintText: 'Codice di abbinamento',
                    errorText: _error,
                    prefixIcon: const Icon(Icons.vpn_key_outlined),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Conferma'),
                ),
                const SizedBox(height: 8),
                if (_busy && _slow)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Il server non risponde: l\'operazione è ancora in corso, '
                      'oppure usa «Cambia server».',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppTheme.textMid, fontSize: 13),
                    ),
                  ),
                TextButton(
                  onPressed: () =>
                      getIt<AuthBloc>().add(const ChangeServerEvent()),
                  child: const Text('Cambia server'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
