#include "screenshot_prevention.h"

#include <dwmapi.h>

#include <iostream>

// WDA_EXCLUDEFROMCAPTURE = 0x00000011
// Available on Windows 10 2004+ (build 19041+).
#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

namespace no_screenshot {

namespace {

// Display affinity only blanks the window for capture APIs. DWM still
// composes its live content into the taskbar thumbnail, Aero Peek and the
// Alt+Tab / Win+Tab switchers, the desktop equivalent of a mobile app
// switcher preview (#158). Forcing the iconic representation makes DWM show
// the window's icon there instead. Best effort: the result is ignored
// because it fails harmlessly when composition is unavailable.
void SetSwitcherPreviewHidden(HWND hwnd, bool hidden) {
  BOOL value = hidden ? TRUE : FALSE;
  DwmSetWindowAttribute(hwnd, DWMWA_FORCE_ICONIC_REPRESENTATION, &value,
                        sizeof(value));
  DwmSetWindowAttribute(hwnd, DWMWA_DISALLOW_PEEK, &value, sizeof(value));
}

}  // namespace

void PreventionActivate(HWND hwnd) {
  if (hwnd == nullptr) return;
  SetSwitcherPreviewHidden(hwnd, true);
  if (!SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)) {
    // Fall back to WDA_MONITOR on older Windows 10 builds.
    SetWindowDisplayAffinity(hwnd, WDA_MONITOR);
  }
}

void PreventionDeactivate(HWND hwnd) {
  if (hwnd == nullptr) return;
  SetWindowDisplayAffinity(hwnd, WDA_NONE);
  SetSwitcherPreviewHidden(hwnd, false);
}

}  // namespace no_screenshot
