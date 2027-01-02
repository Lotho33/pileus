#include "display_backend.h"

#include <X11/Xlib.h>
#include <X11/Xresource.h>

#include <cmath>
#include <cstring>

// The scale KDE asks of X11 apps; 0 when they picked nothing.
static double x11_scale = 0;

// Xft.dpi / 96 from the X server, 0 when it can't be told.
static double read_x11_scale() {
  Display* display = XOpenDisplay(nullptr);
  if (display == nullptr) return 0;
  double scale = 0;
  const char* resources = XResourceManagerString(display);
  if (resources != nullptr) {
    XrmInitialize();
    XrmDatabase db = XrmGetStringDatabase(resources);
    char* type = nullptr;
    XrmValue value;
    if (db != nullptr) {
      if (XrmGetResource(db, "Xft.dpi", "Xft.Dpi", &type, &value) &&
          value.addr != nullptr) {
        scale = g_ascii_strtod(value.addr, nullptr) / 96;
      }
      XrmDestroyDatabase(db);
    }
  }
  XCloseDisplay(display);
  if (scale < 1 || scale > 4) return 0;
  // KDE rounds the dpi down: 1.2 is 115, not 115.2. Back to steps of 5%.
  return std::round(scale * 20) / 20;
}

static gboolean is_kde() {
  const gchar* desktop = g_getenv("XDG_CURRENT_DESKTOP");
  if (desktop == nullptr) return FALSE;
  g_auto(GStrv) names = g_strsplit(desktop, ":", -1);
  return g_strv_contains(names, "KDE");
}

void pileus_choose_backend() {
  if (g_getenv("GDK_BACKEND") != nullptr) return;
  const gchar* wanted = g_getenv("PILEUS_BACKEND");
  if (g_strcmp0(wanted, "wayland") == 0) return;
  const gboolean forced = g_strcmp0(wanted, "x11") == 0;
  if (!forced && (!is_kde() || g_getenv("WAYLAND_DISPLAY") == nullptr)) return;

  const double scale = read_x11_scale();
  // 1 also when KDE leaves the scaling of X11 apps to itself.
  const gboolean fractional = std::fabs(scale - std::round(scale)) > .01;
  if (!forced && !fractional) return;
  x11_scale = scale;
  // Wayland after it: with no X server around the app still opens.
  gdk_set_allowed_backends("x11,wayland");
}

double pileus_ui_scale(GdkScreen* screen) {
  const gchar* set = g_getenv("PILEUS_SCALE");
  if (set != nullptr) {
    const double scale = g_ascii_strtod(set, nullptr);
    return scale >= .5 && scale <= 4 ? scale : 1;
  }
  if (x11_scale <= 0) return 1;
  GdkDisplay* display = gdk_screen_get_display(screen);
  if (strstr(G_OBJECT_TYPE_NAME(display), "X11") == nullptr) return 1;
  // What GTK already does by itself (a whole number, the same on every
  // monitor under X11).
  GdkMonitor* monitor = gdk_display_get_monitor(display, 0);
  const int gtk = monitor != nullptr ? gdk_monitor_get_scale_factor(monitor) : 1;
  const double scale = x11_scale / gtk;
  char text[G_ASCII_DTOSTR_BUF_SIZE];
  g_setenv("PILEUS_SCALE", g_ascii_dtostr(text, sizeof text, scale), TRUE);
  return scale;
}
