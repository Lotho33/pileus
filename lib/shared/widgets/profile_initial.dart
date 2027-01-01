// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../features/auth/presentation/profile_selection_screen.dart'
    show profileAccentIndex;

/// A profile with no picture: the name's initial on the profile's accent
/// (same colour as on the TV and Vega), never an empty square.
class ProfileInitial extends StatelessWidget {
  final String name;
  final double size;
  const ProfileInitial({super.key, required this.name, required this.size});

  @override
  Widget build(BuildContext context) {
    const colors = [
      Color(0xFF7C6AF7),
      Color(0xFF4FC3F7),
      Color(0xFFE040FB),
      Color(0xFF26A69A),
      Color(0xFFEF5350),
    ];
    final accent = colors[profileAccentIndex(name, colors.length)];
    final trimmed = name.trim();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.8),
            accent.withValues(alpha: 0.3),
          ],
        ),
      ),
      child: Center(
        child: Text(
          trimmed.isNotEmpty ? trimmed.characters.first.toUpperCase() : '?',
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.42,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
