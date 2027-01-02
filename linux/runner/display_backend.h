#ifndef PILEUS_DISPLAY_BACKEND_H_
#define PILEUS_DISPLAY_BACKEND_H_

#include <gtk/gtk.h>

// Picks X11 or Wayland. Call before anything touches GTK.
//
// GTK 3 only knows whole scales: in a Wayland session at 120% the app draws
// at 200% and the compositor shrinks the picture — 2.8 times the pixels, and
// the page no longer keeps up with the screen. Under X11 the window has the
// screen's own pixels and the app scales itself (lib/core/ui_scale.dart).
//
// Only on KDE, which says the scale to X11 apps (Xft.dpi), and only when it
// is fractional: everything else stays as it was.
// PILEUS_BACKEND=x11|wayland decides by hand; GDK_BACKEND, when set, wins.
void pileus_choose_backend();

// The scale the app has to add itself: 1 unless pileus_choose_backend picked
// X11. Also left in PILEUS_SCALE for the Dart side (set beforehand, it wins).
double pileus_ui_scale(GdkScreen* screen);

#endif  // PILEUS_DISPLAY_BACKEND_H_
