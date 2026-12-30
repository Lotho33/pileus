import '../../core/di/injection.dart';
import 'data/media_repository.dart';

/// What the home says when it has no plugin to show. Shared by the TV, phone
/// and desktop homes.
class NoPluginsText {
  final String title;
  final String message;

  /// The server does have plugins, but this profile hides them all: asking the
  /// server again changes nothing, the way out is the settings page.
  final bool allHidden;

  const NoPluginsText._(this.title, this.message, this.allHidden);

  static const none = NoPluginsText._(
    'Nessun plugin installato',
    'I plugin si installano dalla dashboard di Mycelium, nel browser. '
        'Appena ce n\'è uno, la home compare da sola.',
    false,
  );

  static const hidden = NoPluginsText._(
    'Tutti i plugin sono nascosti',
    'Questo profilo li ha nascosti tutti: per rivederli, '
        'riattivali da Impostazioni → Plugin.',
    true,
  );

  static NoPluginsText current() =>
      getIt<MediaRepository>().serverHasPlugins ? hidden : none;
}
