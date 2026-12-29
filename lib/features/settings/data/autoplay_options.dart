/// The choices of the profile's "autoplay" block (ProfilePrefs.autoplay):
/// `{"skipIntroSec": n, "nextEpisodeSec": n}`, the same contract in every
/// Pileus app. null is the factory behaviour, written as no key at all.
library;

/// «Salta la sigla da solo»: null = No, 0 = Subito, n = after n seconds.
const kSkipIntroOptions = <int?>[null, 0, 3, 5, 10];

/// «Prossimo episodio»: null = Automatico (kOutroCountdownSec in the ending,
/// the last kNextEpisodeBannerWindowSec of the file).
const kNextEpisodeOptions = <int?>[null, 5, 10, 20, 30, kNextEpisodeNever];

/// «Mai da solo»: the next episode is offered, never started.
const kNextEpisodeNever = -1;

const kSkipIntroTitle = 'Salta la sigla da solo';
const kSkipIntroCaption =
    'Sigla iniziale e riassunto, quando se ne conoscono i tempi. Indietro '
    'ferma il conto. Vale per questo profilo, su tutti i dispositivi.';
const kNextEpisodeTitle = 'Prossimo episodio';
const kNextEpisodeCaption =
    'Quando parte da solo, dalla sigla finale o alla fine. Vale per questo '
    'profilo, su tutti i dispositivi.';

String skipIntroOptionLabel(int? v) => switch (v) {
      null => 'No',
      0 => 'Subito',
      _ => 'Dopo $v secondi',
    };

String nextEpisodeOptionLabel(int? v) => switch (v) {
      null => 'Automatico',
      kNextEpisodeNever => 'Mai da solo',
      _ => 'Dopo $v secondi',
    };

/// [raw] when it is one of [options], else null (the factory behaviour).
int? autoplayOption(Object? raw, List<int?> options) =>
    raw is num && options.contains(raw) ? raw.toInt() : null;
