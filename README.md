# no_screenshot

<p align="center">
<a href="https://github.com/FlutterPlaza/no_screenshot/actions/workflows/main.yaml"><img src="https://github.com/FlutterPlaza/no_screenshot/actions/workflows/main.yaml/badge.svg?branch=development" alt="CI"></a>
<a href="https://codecov.io/gh/FlutterPlaza/no_screenshot"><img src="https://codecov.io/gh/FlutterPlaza/no_screenshot/branch/development/graph/badge.svg?token=C96E93VG2W" alt="Codecov"></a>
<a href="https://pub.dev/packages/no_screenshot"><img src="https://img.shields.io/pub/v/no_screenshot.svg" alt="Pub"></a>
<a href="https://github.com/FlutterPlaza/no_screenshot"><img src="https://img.shields.io/github/stars/FlutterPlaza/no_screenshot.svg?style=flat&logo=github&colorB=deeppink&label=stars" alt="Star on Github"></a>
<a href="https://flutter.dev/docs/development/data-and-backend/state-mgmt/options#bloc--rx"><img src="https://img.shields.io/badge/flutter-website-deepskyblue.svg" alt="Flutter Website"></a>
</p>

A Flutter plugin to **disable screenshots**, **block screen recording**, **detect screenshot events**, **detect screen recording**, and **show a custom image, blur, or solid color overlay** in the app switcher on Android, iOS, macOS, Linux, Windows, and Web.

## Features

| Feature | Android | iOS | macOS | Linux | Windows | Web |
|---|:---:|:---:|:---:|:---:|:---:|:---:|
| Disable screenshot & screen recording | ✅ | ✅ | ✅ | ⚠️ | ✅ | ⚠️ |
| Enable screenshot & screen recording | ✅ | ✅ | ✅ | ⚠️ | ✅ | ⚠️ |
| Toggle screenshot protection | ✅ | ✅ | ✅ | ⚠️ | ✅ | ⚠️ |
| Listen for screenshot events (stream) | ✅ | ✅ | ✅ | ✅ | ✅ | ⚠️ |
| Detect screen recording start/stop | ✅ | ✅ | ⚠️ | ⚠️ | ⚠️ | ❌ |
| Screenshot file path | ❌ | ❌ | ✅ | ✅ | ❌ | ❌ |
| Screenshot metadata (timestamp, source app) | ✅ | ✅ | ✅ | ✅ | ❌ | ❌ |
| Image overlay in app switcher / recents | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| Blur overlay in app switcher / recents | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| Color overlay in app switcher / recents | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| Deterministic overlay off (`overlayOff()`) | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| Granular callbacks | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Declarative SecureWidget | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Per-route protection policies | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Hide a single widget from captures (`SecureRegion`, experimental) | ✅ | ✅ | ❌ | ❌ | ❌ | ❌ |
| Hide a value on screen until revealed (`ObscuredRegion`, `ObscuredText`) | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| LTR & RTL language support | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

> **\* Android recording detection:** On Android 15+ (API 35), uses `WindowManager.addScreenRecordingCallback` for true start/stop detection. On Android 14 (API 34), falls back to `Activity.ScreenCaptureCallback` which fires on recording start only — there is no "stop" callback. Graceful no-op on older devices.

> **⚠️ Linux limitations:** Linux compositors (Wayland / X11) do **not** provide any application-level API to block screenshots or screen recording (there is no `FLAG_SECURE` equivalent). Screenshot prevention, overlay modes (image, blur, color), and toggle features are **state-tracked only** — the state is persisted and reported via the stream, but the compositor cannot be instructed to hide window content. **Screenshots and screen recordings will still succeed.** Screenshot **detection** works reliably via `GFileMonitor` (inotify). Screen recording detection is best-effort via `/proc` process scanning.

> **⚠️ Linux rendering (Wayland):** On systems using Wayland, Flutter may render a black screen due to a compositor bug. If you see a black screen when running on Linux, force the X11 backend:
>
> ```bash
> GDK_BACKEND=x11 flutter run -d linux
> ```
>
> For release builds or desktop shortcuts, launch with `GDK_BACKEND=x11 ./your_app`.

> **⚠️ macOS recording detection:** Best-effort via `NSWorkspace` process monitoring for known recording apps (QuickTime Player, OBS, Loom, Kap, ffmpeg, etc.).

> **Windows:** Screenshot prevention uses `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`. Screenshot detection via `AddClipboardFormatListener` + `ReadDirectoryChangesW` monitoring the user's Pictures folder. Screen recording detection via process scanning for known recording apps. Overlay modes (image, blur, color) are not supported — protection is on/off only.

> **⚠️ Web limitations:** Browsers do **not** allow apps to prevent OS-level screenshots or screen recording. Web support is **best-effort** only — it blocks right-click context menus, intercepts the PrintScreen key, applies `user-select: none` CSS, and uses `visibilitychange` events as a proxy for screenshot detection. **Screenshots and screen recordings will still succeed.** Screen recording detection is not available on web.

> **Note:** State is automatically persisted via native SharedPreferences / UserDefaults. You do **not** need to track `didChangeAppLifecycleState`.

> **Note:** `screenshotPath` is only available on **macOS** (via Spotlight / `NSMetadataQuery`) and **Linux** (via `GFileMonitor` / inotify). On Android and iOS the path is not accessible due to platform limitations — the field will contain a placeholder string. Use `wasScreenshotTaken` to detect screenshot events on all platforms.

## Installation

Add `no_screenshot` to your `pubspec.yaml`:

```yaml
dependencies:
  no_screenshot: ^2.0.0
```

Then run:

```bash
flutter pub get
```

### Swift Package Manager (iOS & macOS)

This plugin supports both **CocoaPods** and **Swift Package Manager**. Flutter automatically uses the correct integration based on your project setup — no extra configuration is needed.

To enable SPM for a new Flutter project:

```bash
flutter config --enable-swift-package-manager
flutter create my_app
```

To migrate an existing project from CocoaPods to SPM, see [Flutter's SPM migration guide](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers#how-to-turn-on-swift-package-manager).

> **Upgrading to 2.0.0?** This release adds `overlayOff()` and changes prevention to a two-claim model: `screenshotOff()`/`screenshotOn()` and the overlay modes each own a prevention claim, and protection stays on while either is held. Apps that use only one of the two APIs behave exactly as before; mixed sequences now resolve fail-secure (see the [CHANGELOG](CHANGELOG.md) for the exact deltas).
>
> 2.0.0 also completes the [Built-in Kotlin migration](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-plugin-authors) — the plugin no longer applies the Kotlin Gradle Plugin, which removes Flutter's "plugins that apply KGP" build warning ([#120](https://github.com/FlutterPlaza/no_screenshot/issues/120)). This raises the minimum Flutter version to **3.44** (Dart 3.12).
>
> **Upgrading from 0.10.x?** This release includes Android 15 screen recording detection support — no code changes required on your side. See the [CHANGELOG](CHANGELOG.md) for details.
>
> **Upgrading from 0.9.x?** This release includes two important iOS changes — no code changes required on your side:
>
> 1. **UIScene lifecycle migration** — Overlay show/hide now uses `FlutterSceneLifeCycleDelegate` (UIScene) in addition to `UIApplicationDelegate`, fixing overlay issues on iOS 26+ where the legacy app delegate callbacks are no longer delivered. Minimum deployment target is now **iOS 13.0** and requires **Flutter >= 3.38.0**.
> 2. **SPM build fix** — Version 0.9.x had a build error (`Unknown receiver 'NoScreenshotPlugin'`) when using Swift Package Manager ([#96](https://github.com/FlutterPlaza/no_screenshot/issues/96)). This is now fixed via an `@objc(NoScreenshotPlugin)` annotation.

> **Migrated your iOS app to the UIScene lifecycle?** If your `Info.plist` scene manifest points to a **custom** scene delegate, it must subclass `FlutterSceneDelegate` (or forward scene lifecycle events to the plugin registry) — otherwise plugins never receive scene events. See [Flutter's UIScene migration guide](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate). The plugin also attaches its protection lazily on the first method call ([#105](https://github.com/FlutterPlaza/no_screenshot/issues/105)), but correct event forwarding is required for overlays to show and hide with the app switcher.

## Quick Start

```dart
import 'package:no_screenshot/no_screenshot.dart';

final noScreenshot = NoScreenshot.instance;

// Disable screenshots & screen recording
await noScreenshot.screenshotOff();

// Re-enable screenshots & screen recording
await noScreenshot.screenshotOn();

// Toggle between enabled / disabled
await noScreenshot.toggleScreenshot();
```

## Usage

### 1. Screenshot & Screen Recording Protection

Block or allow screenshots and screen recording with a single method call.

```dart
final _noScreenshot = NoScreenshot.instance;

// Disable screenshots (returns true on success)
Future<void> disableScreenshot() async {
  final result = await _noScreenshot.screenshotOff();
  debugPrint('screenshotOff: $result');
}

// Enable screenshots (returns true on success)
Future<void> enableScreenshot() async {
  final result = await _noScreenshot.screenshotOn();
  debugPrint('screenshotOn: $result');
}

// Toggle the current state
Future<void> toggleScreenshot() async {
  final result = await _noScreenshot.toggleScreenshot();
  debugPrint('toggleScreenshot: $result');
}
```

#### Enable / Disable Screenshot

| Android | iOS |
|:---:|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_on_off_android.gif" width="350" alt="Screenshot on/off on Android"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_on_off_ios.gif" width="333" alt="Screenshot on/off on iOS"> |

### 2. Screenshot Monitoring (Stream)

Listen for screenshot events in real time. Monitoring is **off by default** -- you must explicitly start it.

```dart
final _noScreenshot = NoScreenshot.instance;

// 1. Subscribe to the stream
_noScreenshot.screenshotStream.listen((snapshot) {
  debugPrint('Protection active: ${snapshot.isScreenshotProtectionOn}');
  debugPrint('Screenshot taken: ${snapshot.wasScreenshotTaken}');
  debugPrint('Path: ${snapshot.screenshotPath}');
});

// 2. Start monitoring
await _noScreenshot.startScreenshotListening();

// 3. Stop monitoring when no longer needed
await _noScreenshot.stopScreenshotListening();
```

The stream emits a `ScreenshotSnapshot` object:

| Property | Type | Description |
|---|---|---|
| `isScreenshotProtectionOn` | `bool` | Whether screenshot protection is currently active |
| `wasScreenshotTaken` | `bool` | Whether a screenshot was just captured |
| `screenshotPath` | `String` | File path of the screenshot (**macOS & Linux only** — see note below) |
| `isScreenRecording` | `bool` | Whether screen recording is currently active (requires recording monitoring) |
| `timestamp` | `int` | Milliseconds since epoch when the event was detected (`0` = unknown) |
| `sourceApp` | `String` | Name of the app that triggered the event (empty = unknown) |

> **Screenshot path availability:** The actual file path of a captured screenshot is only available on **macOS** (via Spotlight / `NSMetadataQuery`) and **Linux** (via `GFileMonitor` / inotify). On **Android** and **iOS**, the operating system does not expose the screenshot file path to apps — the field will contain a placeholder string. Always use `wasScreenshotTaken` to detect screenshot events reliably across all platforms.

| Android | iOS |
|:---:|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_monitoring_android.gif" width="350" alt="Screenshot monitoring on Android"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_monitoring_ios.gif" width="333" alt="Screenshot monitoring on iOS"> |

### macOS Screenshot Monitoring

On macOS, screenshot monitoring uses three complementary detection methods — **no special permissions required**:

| Method | What it detects |
|---|---|
| `NSMetadataQuery` (Spotlight) | Screenshots saved to disk — provides the actual file path |
| `NSWorkspace` process monitor | `screencaptureui` process launch & termination — tracks the screenshot lifecycle |
| Pasteboard polling | Clipboard-only screenshots (Cmd+Ctrl+Shift+3/4) — detected when image data appears on the pasteboard while `screencaptureui` is active or recently exited |

> **Note:** Pasteboard-based detection is scoped to the `screencaptureui` process window (running or terminated < 3 s ago) to avoid false positives from normal copy/paste. When "Show Floating Thumbnail" is disabled in macOS screenshot settings, the `screencaptureui` process does not launch; in that case only file-saved screenshots are detected via `NSMetadataQuery`.

### Linux Screenshot Monitoring

On Linux, screenshot monitoring uses `GFileMonitor` (inotify) to watch common screenshot directories for new files:

| Directory | Why |
|---|---|
| `~/Pictures/Screenshots/` | Default location for GNOME Screenshot and many other tools |
| `~/Pictures/` | Fallback — some tools save directly here |
| XDG pictures directory | Respects `$XDG_PICTURES_DIR` if it differs from `~/Pictures` |

Detected screenshot tool naming patterns include: **GNOME Screenshot**, **Spectacle** (KDE), **Flameshot**, **scrot**, **Shutter**, **maim**, and any file containing "screenshot" in its name.

### 3. Screen Recording Monitoring

Detect when the screen is being recorded. Recording monitoring is **off by default** and independent of screenshot monitoring — you must explicitly start it.

```dart
final _noScreenshot = NoScreenshot.instance;

// 1. Subscribe to the stream (same stream as screenshot events)
_noScreenshot.screenshotStream.listen((snapshot) {
  if (snapshot.isScreenRecording) {
    debugPrint('Screen is being recorded!');
  }
});

// 2. Start recording monitoring
await _noScreenshot.startScreenRecordingListening();

// 3. Stop recording monitoring when no longer needed
await _noScreenshot.stopScreenRecordingListening();
```

#### Platform-specific behavior

| Platform | Mechanism | Start | Stop |
|---|---|:---:|:---:|
| **iOS 11+** | `UIScreen.capturedDidChangeNotification` | ✅ | ✅ |
| **Android 15+** (API 35) | `WindowManager.addScreenRecordingCallback` | ✅ | ✅ |
| **Android 14** (API 34) | `Activity.ScreenCaptureCallback` | ✅ | ❌\* |
| **Android < 14** | No reliable API (no-op) | — | — |
| **macOS** | `NSWorkspace` process polling (2s) | ✅ | ✅ |
| **Linux** | `/proc` process scanning (2s) | ✅ | ✅ |
| **Windows** | Process scanning for known recording apps | ✅ | ✅ |
| **Web** | Not available (no-op) | — | — |

> **\* Android 14 limitation:** `ScreenCaptureCallback.onScreenCaptured()` fires when recording starts but there is no "stop" callback. `isScreenRecording` becomes `true` and stays `true` until `stopScreenRecordingListening()` + `startScreenRecordingListening()` is called to reset. On **Android 15+** this limitation is resolved — `WindowManager.addScreenRecordingCallback` provides both start and stop events.

> **macOS & Linux:** Recording detection is best-effort — it polls for known recording application processes. Detected apps include QuickTime Player, OBS, Loom, Kap, ffmpeg, screencapture, simplescreenrecorder, kazam, peek, recordmydesktop, and vokoscreen.

### 4. Image Overlay (App Switcher / Recents)

Show a custom image when the app appears in the app switcher or recents screen. This prevents sensitive content from being visible in thumbnails.

```dart
final _noScreenshot = NoScreenshot.instance;

// Toggle the image overlay on/off (returns the new state)
Future<void> toggleOverlay() async {
  final isActive = await _noScreenshot.toggleScreenshotWithImage();
  debugPrint('Image overlay active: $isActive');
}
```

**Setup:** Place your overlay image in the platform-specific asset locations:

- **Android:** `android/app/src/main/res/drawable/no_screenshot_image.png`
- **iOS:** Add an image named `NoScreenshotImage` to your asset catalog (`Runner/Assets.xcassets/NoScreenshotImage.imageset/`)
- **macOS:** Add an image named `NoScreenshotImage` to your asset catalog (`Runner/Assets.xcassets/NoScreenshotImage.imageset/`)
- **Linux:** Best-effort — the state is tracked but compositors control task switcher thumbnails

When enabled, the overlay image is shown whenever the app goes to the background or appears in the app switcher. Screenshot protection is also automatically activated.

| Android | iOS |
|:---:|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/image_overlay_android.gif" width="350" alt="Image overlay on Android"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/image_overlay_ios.gif" width="333" alt="Image overlay on iOS"> |

### 5. Blur Overlay (App Switcher / Recents)

Show a Gaussian blur of the current screen content when the app appears in the app switcher. Provides a more natural UX than a static image while still protecting sensitive content. **No asset required.**

```dart
final _noScreenshot = NoScreenshot.instance;

// Toggle the blur overlay on/off with default radius (30.0)
Future<void> toggleBlur() async {
  final isActive = await _noScreenshot.toggleScreenshotWithBlur();
  debugPrint('Blur overlay active: $isActive');
}

// Toggle with a custom blur radius
Future<void> toggleBlurCustom() async {
  final isActive = await _noScreenshot.toggleScreenshotWithBlur(blurRadius: 50.0);
  debugPrint('Blur overlay active: $isActive');
}
```

> **Mutual exclusivity:** Blur, image, and color overlay modes are mutually exclusive — activating one automatically deactivates the others. This is enforced at the native level on all platforms.

> **Turning overlays off:** Besides the `toggle*` methods, `overlayOff()` deterministically disables whichever overlay mode is active and releases its prevention claim — idempotent, no need to know the current state:
>
> ```dart
> await _noScreenshot.overlayOff();
> ```
>
> The plugin tracks **two separate prevention claims**: `screenshotOff()`/`screenshotOn()` own one, and an active overlay mode owns the other. Protection stays engaged while **either** claim is held — so `overlayOff()` never drops prevention you established with `screenshotOff()`, and `screenshotOn()` never drops protection an active overlay still demands. Release both (e.g. `overlayOff()` + `screenshotOn()`) to fully disable protection.
>
> **Ordering tip:** when switching from an overlay to plain prevention, call `screenshotOff()` *before* `overlayOff()` — the independent claim is taken before the overlay's claim is released, so protection never drops in between (this is what `SecureWidget`/`applyOverlayMode(OverlayMode.secure)` do). To fully disable, order doesn't matter.

#### Platform-specific blur implementation

| Platform | Mechanism |
|---|---|
| **Android API 31+** | `RenderEffect.createBlurEffect()` — zero-copy GPU blur on `decorView` (configurable radius) |
| **Android API 17–30** | `RenderScript.ScriptIntrinsicBlur` — bitmap capture + blur + `ImageView` overlay (configurable radius, max 25f) |
| **Android API <17** | `FLAG_SECURE` alone (no blur, but app switcher preview is hidden) |
| **iOS** | `CIGaussianBlur` — window snapshot + Core Image filter (configurable radius) |
| **macOS** | `NSVisualEffectView` with `.hudWindow` material, `.behindWindow` blending |
| **Linux** | Best-effort — state tracked and persisted, compositors control task switcher thumbnails |
| **Windows** | Not supported — uses `WDA_EXCLUDEFROMCAPTURE` for prevention only |
| **Web** | Best-effort — enables JS deterrents (right-click block, PrintScreen intercept, `user-select: none`) |

### 6. Color Overlay (App Switcher / Recents)

Show a solid color when the app appears in the app switcher or recents screen. Useful when you want a branded or themed overlay instead of a blurred or image-based one. **No asset required.**

```dart
final _noScreenshot = NoScreenshot.instance;

// Toggle with default color (opaque black)
Future<void> toggleColor() async {
  final isActive = await _noScreenshot.toggleScreenshotWithColor();
  debugPrint('Color overlay active: $isActive');
}

// Toggle with a custom ARGB color (e.g. opaque blue)
Future<void> toggleColorCustom() async {
  final isActive = await _noScreenshot.toggleScreenshotWithColor(color: 0xFF2196F3);
  debugPrint('Color overlay active: $isActive');
}
```

> **Mutual exclusivity:** Color, blur, and image overlay modes are mutually exclusive — activating one automatically deactivates the others. This is enforced at the native level on all platforms.

#### Platform-specific color overlay implementation

| Platform | Mechanism |
|---|---|
| **Android** | Solid `View` overlay with the specified ARGB color |
| **iOS** | `UIView` with the specified background color |
| **macOS** | `NSView` with the specified background color |
| **Linux** | Best-effort — state tracked and persisted, compositors control task switcher thumbnails |
| **Windows** | Not supported — uses `WDA_EXCLUDEFROMCAPTURE` for prevention only |
| **Web** | Best-effort — enables JS deterrents (right-click block, PrintScreen intercept, `user-select: none`) |

### 7. SecureWidget (Declarative Protection)

Wrap any subtree with `SecureWidget` to automatically enable protection on mount and disable on unmount. No imperative calls needed.

```dart
import 'package:no_screenshot/secure_widget.dart';
import 'package:no_screenshot/overlay_mode.dart';

// Protect a page with blur overlay
SecureWidget(
  mode: OverlayMode.blur,
  blurRadius: 50.0,
  child: MySecurePage(),
)

// Protect with full screenshot block
SecureWidget(
  mode: OverlayMode.secure,
  child: PaymentScreen(),
)

// Protect with solid color overlay
SecureWidget(
  mode: OverlayMode.color,
  color: 0xFF000000,
  child: ConfidentialScreen(),
)
```

Available modes: `OverlayMode.none` (no protection), `OverlayMode.secure` (default — blocks capture), `OverlayMode.blur`, `OverlayMode.color`, `OverlayMode.image`.

When the widget is removed from the tree, protection is automatically disabled.

### 8. Per-Route Protection Policies

Use `SecureNavigatorObserver` to apply different protection levels for different routes. Add it to your `MaterialApp`'s `navigatorObservers`:

```dart
import 'package:no_screenshot/secure_navigator_observer.dart';
import 'package:no_screenshot/overlay_mode.dart';

MaterialApp(
  navigatorObservers: [
    SecureNavigatorObserver(
      policies: {
        '/payment': SecureRouteConfig(mode: OverlayMode.secure),
        '/profile': SecureRouteConfig(mode: OverlayMode.blur, blurRadius: 50.0),
        '/home': SecureRouteConfig(mode: OverlayMode.none),
        '/branded': SecureRouteConfig(mode: OverlayMode.color, color: 0xFF2196F3),
      },
      defaultConfig: SecureRouteConfig(mode: OverlayMode.none), // for unmapped routes
    ),
  ],
  routes: {
    '/home': (_) => HomePage(),
    '/payment': (_) => PaymentPage(),
    '/profile': (_) => ProfilePage(),
    '/branded': (_) => BrandedPage(),
  },
)
```

The observer automatically applies the correct policy when routes are pushed, popped, replaced, or removed. Routes not in the `policies` map use the `defaultConfig`.

### 9. Granular Callbacks

Instead of manually filtering the stream, register targeted callbacks for specific events:

```dart
final _noScreenshot = NoScreenshot.instance;

// Register callbacks
_noScreenshot.onScreenshotDetected = (snapshot) {
  debugPrint('Screenshot taken! Path: ${snapshot.screenshotPath}');
  debugPrint('Timestamp: ${snapshot.timestamp}');
  debugPrint('Source app: ${snapshot.sourceApp}');
};

_noScreenshot.onScreenRecordingStarted = (snapshot) {
  debugPrint('Screen recording started!');
};

_noScreenshot.onScreenRecordingStopped = (snapshot) {
  debugPrint('Screen recording stopped.');
};

// Start dispatching events (requires screenshot/recording listening to be active)
_noScreenshot.startCallbacks();

// Stop dispatching (keeps callback assignments)
_noScreenshot.stopCallbacks();

// Remove all callbacks and stop dispatching
_noScreenshot.removeAllCallbacks();
```

| Callback | Fires when |
|---|---|
| `onScreenshotDetected` | `wasScreenshotTaken` is `true` |
| `onScreenRecordingStarted` | `isScreenRecording` transitions from `false` to `true` |
| `onScreenRecordingStopped` | `isScreenRecording` transitions from `true` to `false` |

> **Note:** Granular callbacks listen to `screenshotStream` internally. You still need to call `startScreenshotListening()` and/or `startScreenRecordingListening()` to activate native monitoring.

### 10. Per-Widget Protection (Experimental)

Everything above protects the whole window. Three widgets protect a single value instead, on their own or together:

| Widget | Protects against | Platforms |
|---|---|---|
| `SecureRegion` | Screenshots, screen recordings and casting: only its child is left out of them | iOS, Android |
| `ObscuredRegion` | People reading the screen: its child is blurred until the user reveals it | All |
| `ObscuredText` | The same for a text, with the part that says what it is left readable: `$▒▒▒▒▒▒▒▒`, `▒▒/▒▒/▒▒▒▒` | All |

| Hidden | Revealed | What a screenshot of either contains (Android 12+) |
|:---:|:---:|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_hidden_android.png" width="350" alt="A pay statement with its values blurred"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_revealed_android.png" width="350" alt="The same pay statement with its values revealed"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_screenshot_android.png" width="350" alt="A screenshot of the pay statement with black rectangles in place of the values"> |

#### SecureRegion: keep one widget out of captures

`SecureRegion` hides only its child from screenshots and screen recordings. The rest of the screen is captured as usual.

```dart
import 'package:no_screenshot/secure_region.dart';

Row(
  children: [
    const Expanded(child: Text('Account number')),
    SecureRegion(child: Text(accountNumber)),
  ],
)
```

What a capture shows in place of the child:

| | Screenshot | Screen recording, casting |
|---|---|---|
| **iOS** | Nothing: whatever is behind the region | Nothing: whatever is behind the region |
| **Android 12 and later** | A black rectangle | A black rectangle |
| **Android 11 and older** | No screenshot at all: the system refuses to take one while a region is visible, as it does for a window protected with `screenshotOff()` | A black rectangle |

The child is left out of the Android recents thumbnail and of the iOS app switcher as well. On other platforms it is shown unprotected; check `SecureRegion.isSupported` and fall back to `SecureWidget` there if the whole window should be protected instead.

**How it works.** The operating system can only leave out content it draws itself, so the child is never painted into Flutter's own surface. It is rasterized off screen and displayed by a small native view the system keeps out of captures (a secure text-field layer on iOS, a secure `SurfaceView` on Android). The child stays in the widget tree, so layout, gestures, focus and semantics work as usual.

The native view only ever holds a picture of the child as it is being drawn. It is emptied when the copy cannot be made or delivered, when the app leaves the screen, and when the child stops being drawn (under another page, in a tab that is not selected, scrolled out of view), so the region goes empty rather than showing the child where it could be captured, or as it looked before it was hidden. Whatever fails on the way is reported through `FlutterError`. Should emptying the view fail as well (Android answers `draw_failed` when its surface cannot be drawn on), it is tried again the next time the view should be empty and when the app is resumed; until then the view shows its last picture.

**Limitations.**

- The region is a platform view. On Android it uses Hybrid Composition, which slows down rendering of the whole Flutter view while a region is on screen.
- On Android the region is an opaque rectangle. It is filled with `backgroundColor` or, when that is not set, with the color of the nearest ancestor that paints a plain one (a `Material`, a `ColoredBox`, a `DecoratedBox`). Set `backgroundColor` where that guess is wrong, over a gradient or an image for example. The rectangle does not fade with route transitions, and ink splashes do not show through it.
- The native copy trails the child by a frame or two. The region is empty until the first copy arrives, and again for a moment each time it comes back on screen: when the app returns to the foreground, when the page above it is closed, when its tab is selected, when it scrolls back into view. On Android no copy is made before Flutter has drawn the native view itself, which is a frame or two later still. Use it for content that is static or changes occasionally, not for animations or video.
- The child is clipped to its bounds, and must not contain platform views, textures, or an `Overlay` or a `Navigator` of its own. A `SecureRegion` inside another one is simply part of it.
- A region can be up to 16 384 device pixels long on a side and 16 777 216 device pixels in all (4 096 by 4 096, say). A larger one stays empty and reports an error.
- Only what the child paints in its own place is protected. What it has painted elsewhere is ordinary Flutter content: overlays it opens (menus, tooltips, text selection handles, the item being dragged out of a reorderable list) and `Ink` decorations, which the `Material` above the region paints. Put a `SecureRegion` around the content of the overlay, and a `Material` inside the region, to protect those as well.
- A `Hero` inside the region does not fly: its flight would be painted above the page, in the open. Put the `Hero` around the `SecureRegion` instead. What flies is then a region of its own.
- iOS apps running on a Mac ("Designed for iPad") are shown normally but not protected.

#### ObscuredRegion: hide a value until the user reveals it

`ObscuredRegion` protects against people reading the screen over the user's shoulder: its child is blurred until the user taps it, more strongly the larger it is, so that a headline amount is as unreadable as a line of small print. It works on every platform.

```dart
import 'package:no_screenshot/obscured_region.dart';

ObscuredRegion(
  child: Text('\$500.00'),
)
```

Use an `ObscuredRegionController` to reveal several values from one button, to reveal from code (after authenticating the user, say, with `toggleOnTap: false`), or to hide the values again after a delay:

```dart
final controller = ObscuredRegionController(
  autoObscureAfter: const Duration(seconds: 30),
);

IconButton(
  icon: const Icon(Icons.visibility),
  onPressed: controller.toggle,
),
ObscuredRegion(controller: controller, child: Text(balance)),
ObscuredRegion(controller: controller, child: Text(accountNumber)),
```

The value is hidden again whenever the app leaves the screen. The controller sees to that itself, so a value revealed on one page is not found revealed on it the next day, whether or not the page was open when the user left the app. Nothing is revealed while the app is off screen either: `reveal()` does nothing then. The answer to an authentication that took over the whole screen can arrive before the app is back (the result of a sign-in page on Android, for one); there, `await WidgetsBinding.instance.endOfFrame` before calling `reveal()`, and read `isObscured` afterwards if it matters whether the value is shown: a frame drawn while the app is still off screen ends the wait early, and nothing is revealed then. While hidden, the child keeps its state, cannot be tapped, focused or selected, and is replaced by `semanticsLabel` (`'Hidden'` unless you pass a translation) for screen readers. A field that is being typed in gives up the keyboard when it is hidden.

**Choosing how the child is hidden.** Blur is the default; pass another `method`, or write your own:

| Method | While hidden |
|---|---|
| `ObscuringMethod.blur({sigma})` | The child, blurred in place. The strength follows the size of the child unless `sigma` is given |
| `ObscuringMethod.dots({color})` | A row of dots as long as the child, which is not painted at all |
| `ObscuringMethod.placeholder(widget)` | Any widget, in the bounds of the child, which is not painted at all |
| `ObscuringMethod.builder((context, child) => ...)` | Whatever the builder returns |

```dart
// One of the built-in methods.
ObscuredRegion(
  method: const ObscuringMethod.dots(),
  child: Text(accountNumber),
)

// A method of your own.
class BlackBar extends ObscuringMethod {
  const BlackBar();

  @override
  Widget build(BuildContext context, Widget child) {
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: const BoxDecoration(color: Colors.black),
      child: child,
    );
  }
}

ObscuredRegion(method: const BlackBar(), child: Text(iban))
```

> **Note:** A blur keeps a value from people, not from software. The blurred picture is still on screen, a screenshot contains it, and a short number can in principle be worked out from it. Where that matters, put the value in a `SecureRegion` as well (see below) or use a method that does not paint the child, such as `ObscuringMethod.dots()`.

> **Note:** A method changes what Flutter paints. A native view inside the child (a map, a web view, a video) is drawn by the platform and is not blurred; hide such a child with `ObscuringMethod.dots()` or `ObscuringMethod.placeholder()`, which do not paint it at all.

> **Note:** A method only reaches what the child paints in its own place. An `Ink` decoration is painted by the `Material` above the region (put a `Material` inside the region), and a menu or a tooltip the child opened before it was hidden stays as it is.

> **Note:** A `Hero` inside an `ObscuredRegion` does not fly, whether the child is hidden or revealed. A flight is painted above the page, outside the region, and a value that was hidden on its way would stay readable until it landed. Put the `Hero` around the `ObscuredRegion` or the `ObscuredText` instead: what flies is then a region of its own, which a `controller` hides and reveals with the others.

#### ObscuredText: hide a text, keep its format readable

`ObscuredText` hides a text the way payroll and banking apps do: the currency symbol of an amount or the separators of a date stay readable, and the value itself is blurred in place, so nothing moves when it is revealed.

```dart
import 'package:no_screenshot/obscured_text.dart';

ObscuredText('\$4,250.00', mask: ObscuringMask.money)                // $▒▒▒▒▒▒▒▒
ObscuredText('04/23/1987', mask: ObscuringMask.date)                 // ▒▒/▒▒/▒▒▒▒
ObscuredText('078-05-1120', mask: ObscuringMask.ssn)                 // ▒▒▒-▒▒-▒▒▒▒
ObscuredText('4242 4242 4242 4242', mask: ObscuringMask.cardNumber)  // ▒▒▒▒ ▒▒▒▒ ▒▒▒▒ 4242
ObscuredText('Jane Appleseed')                                       // ▒▒▒▒▒▒▒▒▒▒▒▒▒▒
```

The `mask` decides which characters are hidden:

| Mask | Hides | Leaves readable |
|---|---|---|
| `ObscuringMask.all` (default) | Everything | Nothing |
| `ObscuringMask.money` | The amount, from its first digit to its last (fractions such as `½` included) | What is before and after it: the currency symbol or code, a sign, and a magnitude such as the `M` of `$1.2M` |
| `ObscuringMask.date` | Digits and letters | The separators |
| `ObscuringMask.ssn` | Digits and letters | The separators |
| `ObscuringMask.phone` | Digits and letters | `+`, brackets, dashes and spaces |
| `ObscuringMask.cardNumber` | All but the last four digits | The last four digits and the spaces |
| `ObscuringMask.email` | The name, except for its first character | The first character and the domain |
| `ObscuringMask.alphanumeric({keepFirst, keepLast})` | Letters and digits, except the first and last few asked for | Punctuation, symbols and spaces |
| `ObscuringMask.matching(pattern)` | Whatever the pattern matches | The rest |
| `ObscuringMask.custom((text) => ranges)` | The ranges returned | The rest |

For a format of your own, combine the last three or extend `ObscuringMask`:

```dart
// A social security number with its last four digits left readable.
ObscuredText(ssn, mask: const ObscuringMask.alphanumeric(keepLast: 4))

// An IBAN with only its country code and its last four characters readable.
class IbanMask extends ObscuringMask {
  const IbanMask();

  @override
  Iterable<TextRange> hiddenRanges(String text) => [
    if (text.length > 6) TextRange(start: 2, end: text.length - 4),
  ];
}

ObscuredText(iban, mask: const IbanMask())
```

A mask that finds nothing to hide in a text hides all of it, so a value in a format it does not recognize is never shown by accident. The ranges a mask returns may overlap and come in any order; one that is the wrong way round hides what is between its two ends.

Set `obscuringCharacter` to replace the hidden characters instead of blurring them (`•••• •••• •••• 4242`). `ObscuredText` otherwise takes the `controller`, `toggleOnTap` and `semanticsLabel` of an `ObscuredRegion`, and the usual settings of a `Text` (`style`, `textAlign`, `maxLines`, and so on).

#### Together

An `ObscuredRegion` or an `ObscuredText` stops onlookers but not captures: blurred or revealed, the value is ordinary screen content. A `SecureRegion` stops captures but not onlookers. Combine them, either way around, to cover both:

```dart
SecureRegion(
  child: ObscuredText(
    netPay,
    mask: ObscuringMask.money,
    controller: controller,
  ),
)
```

Screenshots and screen recordings then leave the value out both while it is hidden and while it is revealed, and so do the app switcher and the recents screen. The example app has a pay statement built this way.

### macOS Demo

All features (screenshot protection, monitoring, and image overlay) on macOS:

| macOS |
|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/all_features_macos.gif" width="1098" alt="All features on macOS"> |

## RTL Language Support

This plugin works correctly with both **LTR** (left-to-right) and **RTL** (right-to-left) languages such as Arabic and Hebrew. On iOS 26+, the internal screenshot prevention mechanism uses `forceLeftToRight` semantics to avoid a layout shift to the right when the device language is set to Arabic or another RTL language (see [flutter/flutter#175523](https://github.com/flutter/flutter/issues/175523)).

The example app includes an RTL toggle to verify correct behavior:

| RTL Support (iOS) |
|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/rtl_support_ios.gif" width="333" alt="RTL support on iOS"> |

## API Reference

| Method | Return Type | Description |
|---|---|---|
| `NoScreenshot.instance` | `NoScreenshot` | Singleton instance of the plugin |
| `screenshotOff()` | `Future<bool>` | Disable screenshots & screen recording |
| `screenshotOn()` | `Future<bool>` | Release the prevention claim taken by `screenshotOff()` (protection stays on while an overlay mode is active) |
| `toggleScreenshot()` | `Future<bool>` | Toggle screenshot protection on/off |
| `toggleScreenshotWithImage()` | `Future<bool>` | Toggle image overlay mode (returns new state) |
| `toggleScreenshotWithBlur({double blurRadius = 30.0})` | `Future<bool>` | Toggle blur overlay mode with optional radius (returns new state) |
| `toggleScreenshotWithColor({int color = 0xFF000000})` | `Future<bool>` | Toggle solid color overlay mode with optional ARGB color (returns new state) |
| `startScreenshotListening()` | `Future<void>` | Start monitoring for screenshot events |
| `stopScreenshotListening()` | `Future<void>` | Stop monitoring for screenshot events |
| `startScreenRecordingListening()` | `Future<void>` | Start monitoring for screen recording events |
| `stopScreenRecordingListening()` | `Future<void>` | Stop monitoring for screen recording events |
| `screenshotWithImage()` | `Future<bool>` | Always enable image overlay (idempotent) |
| `screenshotWithBlur({double blurRadius = 30.0})` | `Future<bool>` | Always enable blur overlay (idempotent) |
| `screenshotWithColor({int color = 0xFF000000})` | `Future<bool>` | Always enable color overlay (idempotent) |
| `overlayOff()` | `Future<bool>` | Disable any active overlay mode and release its prevention claim (idempotent; pure no-op when no overlay is active — prevention set via `screenshotOff()` is never affected) |
| `screenshotStream` | `Stream<ScreenshotSnapshot>` | Stream of screenshot and recording activity events |
| **Granular Callbacks** | | |
| `onScreenshotDetected` | `ScreenshotEventCallback?` | Callback fired when a screenshot is detected |
| `onScreenRecordingStarted` | `ScreenshotEventCallback?` | Callback fired when screen recording starts |
| `onScreenRecordingStopped` | `ScreenshotEventCallback?` | Callback fired when screen recording stops |
| `startCallbacks()` | `void` | Start dispatching events to registered callbacks |
| `stopCallbacks()` | `void` | Stop dispatching events (keeps callback assignments) |
| `removeAllCallbacks()` | `void` | Clear all callbacks and stop dispatching |
| `hasActiveCallbacks` | `bool` | Whether callbacks are currently being dispatched |
| **Widgets** | | |
| `SecureWidget` | `StatefulWidget` | Declarative protection — enables on mount, disables on unmount |
| `SecureNavigatorObserver` | `NavigatorObserver` | Per-route protection policies via named route mapping |
| `SecureRegion` | `StatefulWidget` | Experimental — keeps only its child out of screenshots and recordings (iOS, Android) |
| `ObscuredRegion` | `StatefulWidget` | Blurs its child, or hides it with another `ObscuringMethod`, until the user reveals it |
| `ObscuredText` | `StatelessWidget` | A text hidden until the user reveals it, except for the part its `ObscuringMask` leaves readable |
| `ObscuredRegionController` | `ChangeNotifier` | Reveals and hides one or more `ObscuredRegion`s and `ObscuredText`s, optionally hiding them again after a delay |
| `ObscuringMethod` | class | How an `ObscuredRegion` hides its child: `blur` (default), `dots`, `placeholder`, `builder`, or a subclass of your own |
| `ObscuringMask` | class | Which characters an `ObscuredText` hides: `all` (default), `money`, `date`, `ssn`, `phone`, `cardNumber`, `email`, `alphanumeric`, `matching`, `custom`, or a subclass of your own |
| `SecureRouteConfig` | class | Configuration for a route's protection mode, blur radius, and color |
| `OverlayMode` | enum | `none`, `secure`, `blur`, `color`, `image` |

## Contributors

Thanks to everyone who has contributed to this project!

<table>
<tr>
<td align="center"><a href="https://github.com/fonkamloic"><img src="https://github.com/fonkamloic.png" width="60" height="60" style="border-radius:50%" alt="@fonkamloic"><br><sub>@fonkamloic</sub></a></td>
<td align="center"><a href="https://github.com/zhangyuanyuan-bear"><img src="https://github.com/zhangyuanyuan-bear.png" width="60" height="60" style="border-radius:50%" alt="@zhangyuanyuan-bear"><br><sub>@zhangyuanyuan-bear</sub></a></td>
<td align="center"><a href="https://github.com/BranislavKljaic96"><img src="https://github.com/BranislavKljaic96.png" width="60" height="60" style="border-radius:50%" alt="@BranislavKljaic96"><br><sub>@BranislavKljaic96</sub></a></td>
<td align="center"><a href="https://github.com/qk7b"><img src="https://github.com/qk7b.png" width="60" height="60" style="border-radius:50%" alt="@qk7b"><br><sub>@qk7b</sub></a></td>
<td align="center"><a href="https://github.com/T-moz"><img src="https://github.com/T-moz.png" width="60" height="60" style="border-radius:50%" alt="@T-moz"><br><sub>@T-moz</sub></a></td>
</tr>
<tr>
<td align="center"><a href="https://github.com/ggiordan"><img src="https://github.com/ggiordan.png" width="60" height="60" style="border-radius:50%" alt="@ggiordan"><br><sub>@ggiordan</sub></a></td>
<td align="center"><a href="https://github.com/Musaddiq625"><img src="https://github.com/Musaddiq625.png" width="60" height="60" style="border-radius:50%" alt="@Musaddiq625"><br><sub>@Musaddiq625</sub></a></td>
<td align="center"><a href="https://github.com/albertocappellina-intesys"><img src="https://github.com/albertocappellina-intesys.png" width="60" height="60" style="border-radius:50%" alt="@albertocappellina-intesys"><br><sub>@albertocappellina-intesys</sub></a></td>
<td align="center"><a href="https://github.com/kefeh"><img src="https://github.com/kefeh.png" width="60" height="60" style="border-radius:50%" alt="@kefeh"><br><sub>@kefeh</sub></a></td>
<td align="center"><a href="https://github.com/yar-tsar"><img src="https://github.com/yar-tsar.png" width="60" height="60" style="border-radius:50%" alt="@yar-tsar"><br><sub>@yar-tsar</sub></a></td>
</tr>
</table>

## License

BSD 3-Clause License. See [LICENSE](LICENSE) for details.
