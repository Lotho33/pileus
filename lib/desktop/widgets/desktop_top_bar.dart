// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/di/injection.dart';
import '../../core/grpc/auth_interceptor.dart';
import '../../core/grpc/clients/media_client.dart' hide ContinueWatchingItem;
import '../../core/theme/app_theme.dart';
import '../../core/utils/media_type.dart';
import '../../features/auth/data/auth_repository.dart';
import '../../features/media/plugin_kinds.dart';
import '../../features/media/presentation/widgets/plugin_nav.dart'
    show pluginKindIcon, pluginKindLabels;
import '../../shared/widgets/profile_avatar.dart';
import 'desktop_nav_rail.dart' show DesktopSection;

/// The top of the computer app: the kinds of plugin the server has in the
/// middle, the pages that belong to none of them as icons at the right. The
/// one on screen is lit.
class DesktopTopBar extends StatelessWidget {
  static const height = 76.0;

  /// Where the logo starts, and under it the plugins' icons, or the page.
  static const edge = 32.0;

  final DesktopSection section;
  final ValueChanged<DesktopSection> onSection;
  final List<PluginInfo> plugins;
  final PluginInfo? active;
  final ValueChanged<MediaKind> onKind;
  final VoidCallback onProfile;

  const DesktopTopBar({
    super.key,
    required this.section,
    required this.onSection,
    required this.plugins,
    required this.active,
    required this.onKind,
    required this.onProfile,
  });

  static const _pages = [
    (Icons.search_rounded, 'Cerca', DesktopSection.search),
    (Icons.bookmark_border_rounded, 'La mia lista', DesktopSection.myList),
    (Icons.event_outlined, 'Calendario', DesktopSection.calendar),
    (Icons.download_rounded, 'Download', DesktopSection.downloads),
    (Icons.settings_remote_outlined, 'Telecomando', DesktopSection.remote),
    (Icons.settings_outlined, 'Impostazioni', DesktopSection.settings),
  ];

  @override
  Widget build(BuildContext context) {
    final has = {for (final p in plugins) PluginKinds.of(p)};
    // Without plugins there is still a home, that says so.
    if (has.isEmpty) has.add(MediaKind.standard);
    final open = section != DesktopSection.home
        ? null
        : active == null
            ? MediaKind.standard
            : PluginKinds.of(active!);
    return RepaintBoundary(
      child: FocusTraversalGroup(
        child: Container(
          height: height,
          color: AppTheme.bg,
          // The picture of the profile ends where the page does.
          padding: const EdgeInsets.only(left: edge, right: edge - 5),
          // The middle stays in the middle while there is room, then makes
          // way for the icons.
          child: NavigationToolbar(
            leading: Center(
              widthFactor: 1,
              child: SvgPicture.asset(
                'assets/branding/pileus_wordmark.svg',
                height: 34,
                semanticsLabel: 'Pileus',
                colorFilter:
                    const ColorFilter.mode(AppTheme.textHigh, BlendMode.srcIn),
              ),
            ),
            middle: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
                for (final (kind, label) in pluginKindLabels)
                  if (has.contains(kind))
                    _Kind(
                        icon: pluginKindIcon(kind),
                        label: label,
                        selected: kind == open,
                        onTap: () => onKind(kind)),
              ]),
            ),
            trailing:
                Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: [
              for (final (icon, label, page) in _pages)
                _Round(
                    label: label,
                    selected: section == page,
                    onTap: () => onSection(page),
                    child: Icon(icon,
                        size: 21,
                        color: section == page
                            ? AppTheme.bg
                            : const Color(0xFFC9C9DA))),
              _Round(
                  label: 'Profilo',
                  onTap: onProfile,
                  child: const ClipOval(child: _Me())),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Kind extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _Kind(
      {required this.icon,
      required this.label,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final ink = selected ? AppTheme.bg : const Color(0xFFC9C9DA);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? AppTheme.textHigh : AppTheme.surface2,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.fromLTRB(18, 0, 20, 0),
            child: Row(mainAxisSize: MainAxisSize.min, spacing: 9, children: [
              Icon(icon, size: 19, color: ink),
              Text(label,
                  style: TextStyle(
                      color: ink, fontSize: 15, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Round extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  const _Round(
      {required this.label,
      required this.onTap,
      required this.child,
      this.selected = false});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Semantics(
          label: label,
          selected: selected,
          button: true,
          child: Material(
            color: selected ? AppTheme.textHigh : Colors.transparent,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child:
                  SizedBox.square(dimension: 40, child: Center(child: child)),
            ),
          ),
        ),
      );
}

/// The picture or the initial of the profile in use.
class _Me extends StatefulWidget {
  const _Me();

  @override
  State<_Me> createState() => _MeState();
}

class _MeState extends State<_Me> {
  String _name = '', _url = '';

  @override
  void initState() {
    super.initState();
    AuthRepository.profilesSaved.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    AuthRepository.profilesSaved.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final id = getIt<AuthInterceptor>().profileId;
    final all = await getIt<AuthRepository>().getLocalProfiles();
    final me = all.where((p) => p.profileId == id).firstOrNull;
    if (!mounted || me == null) return;
    setState(() {
      _name = me.profileName;
      _url = me.avatarUrl;
    });
  }

  @override
  Widget build(BuildContext context) => _name.isEmpty && _url.isEmpty
      ? const SizedBox.square(
          dimension: 30,
          child: Icon(Icons.person_outline_rounded,
              size: 22, color: Color(0xFFC9C9DA)))
      // What it is, is said by the button: not the initial too.
      : ExcludeSemantics(
          child: ProfileAvatar(url: _url, name: _name, size: 30));
}
