// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// A page made for a phone, in the middle of the window.
class DesktopNarrowPage extends StatelessWidget {
  final Widget child;
  const DesktopNarrowPage({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: AppTheme.bg,
        child: Center(
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720), child: child),
        ),
      );
}
