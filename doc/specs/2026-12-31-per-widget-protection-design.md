# Per-widget protection: design

Date: 2026-12-31
Issue: [#164](https://github.com/FlutterPlaza/no_screenshot/issues/164)
Status: implemented on `feat/secure-region-164`, experimental, awaiting on-device checks (see [Open items](#open-items))

## Goals

1. Keep **one widget** out of screenshots and screen recordings while the rest of the screen stays capturable (issue #164).
2. Keep a value **hidden on screen** until the user asks to see it, so it cannot be read over their shoulder, the way payroll and banking apps hide a balance.
3. Let the app choose **how** a value is hidden. Blur is the default; dots, a placeholder, or anything the app builds are alternatives.
4. Hide a **text** while leaving readable the part that says what it is: the currency symbol of an amount, the separators of a date or of an identification number, the last four digits of a card. Ship defaults for the common kinds of personal data and let apps define their own.
5. Fail secure. Whatever goes wrong, a protected value is not shown where it can be captured, and a hidden value is not shown at all.

## Non-goals

- Protecting text input. A `TextField` has its own obscuring.
- Protecting anything on desktop or web. No operating system there lets an app leave part of a window out of a capture. `SecureRegion.isSupported` is false and the child is shown unprotected; `SecureWidget` protects the whole window instead.
- Protecting animated content or video. Every change of the child costs a rasterization and a copy to the native side.
- Cryptographic hiding. A blur stops a person, not software; see [Blur strength](#blur-strength).

## The three widgets

| Widget | Library | Protects against | Platforms |
|---|---|---|---|
| `SecureRegion` | `secure_region.dart` | Screenshots, recordings, casting, the app switcher | iOS, Android |
| `ObscuredRegion` (+ `ObscuredRegionController`, `ObscuringMethod`) | `obscured_region.dart` | Onlookers | All |
| `ObscuredText` (+ `ObscuringMask`) | `obscured_text.dart` | Onlookers, for a text, with part of it left readable | All |

They are independent and they compose: `SecureRegion(child: ObscuredText(...))` and `ObscuredRegion(child: SecureRegion(...))` both hide a value on screen and keep it out of captures, hidden or revealed.

## SecureRegion

### Approaches considered

| Approach | Verdict |
|---|---|
| Turn whole-window protection on while the widget is visible | Already exists (`SecureWidget`). Not what #164 asks for: the rest of the screen is lost too. |
| Draw the value natively (a native label inside a secure view) | Works for plain text only. Every style, font and layout feature of Flutter would have to be mirrored. |
| A second, secure window positioned over the widget (Android) | A window is above everything Flutter draws: dialogs, menus and route transitions would be covered. |
| **Rasterize the child off screen and show the pixels in a secure native view** | Chosen. Any widget works, and layout, gestures, focus and semantics stay in Flutter. |

### How it works

```
SecureRegion
└─ Stack
   ├─ Positioned.fill ─ ExcludeSemantics ─ IgnorePointer ─ platform view   (secure native surface)
   └─ _SecureRegionContent (repaint boundary)                              (the child)
      └─ _SecureContentLayer
```

- The child is laid out, hit tested and painted like any other widget, into `_SecureContentLayer`.
- `_SecureContentLayer.addToScene` gives the **on-screen** scene an empty retained offset layer and nothing else. Its children are only added to scenes it builds itself in `toImage`, behind a `_capturing` flag. The child therefore never reaches the surface Flutter puts on screen, which is the surface captures see. `RepaintBoundary.toImage` on an ancestor goes through the same method and gets the same empty layer.
- When the on-screen scene asks the layer to add itself, something below it has changed. The layer reports that through `onChanged`, and the state schedules a copy for after the frame.
- A copy is `toImage` at the device pixel ratio, then `toByteData()` (premultiplied RGBA), then one `update` call on the view's own channel.
- The native view draws the pixels in a surface the operating system leaves out of captures.

### Channel contract

One `MethodChannel` per view: `com.flutterplaza.no_screenshot/secure_region/<viewId>`.

| Call | Arguments | Effect |
|---|---|---|
| `update` | `width`, `height` (pixels), `pixelRatio`, `background` (ARGB int or null), `pixels` (premultiplied RGBA, `width * height * 4` bytes) | Show the pixels at their natural size from the top left corner. Malformed arguments are rejected with `invalid_arguments` and change nothing. |
| `clear` | `background` (ARGB int or null) | Stop showing the last picture. |

Android also receives `{background}` as creation parameters, so the view has a color before its first copy.

### iOS

`SecureRegionView` puts a `CALayer` holding the image inside the canvas layer of a `UITextField` with `isSecureTextEntry`. The system leaves that canvas out of screenshots, recordings and mirroring. Only the field's layer is in the layer tree; the field itself is never in the view hierarchy, where it could attract password AutoFill. The view is see-through wherever the child paints nothing.

- Without a canvas (a future iOS that changes the field's internals), the image layer is not attached at all: the region shows nothing rather than something unprotected.
- An iOS app running on a Mac gets the image in a plain layer, shown but unprotected, as the same technique blanks the whole window there.
- The image layer is hidden on `didEnterBackground` and shown again on `willEnterForeground` / `didBecomeActive`. Dart also empties the view when the app is hidden, but only once it has heard about it; the native observer is what makes the app switcher picture deterministic.

### Android

`SecureRegionView` is a Hybrid Composition platform view around a `SurfaceView` with `setSecure(true)`, drawn with `lockCanvas`. A `SurfaceView` is the only view an app can mark secure by itself: it owns a compositor layer, so the rest of the window stays capturable. Texture-based platform view modes would draw the view into a Flutter texture, straight back into the capturable surface, so Hybrid Composition is required (`initExpensiveAndroidView`).

**The surface must be opaque.** The surface sits behind the window, which punches a hole for it. The hole goes through everything Flutter drew behind the region too. What shows through a transparent surface is whatever lies behind the window, in practice a stale frame of the paused `FlutterSurfaceView` or black, never the live Flutter background. So every draw starts with `drawColor(background, SRC)`.

Putting the surface on top (`setZOrderOnTop`) would blend with Flutter content, but would also cover dialogs and menus. Rejected.

**Fill color.** `SecureRegion.backgroundColor` if set. Otherwise Dart walks up the element tree and alpha-blends the colors of the ancestors that paint a plain one (`ColoredBox`, `PhysicalModel`, `PhysicalShape`, a background `DecoratedBox` with a `BoxDecoration` or `ShapeDecoration` color) until the result is opaque, then falls back to white or black by platform brightness. The color is resolved in `build` and again before every copy, because an ancestor can change color without the region being rebuilt.

### Fail-secure rules

| Situation | Behavior |
|---|---|
| The copy cannot be made, read back or delivered | The native view is emptied (`clear`), the error is reported through `FlutterError.reportError`, the child stays off screen. The copy is tried again when the child changes or the app is resumed. |
| The app is hidden | The native view is emptied at once (`AppLifecycleListener.onHide`), and on iOS the image layer is hidden natively. |
| A copy was in flight when the view was emptied | Dropped: a `_generation` counter goes up with every `clear`, and a copy that started under an older generation is not sent. |
| The app is shown again | The copy is retaken only after the next frame was built. Flutter builds nothing while hidden, so an `ObscuredRegion` that re-hid its child as the app left has not rebuilt yet; copying earlier would bring the revealed picture back. |
| The native view is replaced or disposed mid-copy | The copy is dropped (`identical(channel, _channel)`), `MissingPluginException` is ignored. |
| No secure canvas on iOS | Nothing is shown. |

### What a capture shows

| | Screenshot | Recording / casting | App switcher / recents |
|---|---|---|---|
| iOS | Nothing in place of the child | Nothing | Nothing |
| Android 12+ | Black rectangle | Black rectangle | Black rectangle |
| Android 11 and older | No screenshot at all (the system refuses) | Black rectangle | Black rectangle |

### Limitations

- A platform view, with Hybrid Composition on Android: rendering of the whole Flutter view is slower while a region is on screen.
- On Android the region is an opaque rectangle. It does not fade with route transitions (the page fades, the rectangle does not) and ink splashes do not show through it.
- The copy trails the child by a frame or two. The region is empty until the first copy arrives and again for a moment each time the app returns to the foreground.
- The child is clipped to its bounds and must not contain platform views or textures.
- Overlays the child opens elsewhere (menus, tooltips, selection handles) are ordinary Flutter content.
- A stale fill color is possible on Android when an ancestor changes color while the region is neither rebuilt nor repainted. `backgroundColor` avoids the guess.

## ObscuredRegion

`ObscuredRegion(child, controller, method, toggleOnTap, semanticsLabel)`.

- Hidden by default. Tapping reveals and hides, unless `toggleOnTap` is false.
- `ObscuredRegionController` (`reveal`, `obscure`, `toggle`, `isObscured`, `autoObscureAfter`) drives one or more regions, from a button or from code, and can hide them again after a delay.
- Hidden again when the app is hidden. `hidden`, not `inactive`: a system dialog over the app, such as the biometric prompt that confirms a reveal, must not hide the value again.
- While hidden, the method's output is wrapped in `IgnorePointer`, `ExcludeSemantics` and `SelectionContainer.disabled`, and the region announces `semanticsLabel` instead.
- The child keeps its state through a `GlobalKey` as it moves in and out of whatever the method wraps it in.

### ObscuringMethod

An abstract class with one method, `Widget build(BuildContext context, Widget child)`.

| Method | While hidden |
|---|---|
| `ObscuringMethod.blur({sigma})`, the default | The child, blurred in place |
| `ObscuringMethod.dots({color})` | A row of dots; the child is laid out but not painted |
| `ObscuringMethod.placeholder(widget)` | A widget in the child's bounds; the child is laid out but not painted |
| `ObscuringMethod.builder(fn)` | Whatever `fn` returns |
| A subclass | Whatever its `build` returns |

The built-in methods implement `==`, so rebuilding with an equal method changes nothing.

### Blur

`ObscuringBlur` (internal, `lib/src/obscuring_blur.dart`) pushes an `ImageFilterLayer` with a Gaussian blur inside two `ShaderMaskLayer`s and a `ClipRectLayer`.

- Sigma: the one given, or `clamp(0.3 * shortestSide, 4, 24)` logical pixels. A line of text is about 1.4 times as tall as its font size, so every glyph is spread over its neighbors whatever the size of the text; the upper bound keeps large children from turning into a flat color.
- The blur stays inside the bounds of the child and fades out towards them (a margin of `min(sigma, shortestSide / 4)`). A `SecureRegion` cannot show anything outside its bounds, so without this a blurred region would look different inside one, with a hard edge.

### Blur strength

A blur keeps a value from people. It is not a cryptographic transform: the blurred pixels are on screen, a screenshot contains them, and a short number in a known font can in principle be worked out from them. The README says so. Where that matters, the value goes in a `SecureRegion` as well, or is hidden with a method that does not paint it (`dots`, `obscuringCharacter`).

The hidden value also keeps its size, so its length can be guessed. That is the price of nothing moving when the value is revealed.

### Nesting with SecureRegion: ObscuringScope

A filter around a platform view cannot reach what the view shows. So an `ObscuredRegion` publishes its method through an inherited widget (`ObscuringScope`, internal), and a `SecureRegion` below it applies that method to its own content, inside the copy. Both nestings then behave alike:

- `ObscuredRegion(child: SecureRegion(child: x))`: the region's copy is blurred (or shows dots, and so on).
- `SecureRegion(child: ObscuredRegion(child: x))`: the obscured region is simply part of what is copied.

A revealed region inside a hidden one passes the outer method on, so revealing an inner region shows nothing while an outer one is hidden. A method that does not paint the child (`dots`, `placeholder`) does not paint the platform view either, which takes the native view off screen.

## ObscuredText

`ObscuredText(data, mask, obscuringCharacter, blurSigma, controller, toggleOnTap, semanticsLabel, style, textAlign, textDirection, softWrap, overflow, maxLines, textScaler)`. Built on `ObscuredRegion`, so reveal, controllers, lifecycle and accessibility are the same.

### ObscuringMask

An abstract class with one method, `Iterable<TextRange> hiddenRanges(String text)`, in UTF-16 code units.

| Mask | Hides | Example |
|---|---|---|
| `all`, the default | Everything | `▒▒▒▒▒▒▒▒▒▒▒▒▒▒` |
| `money` | From the first digit to the last, separators included | `$▒▒▒▒▒▒▒▒`, `▒▒▒▒▒▒ EUR`, `-$▒▒▒▒▒` |
| `date` | Letters and digits | `▒▒/▒▒/▒▒▒▒` |
| `ssn` | Letters and digits | `▒▒▒-▒▒-▒▒▒▒` |
| `phone` | Letters and digits | `+▒ (▒▒▒) ▒▒▒-▒▒▒▒` |
| `cardNumber` | All but the last four letters and digits | `▒▒▒▒ ▒▒▒▒ ▒▒▒▒ 4242` |
| `email` | The name except its first character | `j▒▒▒▒▒▒@example.com` |
| `alphanumeric({keepFirst, keepLast})` | Letters and digits, except the first and last few | |
| `matching(pattern)` | What the pattern matches | |
| `custom(fn)` | The ranges `fn` returns | |

Decisions behind the defaults:

- **Money hides the separators too.** Left readable, the grouping of `▒,▒▒▒.▒▒` would say how large the amount is. The sign and the currency stay readable.
- **SSN hides every digit.** Tax documents show the last four; that is `ObscuringMask.alphanumeric(keepLast: 4)`, one argument away, and the safer choice is the default.
- **Card number keeps the last four digits**, which is how cards are identified everywhere.
- **Email keeps one character and the domain.** A one-character name is hidden.
- Digits are `\p{Nd}` and letters `\p{L}`, so Arabic-Indic digits and non-Latin scripts are covered.

Rules the widget applies to whatever a mask returns:

- Ranges may come in any order and may overlap. Invalid or out-of-range ones are ignored.
- A character (grapheme cluster) that is partly inside a range is hidden. Characters are never split.
- **A mask that hides nothing of a non-empty text hides all of it.** A value in a format the mask does not recognize must not end up on screen.
- `alphanumeric` with no more letters and digits than it is asked to keep returns nothing, and so hides everything.

### Rendering

Blur mode, the default: two copies of the text with identical layout, stacked.

1. One with only the hidden runs painted, wrapped in `ObscuringBlur` (sigma `blurSigma ?? max(4, 0.4 * scaled font size)`).
2. Above it, one with only the readable runs painted.

A run that is not painted in a copy keeps its place through a transparent style (transparent `color` or `foreground` paint, transparent `decorationColor`, no `shadows`). Nothing moves when the text is revealed, and the readable part stays sharp.

`obscuringCharacter` mode: each hidden character is replaced by the given one, as in `•••• •••• •••• 4242`. Nothing of the value is painted. The text may change width when revealed.

## Testing

### Dart

`flutter test`: 246 tests, all passing; line coverage 96.5% (CI requires 75%).

| File | Tests | Covers |
|---|---|---|
| `test/secure_region_test.dart` | 62 | Nothing of the child in Flutter's own image; copy on repaint, nested repaint boundaries, pixel ratio changes; interaction; failure, hide, show, resume; generation drop; child state; scope nesting; Android fill; unsupported platforms |
| `test/obscured_region_test.dart` | 30 | Every method, their equality, blur bounds and sigma, taps, controllers, lifecycle, semantics, selection, nesting |
| `test/obscured_text_test.dart` | 21 | Every mask, fail-secure rule, grapheme safety, blur structure, no movement on reveal, sigma, unpainted style, `obscuringCharacter`, text settings |

The native side is faked at the platform-view and method-channel level; images are read back with `toImage` and compared pixel by pixel.

Mutation checks, each applied to a scratch copy and each caught by at least one test: scope not applied by `SecureRegion`; generation not checked; not emptied on hide; not emptied on failure; recopy on show without waiting for a frame; outer method not passed through a revealed region; mask that hides nothing shows everything; readable copy also paints hidden runs; blur not clipped; no retry on resume; region not hidden with the app; hidden child interactive; hidden child readable by accessibility; money mask keeps separators; child painted on screen; fill not sent with `clear`; fill not looked up at copy time.

### iOS native (`example/ios/RunnerTests`)

18 tests on the simulator, all passing; 11 of them for `SecureRegionView`: the image is in the layer tree but missing from `drawHierarchy` snapshots while an unprotected neighbor is captured; natural size; malformed updates; touches pass through; `update` and `clear` over the channel; unknown calls; the image leaves the screen while the app is in the background and returns afterwards. Removing the body of `clear()` fails two of them.

### On emulators and the simulator

| Check | Android 16 (API 36) | Android 11 (API 30) | iOS simulator |
|---|---|---|---|
| Hidden state on the display: sharp `$`, `/`, `-`, last four digits; the rest blurred | OK | OK | OK |
| Automatic fill matches the card, no `backgroundColor` given | OK | OK | n/a (see-through) |
| Both nestings look alike | OK | OK | OK |
| First reveal after a fresh install shows the values at +1 s and +3 s | OK | OK | OK at +3 s |
| System screenshot, hidden and revealed | Black rectangles | None taken | n/a |
| Screen recording, revealed | Black rectangles | Black rectangles | n/a |
| Recents thumbnail after leaving with values revealed | Black rectangles | not rerun | n/a |
| Back in the app after leaving with values revealed | Hidden at +1 s and +3 s | Hidden at +1 s and +3 s | Hidden, and drawn again, at +0.7 s and +2.2 s |
| Route push and pop | No ghost regions; regions do not fade with the page | not rerun | not checked |
| Release build (lint, R8) | Builds | | |

Android 12L (API 32) behaved like Android 16 with the first version of the native view.

The simulator does not enforce secure layers for host-level screenshots, so capture behavior on iOS rests on the native snapshot test above and on a device check.

### The first-reveal investigation

One early Android 16 run showed dots where revealed values should have been, three seconds after the first reveal following an install. Nineteen instrumented repetitions (with and without clearing app data, with and without a prior screenshot) all displayed the values. The logs showed both message orders (`update` before or after `surfaceCreated`), both handled. The likely cause was a capture inside the window in which the then-transparent surface showed the stale Flutter frame behind the window. The opaque fill removes that state; with the final build the first reveal after a fresh install was correct at +1 s on both Android versions.

## Open items

1. **On-device checks.** Not possible from the development machine:
   - iPhone: screenshot and screen recording leave the values out, hidden and revealed; the app switcher card shows no value after leaving with values revealed; no revealed value flashes when returning.
   - A physical Android phone, preferably one on which Flutter uses Vulkan: black rectangles in screenshots and recordings, correct colors, no flicker while scrolling.
2. **Android 11 and older** refuse the whole screenshot while a region is visible. That is the platform's behavior for any secure layer and is documented, but apps may want to know before adopting the widget.
3. **`semanticsLabel`** defaults to the English word "Hidden". Apps pass a translation.
4. The feature is marked experimental in the dartdoc, the README and the changelog until the device checks are in.
