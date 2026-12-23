// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import '../../../core/theme/app_scale.dart';

import '../../../core/theme/app_theme.dart';
import '../on_screen_keyboard.dart';
import '../on_screen_text_display.dart';
import '../tv_focusable.dart';
import 'dialog_action_button.dart';

/// Simple text-input dialog (rename, avatar URL, ...). Returns the trimmed
/// value, or null if cancelled / left empty.
///
/// Pairs the field with OnScreenKeyboard — it used to be a bare TextField
/// with no D-pad-native way to type into it at all, blocking "Rinomina
/// profilo" and "URL avatar" entirely for a remote-control user.
///
/// The `controller` / `FocusNode` live on a real State ([_SettingsTextInput],
/// below), NOT as function-scoped locals disposed right after
/// `await showDialog`. That old shape disposed the controller a frame or two
/// before the dialog's exit transition finished painting, so the still-
/// mounted `EditableText` rebuilt against a disposed controller and threw
/// ("A TextEditingController was used after being disposed") — a red screen
/// for the duration of the fade-out. Tying disposal to the widget's own
/// lifecycle removes that race entirely.
Future<String?> showSettingsTextInputDialog(
  BuildContext context, {
  required String title,
  String initialValue = '',
  String? hintText,
  String? message,
  bool obscureText = false,
  bool allowEmpty = false,
}) async {
  final result = await showDialog<String>(
    animationStyle: AppScale.dialogAnimation,
    context: context,
    barrierColor: Colors.black54,
    builder: (dialogCtx) => _SettingsTextInput(
      title: title,
      initialValue: initialValue,
      hintText: hintText,
      message: message,
      obscureText: obscureText,
      allowEmpty: allowEmpty,
    ),
  );
  // allowEmpty: '' is an answer (clear the value), only null is a cancel.
  if (allowEmpty) return result;
  return (result != null && result.isNotEmpty) ? result : null;
}

class _SettingsTextInput extends StatefulWidget {
  final String title;
  final String initialValue;
  final String? hintText;
  final String? message;
  final bool obscureText;
  final bool allowEmpty;
  const _SettingsTextInput({
    required this.title,
    required this.initialValue,
    this.hintText,
    this.message,
    this.obscureText = false,
    this.allowEmpty = false,
  });

  @override
  State<_SettingsTextInput> createState() => _SettingsTextInputState();
}

class _SettingsTextInputState extends State<_SettingsTextInput> {
  late final _controller = TextEditingController(text: widget.initialValue);
  final _fieldFn = FocusNode();
  final _keyboardKey = GlobalKey<OnScreenKeyboardState>();
  // The keyboard swallows arrow-down on its last row (OnScreenKeyboard's
  // onNavigateDown is the only way out of it), so without these the
  // Annulla/Salva row below was unreachable with the remote and the dialog
  // could only be left via Esc/Back or by guessing the keyboard's "Invio"
  // key — same wiring as profile_pin_dialog.dart's rename dialog.
  final _cancelFn = FocusNode();
  final _saveFn = FocusNode();
  // Was: "Salva" with an empty field just closed the dialog like "Annulla"
  // (both ended up popping null) — the user got zero feedback that nothing
  // was saved. Now an empty save is refused with an inline message instead
  // of silently closing.
  String? _error;

  @override
  void initState() {
    super.initState();
    // The keyboard's first key isn't in the tree on this same frame — hand
    // focus to it on the next one (same idiom as the search bar).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyboardKey.currentState?.firstFocusNode.requestFocus();
    });
    // A controller listener rather than TextField.onChanged: the field is
    // readOnly (input comes from OnScreenKeyboard mutating _controller
    // directly, see below), and this reacts to that the same way.
    _controller.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    if (_error != null && _controller.text.trim().isNotEmpty) {
      setState(() => _error = null);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _fieldFn.dispose();
    _cancelFn.dispose();
    _saveFn.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _pop([String? value]) => Navigator.of(context).pop(value);

  void _save() {
    final v = _controller.text.trim();
    if (v.isEmpty && !widget.allowEmpty) {
      setState(() => _error = 'Inserisci un testo.');
      return;
    }
    _pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      canRequestFocus: false,
      onEsc: () => _pop(),
      builder: (context, _) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(widget.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.message != null) ...[
              Text(
                widget.message!,
                style: const TextStyle(color: AppTheme.textMid, fontSize: 13),
              ),
              const SizedBox(height: 10),
            ],
            // Ancestor-only catcher — EditableText only binds left/right
            // (caret) itself, so arrowDown is free to bubble up here and
            // hand off to the on-screen keyboard below.
            TvFocusable(
              canRequestFocus: false,
              onDown: () =>
                  _keyboardKey.currentState?.firstFocusNode.requestFocus(),
              builder: (context, _) => OnScreenTextDisplay(
                controller: _controller,
                focusNode: _fieldFn,
                hintText: widget.hintText,
                obscureText: widget.obscureText,
                hintStyle: const TextStyle(color: AppTheme.textLow),
                style: const TextStyle(color: Colors.white),
                fillColor: AppTheme.bg,
                borderColor: AppTheme.border,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
            ],
            const SizedBox(height: 14),
            OnScreenKeyboard(
              key: _keyboardKey,
              controller: _controller,
              onSubmit: _save,
              onNavigateUp: () => _fieldFn.requestFocus(),
              onNavigateDown: () => _cancelFn.requestFocus(),
            ),
          ],
        ),
        actions: [
          DialogActionButton(
            label: 'Annulla',
            focusNode: _cancelFn,
            onPressed: () => _pop(),
            onRight: () => _saveFn.requestFocus(),
          ),
          DialogActionButton(
            label: 'Salva',
            primary: true,
            focusNode: _saveFn,
            onPressed: _save,
            onLeft: () => _cancelFn.requestFocus(),
          ),
        ],
      ),
    );
  }
}
