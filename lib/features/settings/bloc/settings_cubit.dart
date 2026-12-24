// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../data/settings_repository.dart';
import 'settings_state.dart';

class SettingsCubit extends Cubit<SettingsState> {
  final SettingsRepository _repo;

  SettingsCubit(this._repo) : super(const SettingsInitial());

  void load() {
    emit(SettingsLoaded(SettingsData(
      subtitleFontSize: _repo.getSubtitleFontSize(),
      subtitleColor: _repo.getSubtitleColor(),
      subtitleBgEnabled: _repo.getSubtitleBgEnabled(),
      subtitleBottomPadding: _repo.getSubtitleBottomPadding(),
    )));
  }

  SettingsData? get _current {
    final s = state;
    return s is SettingsLoaded ? s.data : null;
  }

  /// Steps are taken from the current state and emitted before the write is
  /// awaited: a held D-pad key sends several Left/Right before the next frame,
  /// and a step computed from the value the build captured would repeat the
  /// same increment instead of adding to the one already taken.
  Future<void> stepSubtitleFontSize(double delta) async {
    final cur = _current;
    if (cur == null) return;
    final v = (cur.subtitleFontSize + delta).clamp(16, 64).toDouble();
    emit(SettingsLoaded(SettingsData(
      subtitleFontSize: v,
      subtitleColor: cur.subtitleColor,
      subtitleBgEnabled: cur.subtitleBgEnabled,
      subtitleBottomPadding: cur.subtitleBottomPadding,
    )));
    await _repo.setSubtitleFontSize(v);
  }

  Future<void> updateSubtitleColor(Color v) async {
    final cur = _current;
    if (cur == null) return;
    await _repo.setSubtitleColor(v);
    emit(SettingsLoaded(SettingsData(
      subtitleFontSize: cur.subtitleFontSize,
      subtitleColor: v,
      subtitleBgEnabled: cur.subtitleBgEnabled,
      subtitleBottomPadding: cur.subtitleBottomPadding,
    )));
  }

  Future<void> updateSubtitleBgEnabled(bool v) async {
    final cur = _current;
    if (cur == null) return;
    await _repo.setSubtitleBgEnabled(v);
    emit(SettingsLoaded(SettingsData(
      subtitleFontSize: cur.subtitleFontSize,
      subtitleColor: cur.subtitleColor,
      subtitleBgEnabled: v,
      subtitleBottomPadding: cur.subtitleBottomPadding,
    )));
  }

  Future<void> stepSubtitleBottomPadding(double delta) async {
    final cur = _current;
    if (cur == null) return;
    final v = (cur.subtitleBottomPadding + delta).clamp(0, 300).toDouble();
    emit(SettingsLoaded(SettingsData(
      subtitleFontSize: cur.subtitleFontSize,
      subtitleColor: cur.subtitleColor,
      subtitleBgEnabled: cur.subtitleBgEnabled,
      subtitleBottomPadding: v,
    )));
    await _repo.setSubtitleBottomPadding(v);
  }
}
