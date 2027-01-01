# no_screenshot

<p align="center">
<a href="https://github.com/FlutterPlaza/no_screenshot/actions/workflows/main.yaml"><img src="https://github.com/FlutterPlaza/no_screenshot/actions/workflows/main.yaml/badge.svg?branch=development" alt="CI"></a>
<a href="https://codecov.io/gh/FlutterPlaza/no_screenshot"><img src="https://codecov.io/gh/FlutterPlaza/no_screenshot/branch/development/graph/badge.svg?token=C96E93VG2W" alt="Codecov"></a>
<a href="https://pub.dev/packages/no_screenshot"><img src="https://img.shields.io/pub/v/no_screenshot.svg" alt="Pub"></a>
<a href="https://github.com/FlutterPlaza/no_screenshot"><img src="https://img.shields.io/github/stars/FlutterPlaza/no_screenshot.svg?style=flat&logo=github&colorB=deeppink&label=stars" alt="Star on Github"></a>
</p>

Keep sensitive content out of screenshots and screen recordings, and away from people looking at the screen. `no_screenshot` blocks and detects captures of the whole app, keeps a single widget out of them, hides values until the user asks to see them, and covers the app in the app switcher. For Android, iOS, macOS, Linux, Windows and Web.

| Block screenshots | Detect screenshots | Cover the app switcher |
|:---:|:---:|:---:|
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_on_off_android.gif" width="220" alt="Screenshots switched off and on"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/screenshot_monitoring_android.gif" width="220" alt="A screenshot being detected"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/image_overlay_android.gif" width="220" alt="An image shown in place of the app in the app switcher"> |
| **Hide values on screen** | **Reveal them on tap** | **A screenshot of either** |
| <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_hidden_android.png" width="220" alt="A pay statement with its values blurred"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_revealed_android.png" width="220" alt="The same pay statement with its values revealed"> | <img src="https://raw.githubusercontent.com/FlutterPlaza/no_screenshot/development/doc/gifs/per_widget_screenshot_android.png" width="220" alt="A screenshot of the pay statement with black rectangles in place of the values"> |

More demos: [iOS on/off](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/gifs/screenshot_on_off_ios.gif) · [iOS detection](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/gifs/screenshot_monitoring_ios.gif) · [iOS app switcher](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/gifs/image_overlay_ios.gif) · [right-to-left on iOS](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/gifs/rtl_support_ios.gif) · [everything on macOS](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/gifs/all_features_macos.gif)

## Features

| Feature | With | Android | iOS | macOS | Linux | Windows | Web |
|---|---|:---:|:---:|:---:|:---:|:---:|:---:|
| Block screenshots and screen recording | `screenshotOff()`, `screenshotOn()`, `toggleScreenshot()` | ✅ | ✅ | ✅ | ⚠️ | ✅ | ⚠️ |
| Detect screenshots | `screenshotStream`, `onScreenshotDetected` | ✅ | ✅ | ✅ | ✅ | ✅ | ⚠️ |
| Detect screen recording, start and stop | `screenshotStream`, `onScreenRecordingStarted`, `onScreenRecordingStopped` | ✅ | ✅ | ⚠️ | ⚠️ | ⚠️ | ❌ |
| Screenshot details: time and source app | `ScreenshotSnapshot` | ✅ | ✅ | ✅ | ✅ | ❌ | ❌ |
| Screenshot file path | `ScreenshotSnapshot.screenshotPath` | ❌ | ❌ | ✅ | ✅ | ❌ | ❌ |
| Cover the app in the app switcher with an image, a blur or a color | `screenshotWithImage()`, `screenshotWithBlur()`, `screenshotWithColor()`, `overlayOff()` | ✅ | ✅ | ✅ | ⚠️ | ❌ | ⚠️ |
| Protect a page for as long as it is shown | `SecureWidget` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Protect by route | `SecureNavigatorObserver` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Keep one widget out of captures (experimental, see its [limitations](#limitations-of-secureregion)) | `SecureRegion` | ✅ | ✅ | ❌ | ❌ | ❌ | ❌ |
| Hide a value on screen until the user reveals it | `ObscuredRegion`, `ObscuredText` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Left-to-right and right-to-left layouts | | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

✅ supported · ⚠️ best effort, see [platform notes](#platform-notes) · ❌ not available

## Install

```yaml
dependencies:
  no_screenshot: ^2.2.0
```

Needs Flutter 3.44 or later. Works with CocoaPods and with Swift Package Manager. Coming from an older version? See the [upgrade notes](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/guide.md#installation).

## Usage

### Block screenshots and screen recording

```dart
import 'package:no_screenshot/no_screenshot.dart';

final noScreenshot = NoScreenshot.instance;

await noScreenshot.screenshotOff(); // block
await noScreenshot.screenshotOn(); // allow again
await noScreenshot.toggleScreenshot();
```

The plugin keeps track of the state itself: there is no need to follow `didChangeAppLifecycleState`.

### Detect screenshots and screen recording

```dart
noScreenshot.screenshotStream.listen((snapshot) {
  if (snapshot.wasScreenshotTaken) debugPrint('Screenshot taken');
  if (snapshot.isScreenRecording) debugPrint('The screen is being recorded');
});

await noScreenshot.startScreenshotListening();
await noScreenshot.startScreenRecordingListening();
```

Or one callback per event, fed by the same monitoring:

```dart
noScreenshot.onScreenshotDetected = (snapshot) => debugPrint('Screenshot');
noScreenshot.onScreenRecordingStarted = (snapshot) => debugPrint('Recording');
noScreenshot.onScreenRecordingStopped = (snapshot) => debugPrint('Stopped');
noScreenshot.startCallbacks();
```

Monitoring is off until you start it, and `stopScreenshotListening()` and `stopScreenRecordingListening()` end it.

### Cover the app in the app switcher

```dart
await noScreenshot.screenshotWithBlur(blurRadius: 30); // the screen, blurred
await noScreenshot.screenshotWithColor(color: 0xFF000000); // a solid color
await noScreenshot.screenshotWithImage(); // an image of yours
await noScreenshot.overlayOff();
```

One overlay is active at a time, and screenshots are blocked while it is. `toggleScreenshotWithBlur()`, `toggleScreenshotWithColor()` and `toggleScreenshotWithImage()` switch one on and off. The image is `android/app/src/main/res/drawable/no_screenshot_image.png` on Android and an image set named `NoScreenshotImage` in the asset catalog on iOS and macOS.

### Protect a page or a route

```dart
import 'package:no_screenshot/overlay_mode.dart';
import 'package:no_screenshot/secure_navigator_observer.dart';
import 'package:no_screenshot/secure_widget.dart';

// For as long as the widget is in the tree:
SecureWidget(mode: OverlayMode.secure, child: PaymentPage())

// By route name:
MaterialApp(
  navigatorObservers: [
    SecureNavigatorObserver(
      policies: {
        '/payment': SecureRouteConfig(mode: OverlayMode.secure),
        '/profile': SecureRouteConfig(mode: OverlayMode.blur, blurRadius: 50),
      },
    ),
  ],
)
```

The modes are `none`, `secure` (captures are blocked), `blur`, `color` and `image`.

### Protect a single value

```dart
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/obscured_text.dart';
import 'package:no_screenshot/secure_region.dart';

// Left out of screenshots and recordings (iOS and Android, experimental):
SecureRegion(child: Text(accountNumber))

// Blurred on screen until the user taps it:
ObscuredRegion(child: Text(balance))

// A text whose format stays readable: $▒▒▒▒▒▒▒▒   ▒▒/▒▒/▒▒▒▒   ▒▒▒▒ ▒▒▒▒ ▒▒▒▒ 4242
ObscuredText('\$4,250.00', mask: ObscuringMask.money)
ObscuredText('04/23/1987', mask: ObscuringMask.date)
ObscuredText('4242 4242 4242 4242', mask: ObscuringMask.cardNumber)

// Both: hidden from onlookers and left out of captures.
SecureRegion(child: ObscuredText(netPay, mask: ObscuringMask.money))
```

- **Masks:** `money`, `date`, `ssn`, `phone`, `cardNumber`, `email`, `alphanumeric`, `matching`, `custom`, or your own. A mask that finds nothing to hide hides everything.
- **How a value is hidden:** blurred by default; `ObscuringMethod.dots()`, `.placeholder()` and `.builder()` are built in, and you can write your own.
- **Revealing:** a tap, or an `ObscuredRegionController` for one button over several values, for revealing from code, and for hiding again after a delay. Values are hidden again whenever the app leaves the screen.
- **In a capture,** the child of a `SecureRegion` is missing on iOS and a black rectangle on Android 12 and later. Android 11 and older refuse the whole screenshot while a region is visible.
- A blur keeps a value from people, not from a screenshot. Put it in a `SecureRegion` for that.

#### Limitations of `SecureRegion`

`SecureRegion` is experimental. Before you rely on it:

- **On Android, the app can freeze while its window is resized continuously,** as when the edge of a freeform or desktop-mode window is dragged. It can happen once Flutter has drawn something over a region: a dialog, a menu, or the blur of an `ObscuredRegion` around it. Put the `SecureRegion` on the outside, as above, to avoid the last of these. The cause is a deadlock in Flutter's engine ([flutter/flutter#196508](https://github.com/flutter/flutter/issues/196508)) that the plugin cannot prevent. Rotating the device has not caused it in testing.
- **On Android, a region slows rendering down** while it is on screen, and it is an opaque rectangle.
- **A region trails its child by a frame or two,** and is empty for a moment when it comes back on screen. It suits values that rarely change, not animations or video.
- **Only what the child paints in place is protected,** not the menus, tooltips or other overlays it opens. It must not contain platform views, textures, a `Navigator` or an `Overlay`.
- **On macOS, Linux, Windows and the Web the child is shown unprotected** (check `SecureRegion.isSupported`), and so it is in an iOS app running on a Mac.

The [guide](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/guide.md#secureregion-keep-one-widget-out-of-captures) has the full list.

## Platform notes

- **Linux and Web** have no way to block a capture. Protection and overlays are tracked and reported there, and the Web adds deterrents (no context menu, PrintScreen intercepted, no text selection), but screenshots still succeed. Detecting screenshots works on Linux; on the Web it is a guess, from the page being hidden.
- **Windows** blocks captures and has no overlays for the app switcher; the taskbar and Alt+Tab show the app's icon instead of its content while protection is on.
- **Screen recording** is detected by the system on iOS and on Android 15 and later. Android 14 reports the start only, older versions nothing. macOS, Linux and Windows look for known recording apps, which is best effort.
- **`screenshotPath`** is filled in on macOS and Linux only. Use `wasScreenshotTaken` to detect a screenshot anywhere.

## More

- [Guide](https://github.com/FlutterPlaza/no_screenshot/blob/development/doc/guide.md): every feature in detail, what each platform does, limitations, upgrade notes
- [API reference](https://pub.dev/documentation/no_screenshot/latest/)
- [Example app](https://github.com/FlutterPlaza/no_screenshot/tree/development/example)
- [Changelog](https://pub.dev/packages/no_screenshot/changelog)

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
<tr>
<td align="center"><a href="https://github.com/mentz-sk"><img src="https://github.com/mentz-sk.png" width="60" height="60" style="border-radius:50%" alt="@mentz-sk"><br><sub>@mentz-sk</sub></a></td>
<td align="center"><a href="https://github.com/paulanatoleclaudot-betclic"><img src="https://github.com/paulanatoleclaudot-betclic.png" width="60" height="60" style="border-radius:50%" alt="@paulanatoleclaudot-betclic"><br><sub>@paulanatoleclaudot-betclic</sub></a></td>
<td align="center"><a href="https://github.com/felixjunghans"><img src="https://github.com/felixjunghans.png" width="60" height="60" style="border-radius:50%" alt="@felixjunghans"><br><sub>@felixjunghans</sub></a></td>
</tr>
</table>

## License

BSD 3-Clause License. See [LICENSE](LICENSE) for details.
