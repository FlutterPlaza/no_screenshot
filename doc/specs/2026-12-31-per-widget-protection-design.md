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
   ├─ Positioned.fill ─ ExcludeFocus ─ ExcludeSemantics ─ IgnorePointer ─ platform view   (secure native surface)
   └─ _SecureRegionContent (repaint boundary)                                             (the child)
      └─ _SecureContentLayer
         └─ _SecureRegionMarker ─ the child
```

- The child is laid out, hit tested and painted like any other widget, into `_SecureContentLayer`.
- `_SecureContentLayer.addToScene` gives the **on-screen** scene an empty retained offset layer and nothing else. Its children are only added to scenes it builds itself in `toImage`, behind a `_capturing` flag. The child therefore never reaches the surface Flutter puts on screen, which is the surface captures see. `RepaintBoundary.toImage` on an ancestor goes through the same method and gets the same empty layer.
- When the on-screen scene asks the layer to add itself, something below it has changed. The layer reports that through `onChanged`, and the state schedules a copy for after the frame.
- A copy is `toImage` at the device pixel ratio, then `toByteData()` (premultiplied RGBA), then one `update` call on the view's own channel.
- The native view draws the pixels in a surface the operating system leaves out of captures.
- The native view takes no input of any kind. Pointers go through it (`IgnorePointer`, and `isUserInteractionEnabled = false` / a non-clickable view natively), accessibility does not see it, and `ExcludeFocus` keeps it out of keyboard traversal: a platform view brings a focus node of its own, and without this "next" on the keyboard would stop on a view that shows nothing to type in and close the keyboard.
- A `SecureRegion` inside another one finds `_SecureRegionMarker` above it and builds nothing but its child. The outer region could not have copied a native view belonging to the inner one, so the inner child would never have been shown.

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
- The image layer is hidden on `didEnterBackground` and shown again on `willEnterForeground` / `didBecomeActive`. Dart also empties the view when the app is hidden, but only once it has heard about it; the native observer is what makes the app switcher picture deterministic. The layer comes back holding whatever Dart left in it, which is nothing once Dart has handled the hide (see *What the native views keep* below).
- The field is forced left to right (`semanticContentAttribute = .forceLeftToRight`, `textAlignment = .left`), as the one behind whole-window protection is, whose canvas iOS 26 moves in a right-to-left app (flutter/flutter#175523). For this view it is a precaution: the field has no size, and in a forced right-to-left run on the iOS 26.2 simulator the copies were in place with and without the two attributes.
- A copy larger than 16 384 pixels on a side is rejected.

### Android

`SecureRegionView` is a Hybrid Composition platform view around a `SurfaceView` with `setSecure(true)`, drawn with `lockCanvas`. A `SurfaceView` is the only view an app can mark secure by itself: it owns a compositor layer, so the rest of the window stays capturable. Texture-based platform view modes would draw the view into a Flutter texture, straight back into the capturable surface, so Hybrid Composition is required (`initExpensiveAndroidView`).

**The surface must be opaque.** The surface sits behind the window, which punches a hole for it. The hole goes through everything Flutter drew behind the region too. What shows through a transparent surface is whatever lies behind the window, in practice a stale frame of the paused `FlutterSurfaceView` or black, never the live Flutter background. So every draw starts with `drawColor(background, SRC)`.

Putting the surface on top (`setZOrderOnTop`) would blend with Flutter content, but would also cover dialogs and menus. Rejected.

The view is not focusable, not clickable and not important for accessibility. A copy larger than 16 384 pixels on a side is rejected, as on iOS; the byte count is checked in 64 bits.

The surface is destroyed when the window is stopped and created again when it is back. The view then redraws what it holds, which is the fill alone once Dart has handled the hide (see *What the native views keep* below).

**Fill color.** `SecureRegion.backgroundColor` if set. Otherwise Dart walks up the element tree and alpha-blends the colors of the ancestors that paint a plain one (`ColoredBox`, `PhysicalModel`, `PhysicalShape`, a background `DecoratedBox` with a `BoxDecoration` or `ShapeDecoration` color) until the result is opaque, then falls back to white or black by platform brightness. The color is resolved in `build` and again before every copy, because an ancestor can change color without the region being rebuilt.

### Fail-secure rules

One invariant carries all of them: **the native view holds either nothing or a picture of the child as Flutter is drawing it now.** A picture is "now" for as long as the child is painted every time it changes. That stops in two situations, and in both the picture is dropped before it can go stale:

- **The app is hidden.** Flutter draws no frames. Whatever changes in the meantime (an `ObscuredRegion` hiding its child as the app leaves, a timer hiding it later) only reaches what the child paints once a frame is drawn again.
- **The child is not painted.** Under an opaque route, in an `IndexedStack` tab that is not selected, inside `Offstage` or an invisible `Visibility`, scrolled out of a list's viewport: Flutter keeps the child's layer but skips painting it, so a change is not painted until the child is drawn again, in the same frame that puts the native view back on screen.

| Situation | Behavior |
|---|---|
| The copy cannot be made, read back or delivered | The native view is emptied (`clear`), the error is reported through `FlutterError.reportError`, the child stays off screen. The copy is tried again when the child changes or the app is resumed. |
| A copy is wanted but there is nothing to copy (the child is not painted, or has no size) | The native view is emptied. |
| The app is hidden (`hidden`, `paused`, `detached`) | The native view is emptied at once and the region is *suspended*: nothing is copied, whatever asks for it. On iOS the image layer is also hidden natively. |
| The app is shown again (from any of those states, `detached → resumed` included, which skips `hidden`) | The region stays suspended until a frame has been drawn, then copies. Flutter builds nothing while hidden, so an `ObscuredRegion` that re-hid its child as the app left has not rebuilt yet; copying earlier would bring the revealed picture back. If the app is hidden again before that frame, the wait starts over. |
| A region is created while the app is hidden | It starts out suspended. |
| The child stops being painted | The native view is emptied after the frame in which that happened. The layer reports `attach` / `detach`; repainting what is around the region detaches and re-attaches it within one frame, so only where the layer is at the end of the frame counts. |
| The child is painted again | A copy is taken, changed or not: the layer can come back exactly as it was, with nothing else asking for one. |
| A copy was in flight when the view was emptied | Dropped: a `_generation` counter goes up every time the view is emptied, and a copy that started under an older generation is not sent. |
| The native view is replaced or disposed mid-copy | The copy is dropped (`identical(channel, _channel)`), `MissingPluginException` is ignored. |
| The view cannot be emptied | Reported through `FlutterError.reportError`. Neither native implementation has a way to fail here. |
| No secure canvas on iOS | Nothing is shown. |

The state keeps track of whether the view was last told to show something (`_nativeEmpty`), so emptying an empty view sends nothing.

**The messages are not tied to the frame.** `clear` and `update` travel on a method channel, while the frame goes through the raster thread. A view is emptied as soon as the frame in which its child stopped being painted has been built, which can be before that frame is on screen: on the Android emulator, in a debug build, the values of a page that was covered without a transition went out six to eight frames before the covering page appeared. With a transition the page is covered by the time its route stops being painted, and nothing of this shows. Emptying later instead would reopen the gap the rule exists to close.

**What the native views keep.** Neither native view forgets its picture by itself. iOS hides the layer in the background and shows it again afterwards; Android redraws its bitmap when the surface is created again. Both bring back whatever Dart last left there. That is nothing once Dart has handled the app being hidden, and until Dart has handled it nothing else has changed either: an `ObscuredRegionController` hides its regions in the same dispatch of the lifecycle change in which the region sends `clear`, and anything that changes later (a timer, a response from the network) changes after it. A native view that dropped its picture on its own would have to ask Dart for a new one wherever Dart is not told about the background (a host app that does not forward the lifecycle to Flutter), or stay empty there. Considered and left out: it adds a message in the other direction and closes nothing.

**Alternative considered: keep the picture while the child is not painted.** It would spare the moment of emptiness when a region scrolls back into view or its tab is selected again. It needs a way to know, before the frame that shows the view again is presented, that the picture is still right. The child's own repaint boundary sees a change made while it was away (`paint` is called in that frame), but not a change painted in the very frame in which it was taken away, when a repaint boundary inside the child is what repainted: nothing is composited, so nothing asks for a copy, and no release-mode API says that the layer subtree changed. Closing that hole takes a last copy on the way out plus a gate that keeps the platform view out of the scene until a `clear` is acknowledged. That is three moving parts for a cosmetic gain on a widget whose first frame is empty anyway (and on Android the `SurfaceView` is recreated when it comes back, so most of the gain is lost there). Rejected in favor of the rule above, which has no ordering assumptions: the view is emptied a whole frame before it can be seen again.

### What a capture shows

| | Screenshot | Recording / casting | App switcher / recents |
|---|---|---|---|
| iOS | Nothing in place of the child | Nothing | Nothing |
| Android 12+ | Black rectangle | Black rectangle | Black rectangle |
| Android 11 and older | No screenshot at all (the system refuses) | Black rectangle | Black rectangle |

### Limitations

- A platform view, with Hybrid Composition on Android: rendering of the whole Flutter view is slower while a region is on screen.
- On Android the region is an opaque rectangle. It does not fade with route transitions (the page fades, the rectangle does not) and ink splashes do not show through it.
- The copy trails the child by a frame or two. The region is empty until the first copy arrives and again for a moment each time it comes back on screen: the app returns to the foreground, the page above it is closed, its tab is selected, it scrolls back into view. With a route transition the copy arrives while the page above is still moving away.
- The child is clipped to its bounds and must not contain platform views or textures. A region inside another one is part of it.
- Overlays the child opens elsewhere (menus, tooltips, selection handles) are ordinary Flutter content.
- A stale fill color is possible on Android when an ancestor changes color while the region is neither rebuilt nor repainted. `backgroundColor` avoids the guess.

## ObscuredRegion

`ObscuredRegion(child, controller, method, toggleOnTap, semanticsLabel)`.

- Hidden by default. Tapping reveals and hides, unless `toggleOnTap` is false.
- `ObscuredRegionController` (`reveal`, `obscure`, `toggle`, `isObscured`, `autoObscureAfter`) drives one or more regions, from a button or from code, and can hide them again after a delay.
- Hidden again when the app leaves the screen (`hidden`, `paused`, `detached`). Not on `inactive`: a system dialog over the app, such as the biometric prompt that confirms a reveal, must not hide the value again.
- **The controller watches the app, not the region.** A controller often outlives the regions it drives: revealed on one page, it must not still be revealed when the user comes back the next day and opens that page again, although no region was mounted when the app left. The controller holds an `AppLifecycleListener` for as long as it is revealed, and drops it when it is obscured or disposed, so a controller that is never disposed does not stay registered past the next time the app is hidden. Where no binding exists (a unit test of app logic, code that runs before `runApp`) it does without, and tries again on the next `reveal` or `addListener`.
- While hidden, the method's output is wrapped in `IgnorePointer`, `ExcludeSemantics` and `SelectionContainer.disabled`, and the region announces `semanticsLabel` instead.
- `ExcludeFocus(excluding: obscured)` sits around the child in both states. `IgnorePointer` does not stop the keyboard: without this, Tab reaches a hidden field or button, Enter presses it, and "select all" then "copy" read it. Because the widget stays in place while the child is revealed, a field that has the focus loses it, and the keyboard, at the moment it is hidden.
- A method changes what Flutter paints. A platform view inside the child is drawn by the platform and is not blurred; `dots` and `placeholder`, which do not paint the child, hide it.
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

- Sigma: the one given, or `clamp(0.3 * shortestSide, 4, 120)` logical pixels. A line of text is about 1.4 times as tall as its font size, so every glyph is spread over its neighbors whatever the size of the text. The blur has to grow with what it hides: with the first version's ceiling of 24, digits could be guessed at a font size of 144 and read at 240. The ceiling of 120 is there for the engine and is only reached by a child over 400 pixels along its shorter side.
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
- Numerals are `\p{N}` and letters `\p{L}`, so Arabic-Indic digits, non-Latin scripts, fractions (`½`) and Roman numerals (`Ⅻ`) are covered.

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

`flutter test`: 276 tests, all passing; line coverage 97.3% (CI requires 75%). `dart format` and `flutter analyze` are clean apart from four deprecation notices in the example that were there before; `dart doc` reports nothing in the new files.

| File | Tests | Covers |
|---|---|---|
| `test/secure_region_test.dart` | 86 | Nothing of the child in Flutter's own image; copy on repaint, nested repaint boundaries, pixel ratio changes; interaction; failure of a copy and of a `clear`; the app hidden, shown, hidden again before a frame, back from `detached`; a region created while hidden; nothing copied before the first frame after a return; the child covered by a page, offstage, scrolled out of view, left without a size; generation drop; keyboard focus; a region inside a region; child state; scope nesting; Android fill; unsupported platforms |
| `test/obscured_region_test.dart` | 35 | Every method, their equality, blur bounds and sigma, taps, keyboard focus, controllers with and without a region mounted, lifecycle, semantics, selection, nesting |
| `test/obscured_text_test.dart` | 21 | Every mask, fail-secure rule, grapheme safety, blur structure, no movement on reveal, sigma, unpainted style, `obscuringCharacter`, text settings |
| `test/obscured_region_controller_test.dart` | 1 | A controller where no app is running (no binding) |

The native side is faked at the platform-view and method-channel level; images are read back with `toImage` and compared pixel by pixel. The lifecycle tests send the states over `flutter/lifecycle` as the engine does, and tell apart what happens with and without a frame in between.

Mutation checks. Thirty-five deliberate breakages, each applied to a scratch copy, each caught by at least one test:

- `SecureRegion`: child painted on screen; scope not applied; generation not checked; not emptied when the app is hidden; not emptied on failure; copy on show without waiting for a frame; copy made while suspended; a region built while the app is hidden copies at once; nothing resumes after the app is shown; resume not rescheduled after a hide before the frame; no retry on resume; view keeps its picture when the child stops being painted; a child that is not painted is copied all the same; nothing copied when the child is painted again; view keeps its picture when there is nothing to copy; view emptied again although it is empty; view not marked as showing something; fill not sent with `clear`; native view takes the keyboard focus; a region inside another gets a view of its own.
- `ObscuredRegion`: outer method not passed through a revealed region; hidden child interactive; hidden child readable by accessibility; hidden child focusable; controller does not watch the app, when it starts revealed, when it is revealed later; controller keeps watching after `dispose`; `inactive` hides; blur not clipped; blur stops growing at 24.
- `ObscuredText`: mask that hides nothing shows everything; readable copy also paints hidden runs; money mask keeps separators; money mask misses numerals that are not digits.

Two checks of the same condition, each sufficient alone, showed up as surviving mutations in a first run; one of each pair was removed.

### iOS native (`example/ios/RunnerTests`)

19 tests on the simulator, all passing; 12 of them for `SecureRegionView`: the image is in the layer tree but missing from `drawHierarchy` snapshots while an unprotected neighbor is captured; natural size; malformed updates; touches pass through; `update` and `clear` over the channel; unknown calls; the image leaves the screen while the app is in the background and returns afterwards; the secure field is laid out left to right. Removing the body of `clear()` fails two of them.

The Android view has no unit tests (CI does not run any for the plugin's Android code); it is covered by the emulator checks below.

### On emulators and the simulator

Rows marked † were run again with the code as it is after the review.

| Check | Android 16 (API 36) | Android 11 (API 30) | iOS simulator (iOS 26.2) |
|---|---|---|---|
| Hidden state on the display: sharp `$`, `/`, `-`, last four digits; the rest blurred † | OK | OK | OK |
| Automatic fill matches the card, no `backgroundColor` given † | OK | OK | n/a (see-through) |
| Both nestings look alike | OK | OK | OK |
| First reveal after a fresh install shows the values at +1 s and +3 s | OK | OK | OK at +3 s |
| Reveal shows the values at +1 s and +3 s † | OK | OK | OK |
| System screenshot, hidden and revealed † | Black rectangles | None taken | n/a |
| Screen recording, revealed † | Black rectangles | Black rectangles | n/a |
| Recents thumbnail after leaving with values revealed | Black rectangles | not rerun | n/a |
| Back in the app after leaving with values revealed † | Hidden at +1 s and +3 s | Hidden at +1 s and +3 s | Hidden at +0.7 s and +2.2 s; no revealed value in any frame of a recording of the return |
| Route push and pop with the page transition † | No ghost regions; regions do not fade with the page; on the way back the values are there from the first frame recorded | not rerun | On the way back the values are there from the first frame recorded |
| Forced right-to-left interface † | not run | not run | Copies in place, with and without the left-to-right attributes |
| Release build (lint, R8) † | Builds; same captures as the debug build | | |

Android 12L (API 32) behaved like Android 16 with the first version of the native view.

**The stale picture, before and after.** A scratch-only scenario in the example reveals the values, covers the page with another one without a transition, hides the values behind it two seconds later, and uncovers the page; the display is recorded and read frame by frame.

| | Android 16 emulator | iOS simulator |
|---|---|---|
| First version | The revealed values are back on screen for three frames at 60 fps, next to an eye icon that says they are hidden, before the hidden ones replace them | The revealed values are back for one recorded frame |
| After the review | No value in the first frame; the hidden ones two frames later | No value in the first frame; the hidden ones in the next |
| After the review, values left revealed behind the cover | The values are there in the first frame recorded | No value in the first frame; the values in the next |

The simulator does not enforce secure layers for host-level screenshots, so capture behavior on iOS rests on the native snapshot test above and on a device check.

### The first-reveal investigation

One early Android 16 run showed dots where revealed values should have been, three seconds after the first reveal following an install. Nineteen instrumented repetitions (with and without clearing app data, with and without a prior screenshot) all displayed the values. The logs showed both message orders (`update` before or after `surfaceCreated`), both handled. The likely cause was a capture inside the window in which the then-transparent surface showed the stale Flutter frame behind the window. The opaque fill removes that state; with the final build the first reveal after a fresh install was correct at +1 s on both Android versions.

## Review of the first version

An independent review of the first version (commit `f1839d1`) found twelve issues. All were fixed, or documented where the behavior is a limit of the approach, before the device checks.

| # | Severity | Finding | What was done |
|---|---|---|---|
| 1 | Critical | The native view kept its picture while the child was not painted, and a child that was not being painted could still be copied. A value revealed, covered by another page and hidden behind it came back revealed for a moment when the page was uncovered. | The invariant under *Fail-secure rules*: the view is emptied when the child stops being painted, nothing is copied while it is not, and a copy is taken when it is back. Reproduced before the fix and gone after it on the iOS simulator and the Android emulator (see below). |
| 2 | Critical | Copies could be made between the app being hidden and its first frame after being shown again: by the retry of a failed copy on resume, by a copy that was in flight, by a view created while hidden. Each could put a revealed value back on screen after an `ObscuredRegion` had hidden it. | Suspension: nothing is copied from the moment the app is hidden until it has drawn a frame after being shown. |
| 3 | Important | A hidden child could still be reached and used with the keyboard. | `ExcludeFocus` around the child of an `ObscuredRegion`. |
| 4 | Important | The native view was a stop for the keyboard focus. | `ExcludeFocus` around the platform view; the Android view is not focusable. |
| 5 | Important | Hiding again when the app leaves was done by the region, so a controller with no region mounted at that moment stayed revealed. | The controller watches the app. |
| 6 | Important | The default blur stopped growing at a sigma of 24, which left large digits readable. | Proportional to the shorter side up to 120. Rendered at font sizes from 14 to 240 and checked by eye. |
| 7 | Important | In a right-to-left app iOS 26 may lay the secure canvas out from the other side. | The field is forced left to right. Not reproduced: in a forced right-to-left run the copies were in place with and without the change. |
| 8 | Minor | After `detached → resumed`, which skips `hidden`, the region stayed empty until its child repainted. | Any return from a state in which the app is not shown takes the same path. |
| 9 | Minor | A region inside another region was never shown. | It is part of the outer one. |
| 10 | Minor | A native view inside an obscured child is not blurred. | Documented, with the methods that do hide it. |
| 11 | Minor | The money mask left fractions such as `½` readable. | Numerals are `\p{N}`. |
| 12 | Minor | The Android view accepted a copy of any size. | 16 384 pixels a side, as on iOS. |

## Open items

1. **On-device checks.** Not possible from the development machine:
   - iPhone: screenshot and screen recording leave the values out, hidden and revealed; the app switcher card shows no value after leaving with values revealed; no revealed value flashes when returning, and the hidden ones are back a moment later.
   - A physical Android phone, preferably one on which Flutter uses Vulkan: black rectangles in screenshots and recordings, correct colors, no flicker while scrolling.
2. **Android 11 and older** refuse the whole screenshot while a region is visible. That is the platform's behavior for any secure layer and is documented, but apps may want to know before adopting the widget.
3. **`semanticsLabel`** defaults to the English word "Hidden". Apps pass a translation.
4. The feature is marked experimental in the dartdoc, the README and the changelog until the device checks are in.
