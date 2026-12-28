# Animazioni — interruttore unico per l'interfaccia TV

> Aggiornamento: l'etichetta non dice più «(BETA)» e su Android TV le animazioni
> partono accese (spente nel browser della TV e nell'interfaccia TV su desktop).
> Con «Hardware modesto» restano solo gli scorrimenti: dissolvenze, ingrandimenti
> e transizioni passano da `AppScale.motion`, `motionDuration` è per ciò che
> scorre (lo controlla `test/core/low_power_motion_test.dart`). Il resto del
> documento descrive la prima versione.

Funzione nuova richiesta dal proprietario: **tutte** le animazioni dell'interfaccia
devono poter essere disattivate da un unico interruttore, pensata per le build
Android TV / TV-web dove «le animazioni non sono ancora rifinite».

## Il punto centrale

`lib/core/motion.dart` (nuovo) espone tre cose:

```dart
bool uiAnimations = true;                       // lo switch, in memoria
Duration motionDuration(Duration d);            // d, o Duration.zero se spento
Future<void> motionScrollTo(ScrollPosition p, double to, {...});
```

`uiAnimations` è una variabile di modulo (non un `InheritedWidget`/provider)
per la stessa ragione per cui `lowPowerUi` e `tvUi` lo sono in
`lib/core/perf_profile.dart`: ~90 widget foglia la leggono e propagarla via
`BuildContext` avrebbe richiesto un refactor enorme. Lo stato è comunque
**persistent e per dispositivo**.

Perché `motionScrollTo` esiste: `AnimationController`, `AnimatedOpacity`,
`AnimatedSwitcher`, `AnimatedContainer`, `FadeTransition`, `TweenAnimationBuilder`
e `Scrollable.ensureVisible` con `Duration.zero` **snap** subito al valore
finale (`simulationDuration == Duration.zero` → nessun Ticker), quindi
`motionDuration()` basta. Invece `ScrollPosition.animateTo(..., duration:
Duration.zero)` **lancia in debug**: `DrivenScrollActivity` ha
`assert(duration > Duration.zero)` (`/opt/flutter/packages/flutter/lib/src/widgets/scroll_activity.dart:703`).
Gli 7 scorrimenti animati di righe/carousel/usi quindi `motionScrollTo`, che
con lo switch spento chiama `jumpTo`.

## Dove vive l'interruttore

| cosa | file |
|---|---|
| flag + helper | `lib/core/motion.dart` (nuovo) |
| persistenza per dispositivo, chiave `settings.uiAnimations`, default `!tvUi` | `lib/features/settings/data/settings_repository.dart` |
| row «Animazioni (BETA)» nella sezione **Interfaccia** di Preferenze | `lib/features/settings/presentation/preferences_screen.dart` |
| lettura all'avvio | `lib/main.dart`, `lib/main_web_tv.dart` (dopo `tvUi = true`), `lib/main_mobile.dart`, `lib/main_desktop.dart`, `lib/main_web.dart` |

- Su build TV (`tvUi == true`) parte **spento**; su telefono/desktop/web parte **acceso**.
- La sezione è **Interfaccia** (nuova) e non «Avanzate»: quella è nascosta nelle
  build web, e il TV-web è uno dei due target.
- Il valore è *device-level*, non per-profilo: riguarda cosa quel device sa
  disegnare con fluidità, come `lowPowerUi`.
- Lo switch è ortogonale a `lowPowerUi` («Hardware modesto»): i due si sommano
  (`instant = lowPowerUi || !uiAnimations` in `app_router.dart`).

## Leve

1. **`motionDuration(...)`** — 129 punti (sezione A) + 4 `fadeInDuration` di poster.
2. **`AppScale.focusDuration`** (`lib/core/theme/app_scale.dart`) — convertito da
   `const` a getter che passa da `motionDuration`. Copre i **28** siti di
   scale/border del focus (sezione C) senza toccarli: è il singolo punto di
   leva per tutte le card focusabili TV.
3. **`motionScrollTo(...)`** — 7 punti (sezione B).
4. **Transizioni di pagina** — `lib/core/router/app_router.dart` `_fadePage`:
   con lo switch spento `transitionDuration`/`reverseTransitionDuration` a zero
   e `transitionsBuilder` che restituisce `child` nudo (niente `FadeTransition`).
5. **Controller a durata propria** — `splash_screen.dart` (`_ctrl` e `_kCloseDuration`)
   e `plugin_page.dart` (il mark di sync che gira, neutralizzato con
   `animate: uiAnimations`, così il controller non viene nemmeno avviato).

## Verifiche

- `timeout 900 flutter test` → **728 test, "All tests passed!", EXIT=0** (run
  ripetuta tre volte: dopo i ritocchi a `plugin_page.dart`/`splash_screen.dart`
  e una terza volta dopo gli ultimi 5 `fadeInDuration`/`AnimatedContainer`).
  Nessun test bloccato.
- `flutter analyze` su tutti i file modificati + i 3 file di test nuovi →
  **No issues found!** (nessun problema nuovo).
- `dart format` sui file modificati. Unica eccezione:
  `lib/features/media/presentation/widgets/series_page_layout/episode_popup.dart`
  **non** è formattato a HEAD (il formatter lo riscrive in ~40 punti non
  legati al mio cambio e, spezzando `if (_timedOut) setState(...);`, introduce
  un lint `curly_braces_in_flow_control_structures` nuovo). Ho quindi lasciato il
  file con il solo mio hunk (3+/2-) e `flutter analyze` resta pulito.

## Test nuovi (`test/`, tutti `*_fix_test.dart`)

| file | cosa prova |
|---|---|
| `test/core/motion_fix_test.dart` | `motionDuration` passthrough/zero; `AppScale.focusDuration` 150 ms vs zero; un `TweenAnimationBuilder` arriva al valore finale **in un solo frame** quando spento e fa eased quando acceso; `motionScrollTo` salta a 300 subito quando spento (nessun assert `DrivenScrollActivity`) e scivola quando acceso |
| `test/features/settings/data/ui_animations_fix_test.dart` | default `true` con `tvUi=false`, `false` con `tvUi=true`; il valore salvato vince sul default in entrambe le direzioni; chiave `settings.uiAnimations` senza suffisso di profilo, sopravvive a un riavvio |
| `test/features/settings/presentation/animations_toggle_fix_test.dart` | la row esiste e mostra lo stato salvato su build TV; spegnerla porta `uiAnimations=false`, `AppScale.focusDuration==Duration.zero` e persiste `false`; riaccenderla ripristina tutto |
---

# Inventario completo: ogni animazione trovata con grep, e se ora è coperta

Conteggi su `lib/` (escluso `core/motion.dart`): 129 `motionDuration`, 7 `motionScrollTo`, 28 `AppScale.focusDuration`, 3 `AnimationController`, 11 widget a transizione pilotati da un `Animation`, 93 widget impliciti (`AnimatedOpacity`/`AnimatedSwitcher`/`AnimatedContainer`/`TweenAnimationBuilder`/...) di cui **0** che si fidino della durata di default di Flutter, 60 `SnackBar(...)`, 84 `Timer(`/`Future.delayed`.

### A. Durate avvolte in `motionDuration()` (129 punti)
| file:riga | cosa |
|---|---|
| `lib/mobile/mobile_home_screen.dart:852` | `fadeInDuration: motionDuration(` |
| `lib/mobile/mobile_playback_screen.dart:1462` | `duration: motionDuration(` |
| `lib/mobile/mobile_profiles_screen.dart:254` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/mobile/widgets/mobile_poster_card.dart:73` | `fadeInDuration: motionDuration(` |
| `lib/mobile/widgets/press_scale.dart:55` | `duration: motionDuration(const Duration(milliseconds: 110)),` |
| `lib/desktop/desktop_details_screen.dart:1307` | `duration: motionDuration(const Duration(milliseconds: 130)),` |
| `lib/desktop/desktop_home_screen.dart:512` | `duration: motionDuration(const Duration(milliseconds: 130)),` |
| `lib/desktop/desktop_playback_screen.dart:1192` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/desktop/desktop_playback_screen.dart:1203` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/desktop/desktop_playback_screen.dart:1214` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/desktop/desktop_playback_screen.dart:1233` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/desktop/desktop_playback_screen.dart:1263` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/desktop/desktop_profiles_screen.dart:196` | `duration: motionDuration(const Duration(milliseconds: 130)),` |
| `lib/desktop/widgets/desktop_card.dart:118` | `duration: motionDuration(const Duration(milliseconds: 130)),` |
| `lib/desktop/widgets/desktop_card.dart:151` | `fadeInDuration: motionDuration(` |
| `lib/desktop/widgets/desktop_card.dart:175` | `duration: motionDuration(` |
| `lib/desktop/widgets/media_row.dart:76` | `duration: motionDuration(const Duration(milliseconds: 280)),` |
| `lib/desktop/widgets/media_row.dart:164` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/web/web_playback_screen.dart:1758` | `duration: motionDuration(const Duration(milliseconds: 400)),` |
| `lib/core/theme/app_scale.dart:94` | `motionDuration(const Duration(milliseconds: 150));` |
| `lib/features/media/presentation/browse_screen.dart:199` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/browse_screen.dart:319` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/details_screen.dart:111` | `duration: motionDuration(const Duration(milliseconds: 220)),` |
| `lib/features/media/presentation/episode_detail_screen.dart:550` | `fadeInDuration: motionDuration(` |
| `lib/features/media/presentation/episode_detail_screen.dart:817` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/episode_detail_screen.dart:978` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/plugin_settings_screen.dart:289` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/details_actions.dart:26` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/widgets/details_common.dart:43` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/widgets/details_common.dart:144` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/widgets/details_common.dart:231` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/widgets/details_common.dart:421` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/details_common.dart:451` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/details_common.dart:478` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/widgets/details_info_dialog.dart:142` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/details_info_dialog.dart:237` | `motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/widgets/home_hero_background.dart:118` | `fadeInDuration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/home_hero_background.dart:183` | `duration: motionDuration(` |
| `lib/features/media/presentation/widgets/media_details_popup.dart:128` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/media_details_popup.dart:637` | `duration: motionDuration(const Duration(milliseconds: 160)),` |
| `lib/features/media/presentation/widgets/plugin_nav.dart:442` | `duration: motionDuration(const Duration(milliseconds: 200)));` |
| `lib/features/media/presentation/widgets/plugin_nav.dart:455` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/plugin_nav.dart:638` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:387` | `duration: motionDuration(const Duration(milliseconds: 260)),` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:424` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:556` | `duration: motionDuration(` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:779` | `duration: motionDuration(const Duration(milliseconds: 320)),` |
| `lib/features/media/presentation/widgets/quick_search_area/recent_row.dart:89` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/widgets/quick_search_area/see_all_button.dart:38` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/widgets/series_page_layout/episode_popup.dart:326` | `fadeInDuration: motionDuration(` |
| `lib/features/media/presentation/widgets/series_page_layout/episode_tile_row.dart:244` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/widgets/series_page_layout/page.dart:562` | `duration: motionDuration(` |
| `lib/features/media/presentation/widgets/series_page_layout/page.dart:853` | `duration: motionDuration(` |
| `lib/features/media/presentation/widgets/series_page_layout/page.dart:929` | `duration: motionDuration(` |
| `lib/features/media/presentation/widgets/series_page_layout/panels.dart:27` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/widgets/series_page_layout/panels.dart:77` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/series_page_layout/related_carousel.dart:221` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/series_page_layout/related_carousel.dart:480` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/widgets/series_page_layout/related_carousel.dart:498` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/widgets/series_page_layout/related_carousel.dart:529` | `fadeInDuration: motionDuration(` |
| `lib/features/media/presentation/widgets/series_page_layout/season_pill.dart:77` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/widgets/series_page_layout/season_pill.dart:98` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/search_screen/controls.dart:76` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/search_screen/controls.dart:146` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/search_screen/filter_panel.dart:190` | `motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/search_screen/filter_panel.dart:254` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/search_screen/filter_panel.dart:624` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/search_screen/filter_panel.dart:630` | `duration: motionDuration(const Duration(milliseconds: 130)),` |
| `lib/features/media/presentation/search_screen/view.dart:555` | `motionDuration(const Duration(milliseconds: 220)),` |
| `lib/features/media/presentation/details_screen/anime_movie_layout.dart:49` | `fadeInDuration: motionDuration(const Duration(milliseconds: 300)),` |
| `lib/features/media/presentation/details_screen/anime_movie_layout.dart:274` | `fadeInDuration: motionDuration(` |
| `lib/features/media/presentation/details_screen/live_event_layout.dart:153` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/features/media/presentation/details_screen/live_event_layout.dart:364` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/details_screen/live_event_layout.dart:445` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/media/presentation/details_screen/misc_layouts.dart:54` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/details_screen/misc_layouts.dart:132` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/details_screen/movie_layout.dart:46` | `fadeInDuration: motionDuration(const Duration(milliseconds: 300)),` |
| `lib/features/media/presentation/details_screen/movie_layout.dart:334` | `fadeInDuration: motionDuration(` |
| `lib/features/media/presentation/details_screen/watch_button.dart:474` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/media/presentation/home_screen/continue_watching.dart:303` | `duration: motionDuration(const Duration(milliseconds: 260)),` |
| `lib/features/media/presentation/home_screen/continue_watching.dart:600` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/home_screen/home_view.dart:554` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/media/presentation/home_screen/meta_zone.dart:52` | `duration: motionDuration(` |
| `lib/features/media/presentation/home_screen/sections.dart:74` | `duration: motionDuration(lowPowerUi` |
| `lib/features/media/presentation/home_screen/sections.dart:179` | `duration: motionDuration(const Duration(milliseconds: 420)),` |
| `lib/features/media/presentation/home_screen/shell.dart:1046` | `: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/features/media/presentation/home_screen/shell.dart:1440` | `: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/playback_screen/error_overlay.dart:273` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/playback_screen/next_episode_banner.dart:91` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/playback_screen/next_episode_banner.dart:126` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/playback_screen/view.dart:2320` | `motionDuration(const Duration(milliseconds: 400)),` |
| `lib/features/player/presentation/playback_screen/view.dart:2464` | `duration: motionDuration(` |
| `lib/features/player/presentation/widgets/player_info_panel.dart:68` | `duration: motionDuration(const Duration(milliseconds: 160)),` |
| `lib/features/player/presentation/widgets/player_seek_bar.dart:379` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/player/presentation/widgets/player_settings_panel.dart:278` | `duration: motionDuration(const Duration(milliseconds: 160)),` |
| `lib/features/player/presentation/widgets/player_settings_panel.dart:582` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/widgets/player_settings_panel.dart:771` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/features/player/presentation/widgets/player_settings_panel.dart:908` | `motionDuration(const Duration(milliseconds: 100)),` |
| `lib/features/player/presentation/widgets/skip_intro_button.dart:62` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/widgets/skip_intro_button.dart:99` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/features/player/presentation/widgets/player_overlay/live_overlay.dart:552` | `duration: motionDuration(const Duration(milliseconds: 100)),` |
| `lib/features/auth/presentation/device_pairing_screen.dart:316` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/auth/presentation/profile_selection_screen.dart:266` | `duration: motionDuration(const Duration(milliseconds: 350)),` |
| `lib/features/auth/presentation/server_discovery_screen.dart:624` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/auth/presentation/server_discovery_screen.dart:630` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/auth/presentation/server_discovery_screen.dart:687` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/features/auth/presentation/widgets/profile_pin_dialog.dart:295` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/shared/presentation/splash_screen.dart:28` | `motionDuration(const Duration(milliseconds: 380));` |
| `lib/shared/presentation/splash_screen.dart:90` | `vsync: this, duration: motionDuration(_authBloc.splashDuration));` |
| `lib/shared/sdui/blocks/card_carousel_block_view/fixed_carousel.dart:373` | `duration: motionDuration(const Duration(milliseconds: 260)),` |
| `lib/shared/sdui/blocks/card_carousel_block_view/live_row.dart:226` | `duration: motionDuration(const Duration(milliseconds: 220)),` |
| `lib/shared/sdui/blocks/card_carousel_block_view/poster_card.dart:320` | `motionDuration(const Duration(milliseconds: 200)),` |
| `lib/shared/widgets/error_retry_view.dart:213` | `duration: motionDuration(const Duration(milliseconds: 140)),` |
| `lib/shared/widgets/live_event_popup.dart:485` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/shared/widgets/live_event_popup.dart:624` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/shared/widgets/live_event_popup.dart:674` | `duration: motionDuration(const Duration(milliseconds: 110)),` |
| `lib/shared/widgets/media_catalog_card.dart:76` | `duration: motionDuration(const Duration(milliseconds: 250)),` |
| `lib/shared/widgets/media_catalog_card.dart:138` | `fadeInDuration: motionDuration(` |
| `lib/shared/widgets/metrics_dialog.dart:58` | `duration: motionDuration(const Duration(milliseconds: 180)),` |
| `lib/shared/widgets/offline_banner.dart:27` | `duration: motionDuration(const Duration(milliseconds: 250)),` |
| `lib/shared/widgets/on_screen_keyboard.dart:448` | `duration: motionDuration(const Duration(milliseconds: 150)),` |
| `lib/shared/widgets/pileus_spinner.dart:45` | `duration: motionDuration(const Duration(milliseconds: 220)),` |
| `lib/shared/widgets/pileus_spinner.dart:210` | `duration: motionDuration(const Duration(milliseconds: 220)),` |
| `lib/shared/widgets/settings/plugin_reorder_dialog.dart:400` | `duration: motionDuration(const Duration(milliseconds: 160)),` |
| `lib/shared/widgets/settings/settings_card.dart:175` | `duration: motionDuration(const Duration(milliseconds: 100)),` |
| `lib/shared/widgets/settings/settings_nav_row.dart:61` | `duration: motionDuration(const Duration(milliseconds: 200)),` |
| `lib/shared/widgets/settings/subtitle_style_section.dart:226` | `duration: motionDuration(const Duration(milliseconds: 120)),` |
| `lib/shared/widgets/settings/subtitle_style_section.dart:318` | `duration: motionDuration(const Duration(milliseconds: 100)),` |
| `lib/shared/player/player_loading_backdrop.dart:65` | `fadeInDuration: motionDuration(const Duration(milliseconds: 250)),` |

### B. Scorrimenti animati via `motionScrollTo()` (7 punti)
| file:riga | cosa |
|---|---|
| `lib/desktop/widgets/media_row.dart:75` | `motionScrollTo(_c.position, target,` |
| `lib/features/media/presentation/widgets/details_common.dart:420` | `motionScrollTo(_scrollCtrl.position, target,` |
| `lib/features/media/presentation/widgets/details_info_dialog.dart:140` | `motionScrollTo(` |
| `lib/features/media/presentation/widgets/media_details_popup.dart:124` | `motionScrollTo(` |
| `lib/features/player/presentation/widgets/player_info_panel.dart:67` | `motionScrollTo(_scroll.position, to,` |
| `lib/shared/widgets/live_event_popup.dart:623` | `motionScrollTo(_scroll.position, target,` |
| `lib/shared/widgets/metrics_dialog.dart:57` | `motionScrollTo(_scroll.position, to,` |

### C. Focus scale/border via `AppScale.focusDuration` (28 punti)
| file:riga | cosa |
|---|---|
| `lib/features/media/presentation/plugin_settings_screen.dart:591` | `duration: AppScale.focusDuration,` |
| `lib/features/media/presentation/plugin_settings_screen.dart:594` | `duration: AppScale.focusDuration,` |
| `lib/features/media/presentation/home_screen/continue_watching.dart:575` | `duration: AppScale.focusDuration,` |
| `lib/features/player/presentation/widgets/player_overlay/buttons.dart:58` | `duration: AppScale.focusDuration,` |
| `lib/features/player/presentation/widgets/player_overlay/buttons.dart:62` | `duration: AppScale.focusDuration,` |
| `lib/features/player/presentation/widgets/player_overlay/buttons.dart:64` | `duration: AppScale.focusDuration,` |
| `lib/features/auth/presentation/profile_selection_screen.dart:428` | `duration: AppScale.focusDuration,` |
| `lib/features/auth/presentation/profile_selection_screen.dart:439` | `duration: AppScale.focusDuration,` |
| `lib/features/auth/presentation/profile_selection_screen.dart:623` | `duration: AppScale.focusDuration,` |
| `lib/features/auth/presentation/profile_selection_screen.dart:631` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/live_card.dart:184` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/live_card.dart:294` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/load_more_card.dart:155` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/load_more_card.dart:158` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/poster_card.dart:285` | `duration: AppScale.focusDuration,` |
| `lib/shared/sdui/blocks/card_carousel_block_view/poster_card.dart:288` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/media_catalog_card.dart:100` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/media_catalog_card.dart:107` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/on_screen_keyboard.dart:462` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/tv_back_button.dart:35` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/tv_back_button.dart:38` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/dialog_action_button.dart:56` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/plugin_reorder_dialog.dart:266` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/plugin_reorder_dialog.dart:269` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/settings_card.dart:35` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/settings_nav_row.dart:72` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/settings_nav_row.dart:75` | `duration: AppScale.focusDuration,` |
| `lib/shared/widgets/settings/settings_nav_row.dart:104` | `duration: AppScale.focusDuration,` |

### D. `AnimationController` (3 punti)
| file:riga | stato |
|---|---|
| `lib/features/media/presentation/home_screen/plugin_page.dart:135` | `_rotCtrl = AnimationController(` |
| `lib/shared/presentation/splash_screen.dart:89` | `_ctrl = AnimationController(` |
| `lib/shared/presentation/splash_screen.dart:92` | `_closeCtrl = AnimationController(vsync: this, duration: _kCloseDuration);` |

### E. Widget a transizione pilotati da un `Animation` (11 occorrenze)
Non hanno una durata propria: seguono il controller/transizione che gli passi addosso, quindi ogni punto di questa tabella è coperto perché il suo controller (o la `CustomTransitionPage` di `app_router.dart`) è avvolto.

| file:riga | widget |
|---|---|
| `lib/core/router/app_router.dart:58` | `FadeTransition` |
| `lib/features/media/presentation/home_screen/plugin_page.dart:216` | `RotationTransition` |
| `lib/features/media/presentation/home_screen/sections.dart:96` | `FadeTransition` |
| `lib/features/media/presentation/home_screen/shell.dart:1453` | `FadeTransition` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:428` | `FadeTransition` |
| `lib/features/media/presentation/widgets/quick_search_area/area_state.dart:561` | `FadeTransition` |
| `lib/shared/presentation/splash_screen.dart:212` | `FadeTransition` |
| `lib/shared/presentation/splash_screen.dart:214` | `ScaleTransition` |
| `lib/shared/presentation/splash_screen.dart:277` | `FadeTransition` |
| `lib/shared/presentation/splash_screen.dart:279` | `ScaleTransition` |
| `lib/shared/presentation/splash_screen.dart:295` | `FadeTransition` |

### F. Widget impliciti senza `duration:` esplicita (0 su 93)
Nessuno: ogni `AnimatedOpacity|AnimatedSwitcher|AnimatedPositioned` del progetto riceve una durata esplicita, e tutte le esplicite passano da `motionDuration()` (sezioni A/D). Quindi nessuna animazione si fida della durata di default di Flutter.

### G. NON coperto dall'interruttore (e perché)

| file:riga | cosa | perché non è coperto |
|---|---|---|
| `lib/mobile/mobile_home_screen.dart:813` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/mobile/mobile_playback_screen.dart:1746` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/mobile/mobile_shell.dart:63` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/desktop/desktop_home_screen.dart:440` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/desktop/desktop_playback_screen.dart:512` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/web/web_playback_screen.dart:904` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/features/media/presentation/calendar_screen.dart:168` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/features/media/presentation/home_screen/home_view.dart:277` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/features/player/presentation/playback_screen/view.dart:517` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/features/player/presentation/playback_screen/view.dart:2233` | `SnackBar(..., duration: ...)` | quanto resta visibile il messaggio, non un'animazione: azzerarla lo farebbe sparire subito |
| `lib/features/media/presentation/home_screen/plugin_page.dart:135` | `AnimationController` 2 s + `repeat()` (il mark di sync che gira) | la durata non è azzerata, ma il controller non viene mai avviato: il punto d'uso passa `animate: uiAnimations` a `_PluginNotReadyPage`, e con `animate == false` `repeat()` non è chiamato. Coperto di fatto. |

**SnackBar**: 60 punti d'uso in `lib/`. Di questi 10 passano una `duration:` esplicita (tabella sopra) e gli altri 50 usano il default di Flutter. Nessuno è un'animazione dell'interfaccia: è il tempo di vita del messaggio, e azzerarlo lo renderebbe illeggibile. Non toccati.

**`Timer(` / `Future.delayed`: 84 occorrenze.** Sono temporizzazioni di logica (debounce, TTL di cache, timeout gRPC/RPC, watchdog live, backoff di retry, poll, `AuthBloc.splashDuration`), non animazioni: l'interruttore non deve cambiarne nessuna. Un caso limite è `splash_screen.dart:120`, la "pausa" da 220 ms dopo il fade di chiusura: resta perché è un tempo di respiro prima della navigazione, non una durata di transizione.

**Skeleton / shimmer**: `lib/shared/widgets/skeleton.dart` e `_ShimmerBox` in `lib/features/media/presentation/home_screen/carousel.dart` non contengono alcuna animazione — sono `Container`/`DecoratedBox` statici (il nome "shimmer" è solo un commento: non c'è né un `AnimationController` né un gradiente animato). Non c'è niente da gateare: con lo switch spento sono già immobili. Lo stesso vale per i 9 `fadeInDuration: Duration.zero` già presenti a HEAD (`smart_logo.dart:292`, `calendar_screen.dart:513`, `live_event_popup.dart:366/520`, `profile_avatar.dart:64`, `episode_detail_screen.dart:464`, `series_page_layout/page.dart:382`, `live_card.dart:208`, `profile_selection_screen.dart:473`).

**Nessun refactor grande richiesto**: non c'è alcuna parte non fattibile senza un refactor grande. I 3 `AnimationController` con durata propria sono tutti coperti; i widget impliciti sono tutti con durata esplicita; l'unico ostacolo tecnico reale era `animateTo(Duration.zero)`, risolto con `motionScrollTo`.
