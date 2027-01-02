# Changelog

All notable changes to Pileus are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.0.2] — 2027-01-02

### Added
- Linux and Windows: music and podcasts, with pages made for a window, a
  listening bar at the bottom and the queue at the side.
- Linux and Windows: the settings of a single plugin open from the plugin
  list.

### Changed
- Linux and Windows: search, library, calendar and settings moved to a bar at
  the top, next to Video, Musica and Podcast. The plugins sit at the side, in
  a column that can shrink to icons only.
- Linux and Windows: one notch of the mouse wheel scrolls the page smoothly
  instead of jumping. Touchpads, and animations turned off, work as before.
- Linux, KDE Plasma with a fractional screen scale (120%, 150%…): the app
  draws exactly the pixels of the screen instead of twice as many, so it
  moves much more smoothly. It does so through X11; `PILEUS_BACKEND=wayland`
  goes back, `PILEUS_BACKEND=x11` asks for it anywhere.
- A new version is announced only when it has a file for this device.

### Fixed
- Linux and Windows: the screen no longer goes black after choosing an entry
  from the menu of a "Continua a guardare" card.
- Linux and Windows: low volume levels can be heard, in music and video.
- Linux: the window can no longer be made too small for its contents.
- Linux and Windows: "Cerca" opens with the cursor in the field.
- Linux and Windows: a profile without a picture shows its initial, and the
  home banner uses the poster when a title has no background image.
- Calendar: the filter applies at once, and there is a single message when
  there is nothing to show.
- No more error on opening a plugin's settings with an older server.

## [2.0.1] — 2027-01-01

### Fixed
- Phone: "Play" in the media notification works again on Android 16 (only
  "Pause" did).
- A song started on its own, with no radio to go on with, is followed by the
  other songs played recently: "Next" works and the music doesn't stop.

## [2.0.0] — 2027-01-01

### Added
- Music and podcasts: home, search, library, playlists, queue, lyrics and
  sleep timer.
- Music tracks and podcast episodes can be downloaded and played offline
  (needs mycelium 2.2.1 and a plugin that allows it).
- Covers say whether they are a track, an album or a playlist, and a long
  press offers "Rimuovi dagli ascoltati di recente".
- Away from home over Tailscale: when the mycelium server has "Accesso da
  fuori casa" on, Pileus learns its tailnet address at every start
  (`GetServerInfo`) and tries it alongside the LAN addresses, so a native
  device with the Tailscale app on keeps working outside the home network.
  Older servers are unaffected.

### Fixed
- Profiles are fully separate: catalogs, details, resume points and "La mia
  lista" no longer mix after switching profile or server.
- "Continua a guardare" resumes the right season and episode, and "Prossimo
  episodio" is back.
- A network error no longer leaves an empty screen: "Riprova" is offered.
- Long podcasts and playlists load to the end.
- Remote control: the cursor no longer gets stuck in the player settings and
  popups, and a short Up/Down press moves exactly one row.
- Android TV: the background glow fades out instead of ending in a hard
  circle on low-cost boxes.
- A server address typed by hand has 8 seconds to answer, not 2.
- Desktop: no more empty box at the top of music and podcasts.
- TV music home: pressing Down while the rows are still loading no longer
  loses the cursor, and the current row stays in place when others appear.
- Web on iPhone: the player turns sideways by itself (iOS gives a web page
  no fullscreen or orientation lock), so it fills the screen once the phone
  is rotated. Android browsers retry the landscape lock on the next tap if
  the first attempt was refused.
- iPhone home-screen app: taps no longer land a status bar's height off.
  Re-add Pileus to the Home Screen to pick this up.
- Web: going from an HLS stream to an MP4/MKV one (next episode, other
  language) no longer stops with "Riproduzione interrotta".
- Web player: a long title no longer pushes the episode buttons off screen.

### Changed
- Android TV: smoother rows, with animations on by default. Low-power boxes
  keep only the row scrolling.
- Holding an arrow key scrolls at a constant speed, rankings included.
- Phone, tablet and web: the home scrolls down more smoothly. The player and
  the music mini bar follow the finger when dragged closed.
- Films and live channels restart from the same point if the source drops.
- The reduced live window only offers mute, without pause or skip.
- The app, now including the web build, tells the server which formats the
  device can play.
- Faster start when the profiles are shown: they are asked for during the
  logo, not after it, and without animations the logo stays up for less.
- Playback errors are easier to read.
- Built with Flutter 3.50, Gradle 9.5, Android Gradle Plugin 9.3 and
  Kotlin 2.4 (JDK 21 for the build) — see `docs/FLUTTER_UPGRADE.md`.

## [1.5.3]

### Fixed
- Device pairing could silently re-enroll as a brand new device instead of
  reconnecting as the one already paired — a fresh device_id was minted on
  every `authorizeDevice` call instead of being generated once per
  installation and reused. Logging out of an expired session also used to
  wipe it, compounding the same issue. Fixed; the server's own
  UNAUTHENTICATED message is now logged before a session is dropped, so an
  unexpected sign-out is diagnosable instead of silent.
- Desktop/web (`media_kit`/libmpv backend): a stream that resolved near-
  instantly could crash the whole process on playback start — a native call
  fired before the player's handle had finished initializing. Fixed with
  the same guard already used elsewhere in the same engine.
- "Change server" is now reachable from every pre-login screen on every
  platform (device pairing, profile selection, server discovery) — some had
  no way back to manual server entry once auto-discovery locked onto a
  server on the LAN, with nothing to do but reinstall.

## [1.5.2] — Public release

Initial public release. Pileus is a Flutter client for a self-hosted
[Mycelium](https://github.com/Lotho33/mycelium) media-server backend —
Android TV/Fire TV, mobile, desktop (Linux/Windows) and web, one shared
codebase.

### Added
- Android TV / Fire TV app: D-pad navigation, on-screen keyboard, device
  pairing, server-wide profiles with optional PIN protection, server-driven
  catalog UI, search with server-provided filters, Continue Watching,
  offline downloads, intro/outro skip markers.
- Mobile app (phone/tablet), desktop app (Linux/Windows), and a web build —
  sharing the same core (gRPC transport, repositories, BLoC state, player
  engine) behind a platform-appropriate presentation layer.
- Dual player backend: ExoPlayer on Android, libmpv (`media_kit`) on
  desktop/web, behind one neutral `PlayerEngine` facade.
- LAN server discovery (UDP broadcast + manual entry) and a remote-server
  mode (an explicit domain or `https://` address, standard CA-validated
  TLS) for a Mycelium instance reached over the public internet.
- In-app "update available" notice for sideload installs (off by default in
  store builds).
