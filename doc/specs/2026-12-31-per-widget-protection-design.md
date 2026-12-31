# Per-widget protection: design

Date: 2026-12-31
Issue: [#164](https://github.com/FlutterPlaza/no_screenshot/issues/164)
Status: released in 2.2.0 ([#186](https://github.com/FlutterPlaza/no_screenshot/pull/186)), experimental. Checked by the maintainer on an iPhone and on an Android phone (a Galaxy Note 9), where a crash was found first, traced to Flutter's engine and avoided. A fourth review found a second way into that crash, through a window that keeps changing size; it is closed, and the run that showed it also showed a freeze in Flutter's engine that the plugin cannot prevent (see [The window that keeps changing size](#the-window-that-keeps-changing-size) and [Open items](#open-items))

The README was shortened before the release. Its section on these widgets moved, as it was, to the guide (`doc/guide.md`, *Per-Widget Protection*), and the README keeps a short version with a link. Where this document says that something is in the README, it is in the guide.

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
         └─ HeroMode(enabled: false) ─ the child
```

- The child is laid out, hit tested and painted like any other widget, into `_SecureContentLayer`.
- `_SecureContentLayer.addToScene` gives the **on-screen** scene an empty retained offset layer and nothing else. Its children are only added to the scene it builds itself in `toImage`, behind a `_capturing` flag. The child therefore never reaches the surface Flutter puts on screen, which is the surface captures see. `RepaintBoundary.toImage` on an ancestor goes through the same method and gets the same empty layer.
- When the on-screen scene asks the layer to add itself, something below it has changed. The layer reports that through `onChanged`, and the state schedules a copy for after the frame.
- A copy is `toImage` at the device pixel ratio, then `toByteData()` (premultiplied RGBA), then one `update` call on the view's own channel. On Android a copy only starts once the native view has said that Flutter is drawing it; see [Copies wait for the view](#copies-wait-for-the-view).
- The native view draws the pixels in a surface the operating system leaves out of captures.
- The native view takes no input of any kind. Pointers go through it (`IgnorePointer`, and `isUserInteractionEnabled = false` / a non-clickable view natively), accessibility does not see it, and `ExcludeFocus` keeps it out of keyboard traversal: a platform view brings a focus node of its own, and without this "next" on the keyboard would stop on a view that shows nothing to type in and close the keyboard.

### A region inside another one

A native view cannot be copied (a `PlatformViewLayer` contributes nothing to `Scene.toImage`), so an inner region cannot show its child through a view of its own: the outer copy would have a hole there. The inner child has to be part of the outer copy.

Which region is inside which is decided **from where the child is painted**, not from the widget tree: by the layer tree, with the render tree as a second witness (see *When the two trees disagree*).

- `_SecureContentLayer.isInsideAnother`: another `_SecureContentLayer` is among its ancestors, and the content of another region is among the ancestors of the render object the layer belongs to. Such a layer is a container like any other and adds its children to whatever scene reaches it. Nothing reaches it but the copies of the outer region and pictures the app itself takes of a part of the outer child (`RepaintBoundary.toImage` from inside the region), because the outer layer gives every scene that comes from outside an empty layer.
- It keeps no engine layer there. A layer between the two regions therefore never retains an empty stand-in for the inner child.
- `isOnScreen` is false for it, so the inner region counts as not painted. It still builds a native view (at build time a widget cannot know where it will be painted), which is never told to show anything.
- A change inside the inner child marks the layers above it, the outer region's included, and the outer region copies.

**Moving between the two.** What the layer adds to a scene depends on where it is, and Flutter keeps what a layer was made into (its engine layer) for as long as nothing below it changes, to use it again in the next scene (`addRetained`). A region can change places without anything below it changing or being painted again: a `GlobalKey` moves it, or a `SnapshotWidget` takes its layers out of the tree to draw a picture of them. While nothing around it is drawn (under `Offstage`, in a tab that is not shown, under an opaque page) it even changes places without its layer being attached or detached: `Layer.remove` only detaches a layer that is attached.

So the layer looks at where it is **each time a scene is put together**. `ContainerLayer.buildScene` first asks every layer below it whether it changed (`updateSubtreeNeedsAddToScene`), and there the layer compares where it is with what it added to the last scene that took it in from outside (`_addedChildren`: its children, or nothing):

- If it would now add something else, it says that it changed. Every layer above it then starts over instead of using what it kept, so nothing made of this layer in the other place goes into the scene.
- On its way into another region it also gives up its engine layer. The empty layer it has from its time alone would otherwise stand in for the child in the copies of the outer region, the next time something else in that region changes.
- Its own copies do not count as scenes it was taken into: nothing above the layer is made from them.

The rule has no ordering assumptions. Whatever moved the layer, and whether or not anything was attached, detached or painted on the way, every scene asks first. That covers the scenes Flutter builds for the screen, the pictures an app takes with `RepaintBoundary.toImage`, and the ones a `SnapshotWidget` draws from layers that are never attached: a region that leaves another one straight into such a widget is not in the picture. Nor is a region that is inside both another region and a `SnapshotWidget` in `SnapshotMode.forced`: out of the tree its layer has no region above it and adds nothing, which is the safe way round. (Page transitions snapshot in a mode that gives up when it meets a platform view, so they draw a page with a region in it the ordinary way.)

**When the two trees disagree.** The layers say where a child was painted last, the render objects where it is now. They differ for as long as something has moved and has not been painted since, which lasts while nothing around it is drawn. The fourth review found the case the layers alone get wrong: a repaint boundary with a region in it is moved out of another region with a `GlobalKey` while the page is offstage, and the outer region stays. Its layer still holds the layer of the boundary, nothing in the boundary needs painting (so Flutter lets the app take a picture of it), and the picture held the child of the inner region: by the layers it was still inside (finding C1 of the [fourth review](#review-of-the-fourth-version)). So `isInsideAnother` asks the render object as well, and where the two answers differ the region counts as on its own, which adds nothing to any scene. That is the safe side both ways round: a region that has left adds nothing to a picture of where it was painted, and a region that has arrived and is not painted yet is on its own by its layers anyway. Where the outer region itself goes away nothing of this is needed, and never was: a layer that is disposed lets go of its children.

The rule had an earlier form, which acted when the layer was attached or detached: give up the engine layer on `attach` inside another region, mark the parent on `detach`. That form came out of a mutation that survived (see [Testing](#testing)), and the third review found what it missed: a region that leaves another one while neither is drawn is neither attached nor detached. With a picture taken of the inner region in between, which builds a scene that clears the marks, Flutter put the child of the region on screen when the page was shown again (finding 1 of the [third review](#review-of-the-third-version)). The two rules are gone; every test written for them passes with the present one alone.

The first version decided nesting from the widget tree, with an inherited marker, and an inner region built only its child. That is wrong wherever the two trees disagree: the content of a menu, a dialog or an `OverlayPortal` opened from inside a region is below it in the widget tree but painted by the overlay, outside its layer. A region there found the marker, built no view, and its child was painted on screen like anything else (finding I2 of the second review).

### What the child paints elsewhere

A region protects what its child paints inside the region's layer. Three things are painted somewhere else:

- **A `Hero` in flight** is painted by the navigator's overlay, above both pages. `Hero._allHeroesFor` skips whatever is under a disabled `HeroMode`, so the region wraps its child in `HeroMode(enabled: false)`: a hero inside a region does not fly. A `Hero` *around* a region does. Its shuttle is built from the hero's child, which is the `SecureRegion`, so what flies is a region of its own, with its own native view (finding C1).
- **Overlay content**: menus, tooltips, selection handles, the proxy of an item dragged out of a reorderable list. Documented; the remedy is a region around the content of the overlay.
- **`Ink` decorations and splashes** are painted by the nearest `Material`, which is above the region unless the app puts one inside it. Documented, with that remedy.

### Followers and annotations

Two properties of `FollowerLayer` reach into a region:

- A `CompositedTransformFollower` with `showWhenUnlinked: false` stops adding its children to the scene while its target is gone and starts again when it is back, without any layer being attached or detached. A region below such a follower would keep a picture nobody refreshes. `isOnScreen` is false below a follower that has no leader and is not shown without one, and a region that is below a follower of that kind (`isBelowFollower`) looks again after every frame (finding M2).
- A follower learns where it is when it is added to a scene. Inside a region that is the next copy, after the frame. Until then `getLastTransform()` is null, and the search Flutter makes through all layers on every frame for the style of the system bars (`RenderView._updateSystemChrome`, `Layer.find`) runs into a null check in `FollowerLayer.findAnnotations`. `_SecureContentLayer.findAnnotations` answers "nothing here" for as long as a follower below it has a leader and no transform, and passes the question on otherwise, so an `AnnotatedRegion` inside a region is still found (finding M3).

A follower also asks to be added to every scene (`alwaysNeedsAddToScene`), so a region with one inside copies on every frame Flutter draws. Followers live in overlays (the options of a field, a menu anchored to a button), which is why the documentation says a region must not contain an `Overlay` or a `Navigator` of its own. The other way around is the usual case and costs nothing: a follower in the app's overlay that follows a target inside a region, such as the handles of a selection, is positioned as ever, because the leader registers when its layer is attached, not when it is drawn.

### Channel contract

One `MethodChannel` per view: `com.flutterplaza.no_screenshot/secure_region/<viewId>`.

| Call | Arguments | Effect |
|---|---|---|
| `update` | `width`, `height` (pixels), `pixelRatio`, `background` (ARGB int or null), `pixels` (premultiplied RGBA, `width * height * 4` bytes) | Show the pixels at their natural size from the top left corner. Malformed arguments are rejected with `invalid_arguments` and change nothing. |
| `clear` | `background` (ARGB int or null) | Stop showing the last picture. |

Android also receives `{background}` as creation parameters, so the view has a color before its first copy.

One call goes the other way, on Android only:

| Call | Argument | Meaning |
|---|---|---|
| `composited` | `true` or `false` | Flutter has started, or stopped, drawing the view. Dart makes no copy in between; see [Copies wait for the view](#copies-wait-for-the-view). |

Errors:

| Code | From | Meaning |
|---|---|---|
| `invalid_arguments` | `update`, both platforms | Arguments missing, fewer bytes than `width * height * 4`, or a copy over the size limit. Nothing changes. |
| `no_secure_canvas` | `update`, iOS | The secure field has no canvas. Nothing is ever shown. |
| `out_of_memory` | `update`, Android | No bitmap of that size could be allocated. The view shows its fill. |
| `draw_failed` | `update` and `clear`, Android | There is a surface and it could not be locked. It still shows what it showed before. |

Dart treats any error of `update` as a failed copy: it empties the view and reports the error. An error of `clear` is reported, and the view counts as still holding its picture: emptying is tried again the next time the view should be empty, and when the app is resumed.

### iOS

`SecureRegionView` puts a `CALayer` holding the image inside the canvas layer of a `UITextField` with `isSecureTextEntry`. The system leaves that canvas out of screenshots, recordings and mirroring. Only the field's layer is in the layer tree; the field itself is never in the view hierarchy, where it could attract password AutoFill. The view is see-through wherever the child paints nothing.

- A sublayer of the field is taken for the canvas only when it belongs to a view whose class name contains `CanvasView`: `_UITextLayoutCanvasView` since iOS 15, `_UITextFieldCanvasView` on iOS 13 and 14. On iOS 26.2 the field has exactly one sublayer, of `_UITextLayoutCanvasView`. The first version took the first or the last sublayer by position, whatever it was. Had a later iOS put another layer there, the image would have been shown in it, captured with everything else, while `isProtected` said otherwise (finding M9).
- Without a canvas the image layer is not attached at all: the region shows nothing rather than something unprotected, and `update` answers `no_secure_canvas` so that the app hears about it instead of looking at an empty region.
- An iOS app running on a Mac gets the image in a plain layer, shown but unprotected, as the same technique blanks the whole window there.
- The image layer is hidden on `didEnterBackground` and shown again on `willEnterForeground` / `didBecomeActive`. Dart also empties the view when the app is hidden, but only once it has heard about it; the native observer is what makes the app switcher picture deterministic. The layer comes back holding whatever Dart left in it, which is nothing once Dart has handled the hide (see *What the native views keep* below).
- The field is forced left to right (`semanticContentAttribute = .forceLeftToRight`, `textAlignment = .left`), as the one behind whole-window protection is, whose canvas iOS 26 moves in a right-to-left app (flutter/flutter#175523). For this view it is a precaution: the field has no size, and in a forced right-to-left run on the iOS 26.2 simulator the copies were in place with and without the two attributes.
- A copy larger than 16 384 pixels on a side or 16 777 216 pixels in all (64 MiB of RGBA) is rejected.

### Android

`SecureRegionView` is a Hybrid Composition platform view around a `SurfaceView` with `setSecure(true)`, drawn with `lockCanvas`. A `SurfaceView` is the only view an app can mark secure by itself: it owns a compositor layer, so the rest of the window stays capturable. Texture-based platform view modes would draw the view into a Flutter texture, straight back into the capturable surface, so Hybrid Composition is required (`initExpensiveAndroidView`).

**The surface must be opaque.** The surface sits behind the window, which punches a hole for it. The hole goes through everything Flutter drew behind the region too. What shows through a transparent surface is whatever lies behind the window, in practice a stale frame of the paused `FlutterSurfaceView` or black, never the live Flutter background. So every draw starts with `drawColor(background, SRC)`.

Putting the surface on top (`setZOrderOnTop`) would blend with Flutter content, but would also cover dialogs and menus. Rejected.

The view is not focusable, not clickable and not important for accessibility. A copy larger than 16 384 pixels on a side or 16 777 216 pixels in all is rejected, as on iOS; the byte count is checked in 64 bits. An `OutOfMemoryError` from allocating the bitmap is caught. The bitmap from before is gone by then, so the surface is redrawn with the fill alone and the call fails with `out_of_memory`.

`draw()` says whether the surface could be drawn on. No surface is not a failure: nothing is showing, and the next surface is drawn as soon as it is created. A surface that exists and cannot be locked is one, because it goes on showing the picture from before, and `update` and `clear` then fail with `draw_failed`. In the emulator runs below, which cover a page being pushed over the regions and the app leaving and returning, no call failed that way.

The surface is destroyed when the window is stopped and created again when it is back. The view then redraws what it holds, which is the fill alone once Dart has handled the hide (see *What the native views keep* below).

#### Copies wait for the view

On Android a `SecureRegion` starts no copy until its native view has said that Flutter is drawing it, and stops when the view says that it no longer is. The reason is a race in Flutter's engine that a copy can lose, which stops the app; see [The crash on the Galaxy Note 9](#the-crash-on-the-galaxy-note-9) for how it was found.

*The engine.* A frame that holds a Hybrid Composition view is drawn on the platform thread, so that the native views and Flutter's own surface change together. For the first such frame the raster thread hands its work over: `AndroidExternalViewEmbedder::PostPrerollAction` calls `RasterThreadMerger::MergeWithLease`, which merges the two task queues and only then runs the callback that releases the OpenGL context on the raster thread (`surface_->ClearRenderContext()`, set in `Rasterizer::Setup`). From the moment the queues are merged, the platform thread runs whatever raster task is waiting. If one is, and it gets there before the raster thread has let go of the context, `eglMakeCurrent` fails with `EGL_BAD_ACCESS`. For a `Scene.toImage` nobody looks at that result (`DoMakeRasterSnapshot` in `shell/common/snapshot_controller_impeller.cc`), Impeller's OpenGL reactor is told that a context is current, and the first command it encodes fails a `FML_CHECK`: `Must be able to encode GL commands without error.` The same ordering exists on the way back, when the threads part again: at the end of the ninth frame in a row without a native view (the lease is ten frames, set again by every frame that holds a view and counted down by that frame as well).

*Why a `SecureRegion` ran into it.* Its copy is a `Scene.toImage`, issued right after a frame in which its child was painted. The first frame that paints the child is also the first one that holds the native view, so the copy was queued directly behind the frame that makes the threads change places. Whether the app survived depended on the scheduler: the raster thread has to lose its processor between the two steps. On the phone that happened in about one launch in six, nearly always the first one after an install, when the frame before spends tens of milliseconds compiling shaders: the copies are then already waiting, and the platform thread idle, when the raster thread gets to the frame that makes the threads change places.

*The rule.* While Flutter draws a view on the platform thread, a copy is rasterized inside the `toImage` call itself (`RunNowOrPostTask` runs the task at once on the thread that owns the queue), so nothing is left waiting when the threads change places. A view being drawn by Flutter is therefore the one state in which a copy is safe, and the view can tell: the embedding places every Hybrid Composition view again for each frame that holds it (`PlatformViewsController.onDisplayPlatformView` calls `setLayoutParams` and `bringToFront` on it, from the thread that draws the frame, after the hand-over), and hides the views a frame leaves out (`finishFrame`).

- The `SurfaceView` reports `composited: true` from `setLayoutParams` and `bringToFront`, while it is attached to a window. It reports `composited: false` when it stops being visible (`onVisibilityChanged`, `onWindowVisibilityChanged`, `onDetachedFromWindow`), when the Flutter view changes size, and when Flutter lets go of the view it draws into (`onFlutterViewDetached`). Only changes are sent. The conditions about the window and about the size came with the fourth review; see *Frames Flutter throws away*.
- Dart keeps the last report (`_composited`) and makes no copy while it is false. A copy that is wanted in the meantime empties the view, by the invariant below, and is made when the view reports `true`.
- A `false` for a region whose child is painted makes Dart ask for a frame (`ensureVisualUpdate`). `true` only comes with a frame that holds the view, and nothing else may be asking for one; see *A report that no frame follows*. No frame is asked for while the child is not painted: none would bring that view back.
- A view that replaces another starts out not drawn, and the widget stops listening to the one before it.
- The first frame with a view takes three passes: one on the raster thread, which hands the work over and is abandoned, and two on the platform thread, between which the embedding hides the views because the first of the two has no picture yet. The reports are `true`, `false`, `true`. Dart runs on the platform thread, so each report is handled inside the native call that makes it. What waits is the copy: asked for by the first `true`, it only starts once that pass is over, finds `false` by then and empties the view, and is made after the pass that reports `true` again.
- iOS is not affected: there the threads do not change places for a native view, and the view reports nothing.

*Frames Flutter throws away.* The fourth review found a way for the threads to part while the view has said `true` and nothing says `false`. `Rasterizer::DrawToSurfacesUnsafe` drops a frame that was built for a size the Flutter view has since lost (`Shell::ShouldDiscardLayerTree`), before anything reaches the embedding: no view is placed and none is hidden. `Rasterizer::DoDraw` still counts the frame against the lease (`DecrementLease`). Nine such frames in a row, with no drawn frame between them, part the threads. A copy asked for then is queued on the raster thread, where the frame that merges the threads again can overtake it: the crash this section is about. It takes a window whose size keeps changing while frames are slower than the display, such as a freeform or desktop window whose edge is being dragged. A rotation throws away a frame or two.

So the view also reports `false` whenever the width or the height of the Flutter view has changed. The size a frame is expected to have changes in `FlutterView.onSizeChanged` and nowhere else on Android, so every frame that is thrown away comes after such a change. The view is given the Flutter view by `PlatformView.onFlutterViewAttached` and looks at its size in two places. When the Flutter view is laid out, which is how a window changes its size: the report is then made, and handled by Dart, inside that layout pass, before the platform thread gets back to the frames waiting in its queue. And in every traversal of the window the region is attached to, for a size that was set without a layout pass. `true` comes back with the next frame that is drawn with the view in it, which also sets the lease to ten again.

What the second look leaves: a size set without a layout pass is noticed at the next traversal. That is the same display frame when it was set from an animation callback, and a frame or two later when it was set from a posted task, so a frame thrown away in between goes unreported. Nine in a row would take code that sets the size and sets it back around every frame Flutter builds.

*A report that no frame follows.* The look at the size before a draw of the window can come after the frame that the change of size made Flutter draw: the size was set without a layout pass, late in a display frame, and a frame that was already on its way was built for the new size. That frame placed the view, which had nothing new to say, the `false` comes after it, and the page may stand still from then on. A region that had to empty its view meanwhile, because a copy was wanted while the report was `false`, would stay empty until something else moved. The reviewer showed this with a test of the Dart side and a fake view that reports this way; it was not seen on a device. So Dart asks for a frame whenever a view whose child is painted says `false`. The frame places the view, `true` comes back, and the copy that was held back is made. The request is made once per change to `false`, and a `false` only follows a `true`, so it ends with the first frame that leaves the view drawn: on the emulator the frame counter of the demo page stops when the page comes to rest, and a height that is set without a layout pass, and put back by the next one, brings two frames with the request (206 to 208) as it did without (157 to 159). It would not end if every frame placed the view and hid it again at its end. The embedding does that for a frame whose image it cannot get (`PlatformViewsController.onEndFrame`), which is how the first frame with a view comes to report `true`, `false`, `true`. A device on which that failed for every frame would show no Hybrid Composition view at all, and a region there would ask for frame after frame where it used to stay empty. Not seen, and the fourth review could not construct an ordinary case of it.

The same review named a second way, by reading: a view that is not attached to a window is not told when the embedding hides it (`View.setVisibility` only tells attached views), so a `true` could not be taken back there. `true` is now only reported while the view is attached, and a view that is detached reports `false`, as does one whose Flutter view the engine has let go of: nothing places or hides it from then on. The run that showed the problem and the fix is under [The window that keeps changing size](#the-window-that-keeps-changing-size).

*What it costs.* The first copy of a region is made a frame or two later than before, after the frame that first holds the native view instead of right behind it, and one more frame is drawn after the first one with a view, for the `false` between its passes. A change of size of the Flutter view (a rotation, a window being resized, the keyboard on Android versions that resize the window for it) holds copies back until the next frame is drawn: a region whose child is painted again in the meantime is empty for that long, and one whose child is not keeps its picture. That is a frame after a rotation. While the edge of a window is dragged it is every frame, and such regions blink or stay empty until the size settles; the guide and the dartdoc say so. If a future embedding stopped placing the views for every frame, the regions would stay empty, which a test on a device shows at once; they would not show anything they should not.

*Alternatives considered.* Texture-based platform views draw the view into Flutter's own surface, which is what a capture sees. A timer after the first frame only makes the race less likely. `FrameTiming` reports arrive up to a second late in release builds. A `SurfaceView` managed by the plugin outside Flutter's platform views would not be clipped, covered or moved with the page.

*What is left of it.* The race is the engine's: an app's own `toImage` (a share sheet that renders a card, say) issued just as the first native view of any plugin appears can lose it the same way. That is outside this plugin. A report for flutter/flutter is drafted under [Open items](#open-items).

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
| The view cannot be emptied | Reported through `FlutterError.reportError`, and the view counts as holding its picture still: it is emptied again the next time it should be empty, and the app being resumed is one more occasion to look at it. Nothing tries on a timer, so a view that is on screen keeps the picture until then. iOS has no way to fail here; Android fails with `draw_failed` when the surface cannot be locked. A failure that arrives after another view has taken the place of this one is dropped: the view it is about is gone. |
| Android: Flutter is not drawing the native view (not yet, or no longer) | No copy is started. One that is wanted empties the view and is made when the view says it is drawn; see [Copies wait for the view](#copies-wait-for-the-view). |
| No secure canvas on iOS | Nothing is shown, and every copy fails with `no_secure_canvas`. |
| The child is too large: over 16 384 pixels on a side or 16 777 216 in all, at the device pixel ratio | Not even rasterized. The view is emptied and the error is reported once, and again only after the child has been drawn at a size that fits in between. A copy asked for while the child is not drawn says nothing about its size. |
| The child is below a follower that has lost its target and is not shown without one | It counts as not painted: the view is emptied. The region looks again after every frame for as long as it is below such a follower. |
| The region is inside another region | It shows nothing itself and copies nothing. Its child is part of the outer copy. The size limit applies to the outer region only. |
| The region moves into or out of another one, painted again or not, drawn at the time or not | Its layer says so when the next scene is put together, so nothing made of it in the other place is used again; see *Moving between the two*. |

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
- On Android, Flutter makes an extra surface above a native view for whatever it draws over one: a dialog or a menu over a region, and an `ObscuredRegion` around a `SecureRegion` while it is hidden, whose blur is a layer around the native view. With the `SecureRegion` on the outside nothing is drawn over the view.
- On Android an app can stop responding while its window keeps changing size, if it shows Hybrid Composition views and Flutter has made such a surface since the size last changed. The deadlock is in Flutter's engine ([flutter/flutter#196508](https://github.com/flutter/flutter/issues/196508)) and not the plugin's to prevent; see [The window that keeps changing size](#the-window-that-keeps-changing-size).
- On Android the region is an opaque rectangle. It does not fade with route transitions (the page fades, the rectangle does not) and ink splashes do not show through it.
- The copy trails the child by a frame or two. The region is empty until the first copy arrives and again for a moment each time it comes back on screen: the app returns to the foreground, the page above it is closed, its tab is selected, it scrolls back into view. With a route transition the copy arrives while the page above is still moving away.
- The child is clipped to its bounds and must not contain platform views, textures, or an `Overlay` or a `Navigator` of its own (see *Followers and annotations*). A region inside another one is part of it.
- A region can be up to 16 384 device pixels long on a side and 16 777 216 in all. A larger one stays empty and reports an error. On a phone with three pixels to the point that is a region about 390 points wide and 4 700 high: the limit is reached by a region around the whole content of a long scrolling page, not by one around a value.
- Only what the child paints in its own place is protected: not overlays it opens (menus, tooltips, selection handles, a dragged list item), not `Ink` decorations, which the `Material` above the region paints. A `Hero` inside a region does not fly (see *What the child paints elsewhere*).
- A stale fill color is possible on Android when an ancestor changes color while the region is neither rebuilt nor repainted. `backgroundColor` avoids the guess.

## ObscuredRegion

`ObscuredRegion(child, controller, method, toggleOnTap, semanticsLabel)`.

- Hidden by default. Tapping reveals and hides, unless `toggleOnTap` is false.
- `ObscuredRegionController` (`reveal`, `obscure`, `toggle`, `isObscured`, `autoObscureAfter`) drives one or more regions, from a button or from code, and can hide them again after a delay.
- Hidden again when the app leaves the screen (`hidden`, `paused`, `detached`). Not on `inactive`: a system dialog over the app, such as the biometric prompt that confirms a reveal, must not hide the value again.
- **The controller watches the app, not the region.** A controller often outlives the regions it drives: revealed on one page, it must not still be revealed when the user comes back the next day and opens that page again, although no region was mounted when the app left. The controller registers an observer of its own (`_AppWatch`, a `WidgetsBindingObserver`) for as long as it is revealed, and removes it when it is obscured or disposed, so a controller that is never disposed does not stay registered past the next time the app is hidden. Where no binding exists (a unit test of app logic, code that runs before `runApp`) it does without, and tries again on the next `reveal` or `addListener`. What it does with what it hears is under [The controller and the app](#the-controller-and-the-app).
- While hidden, the method's output is wrapped in `IgnorePointer`, `ExcludeSemantics` and `SelectionContainer.disabled`, and the region announces `semanticsLabel` instead.
- `ExcludeFocus(excluding: obscured)` sits around the child in both states. `IgnorePointer` does not stop the keyboard: without this, Tab reaches a hidden field or button, Enter presses it, and "select all" then "copy" read it. Because the widget stays in place while the child is revealed, a field that has the focus loses it, and the keyboard, at the moment it is hidden.
- A method changes what Flutter paints. A platform view inside the child is drawn by the platform and is not blurred; `dots` and `placeholder`, which do not paint the child, hide it.
- A method reaches what the child paints in its own place, like a `SecureRegion` does. `Ink` on the `Material` above, and a menu or a tooltip opened before the child was hidden, stay as they are. Documented.
- `HeroMode(enabled: false)` sits around the child: a `Hero` inside the region does not fly. The shuttle of a flight is built from the hero's child, in the navigator's overlay, outside the method, so a hero from a hidden child would fly as its readable self (finding I1 of the second review). The first answer was `HeroMode(enabled: !obscured)`, which only stops flights from starting: a hero that was already on its way when the child was hidden went on showing the value until it landed, and under a back swipe that is held that can be for as long as the finger stays down (finding 2 of the third review). Nothing in the framework stops a flight under way or reaches its shuttle. A `Hero` *around* the region flies as a region of its own, which follows the controller like the others, hidden in mid-flight included; that is what the documentation recommends. A `Navigator` inside the child still flies the heroes of its own pages: `Hero._allHeroesFor` meets a `HeroMode` on its way down from a route, and those routes start below this one. Their flights are painted by that navigator's overlay, inside the region, and are hidden with the rest.
- The child keeps its state through a `GlobalKey` as it moves in and out of whatever the method wraps it in.

### The controller and the app

| Rule | Why |
|---|---|
| **Leaving hides.** The content is hidden when the app goes from shown (`resumed`, `inactive`, or no state reported yet) to not shown (`hidden`, `paused`, `detached`). | The point of the feature. |
| **Only the transition counts.** | An app coming back from the background is reported `hidden` once more on its way (`paused → hidden → inactive → resumed`). Hiding on that report would undo, on a phone and not on a computer, where there is no such report, whatever was revealed in the meantime. |
| **Nothing is revealed off screen.** `reveal()` and `toggle()` do nothing while the app is not shown. | Nobody can say who will be looking when the app comes back: a reveal that completes in the background (the answer of a server that arrives after the user has left) would otherwise greet whoever opens the app next. A biometric sheet over the app only makes it `inactive`, where `reveal()` works. |
| **Code that may be answered before the app is back waits for it.** `await WidgetsBinding.instance.endOfFrame`, then `reveal()`. | On Android the result of an activity that took over the screen (a sign-in page) is delivered before `onResume`, so it can reach Dart while the app is still reported `paused`. `endOfFrame` completes once a frame has been drawn, which as a rule is when the app is shown again. A frame that is drawn while the app is still off screen (Flutter forces one when the window changes size there, for one) ends the wait early; `reveal()` is then refused like any other made off screen, and `isObscured` says so. In the dartdoc of `reveal()` and the README; tested. |
| **A controller created revealed stays as created.** `ObscuredRegionController(obscured: false)` built while the app is off screen shows its content when the app is next on screen, and hides it the next time the app leaves. | The app asked for that in so many words. |
| **Stopping the watch from inside a notification is safe.** `obscure()` and `dispose()` may be called while Flutter is going through its observers of the app: another observer hides the controller, or disposes of it. | `AppLifecycleListener` asserts against being disposed of there, and `WidgetsBinding` goes on to call the observers it had when it started. The watch ignores a call that reaches it after it was stopped (`identical(controller._appWatch, this)`). A *listener of the controller* is another matter: like any `ChangeNotifier`, the controller must not be disposed of from inside its own notification, and asserts against it (finding 5 of the third review corrected this sentence, which used to say otherwise). |

Alternatives considered for a reveal made off screen:

- *Letting it hold.* Rejected: it fails open for a reveal that completes after the user has left.
- *Applying it when the app is back.* The same outcome as letting it hold, with a pending state on top.
- *Applying it if the app is back within a moment*, which would make the activity case work unaided. "A moment" has to be measured, and no clock is right for it: timers do not fire while the process is suspended, and the monotonic clock they run on may not advance either, so a reveal from hours ago could still look fresh.

Refusing is one line and has no state, `isObscured` tells the caller what happened, and the one case it makes harder has a one-line answer.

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
- **Money takes what is around the amount for the currency.** Whatever comes before the first digit and after the last stays readable: `$`, `EUR`, `kr`, `円`, a sign, and also a magnitude written after the number (`$1.2M`, `1万円`, `1.2 million`). Telling `M` from `kr` takes a list of currencies the mask does not have, and hiding every letter attached to the number would hide `円` and `kr`. Documented, with `ObscuringMask.all` or a custom mask as the answer (finding M8).
- **SSN hides every digit.** Tax documents show the last four; that is `ObscuringMask.alphanumeric(keepLast: 4)`, one argument away, and the safer choice is the default.
- **Card number keeps the last four digits**, which is how cards are identified everywhere.
- **Email keeps one character and the domain.** A one-character name is hidden.
- Numerals are `\p{N}` and letters `\p{L}`, so Arabic-Indic digits, non-Latin scripts, fractions (`½`) and Roman numerals (`Ⅻ`) are covered.

Rules the widget applies to whatever a mask returns:

- Ranges may come in any order, may overlap and may contain one another. A range that is the wrong way round hides what is between its two ends, one that reaches past the text hides up to the end of the text, and an empty one hides nothing. The first version dropped the first two kinds, which showed what a mask with an off-by-one had meant to hide (finding M6).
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

`flutter test`: 378 tests, all passing; line coverage 97.5% (CI requires 75%). `dart format` and `flutter analyze` are clean apart from four deprecation notices in the example that were there before; `dart doc` reports nothing in the new files.

| File | Tests | Covers |
|---|---|---|
| `test/secure_region_test.dart` | 176 | Nothing of the child in Flutter's own image; copy on repaint, nested repaint boundaries, pixel ratio changes; interaction; failure of a copy and of a `clear`, a view that could not be emptied, one that is gone and one that was replaced before the failure arrived; on Android, nothing copied before the native view says it is drawn, nor a change made in the meantime, the copy that was held back, a view that is hidden again at once, the frame asked for when a view says it is no longer drawn, a view that replaces the first, the app hidden and back, calls the widget does not know; the app hidden, paused, detached, shown, hidden again before a frame; a region created while hidden; nothing copied before the first frame after a return; the child covered by a page, offstage, invisible, see-through, not the one a stack shows, scrolled out of view, left without a size, below a follower that lost its target; generation drop; keyboard focus and semantics; a region inside another, in overlay content, moving into and out of another one with and without being repainted, put elsewhere inside it afterwards, leaving it while neither is drawn after a picture was taken, into a snapshot; a picture of what left another region while neither is drawn, and of what a region that is gone was painted in; pictures the app takes from inside a region; a hero inside and around a region; a follower and an annotation inside a region, a target inside a region followed from outside; the size limits; a native view that replaces the first; child state; scope nesting; Android fill; unsupported platforms |
| `test/obscured_region_test.dart` | 44 | Every method, their equality, blur bounds and sigma, taps, keyboard focus, a hero in the child (hidden, revealed, hidden on its way), a hero around the region, controllers with and without a region mounted, the lifecycle rules of the controller (leaving, coming back, reveals made off screen, under a system dialog and after waiting for the app, a controller created revealed off screen, hiding and disposing during a notification), semantics, selection, nesting |
| `test/obscured_text_test.dart` | 23 | Every mask, what the money mask leaves around the amount, ranges however they come, fail-secure rule, grapheme safety, blur structure, no movement on reveal, sigma, unpainted style, `obscuringCharacter`, text settings |
| `test/obscured_region_controller_test.dart` | 1 | A controller where no app is running (no binding) |
| `test/obscured_region_late_binding_test.dart` | 1 | A controller created before the app starts watching once it is listened to |

The native side is faked at the platform-view and method-channel level; images are read back with `toImage` and compared pixel by pixel. The lifecycle tests send the states over `flutter/lifecycle` as the engine does, and tell apart what happens with and without a frame in between.

Mutation checks. Ninety-nine deliberate breakages, each applied to a scratch copy, each caught by at least one test:

- `SecureRegion`: child painted on screen; scope not applied; generation not checked; not emptied when the app is hidden; not emptied on failure; copy on show without waiting for a frame; copy made while suspended; a region built while the app is hidden copies at once; nothing resumes after the app is shown; resume not rescheduled after a hide before the frame; no retry on resume; a paused app, a detached app counts as shown; view keeps its picture when the child stops being painted; a child that is not painted is copied all the same; a layer counts as on screen wherever it is attached; nothing copied when the child is painted again; view keeps its picture when there is nothing to copy; view emptied again although it is empty; view not marked as showing something; a new native view is not given the child; fill not sent with `clear`; native view takes the keyboard focus; native view is in the semantics tree; a view that could not be emptied counts as empty; is not looked at when the app is resumed; a view that is gone is reported when it cannot be emptied.
- `SecureRegion`, waiting for the Android view: a copy is made before the view says it is drawn; the view keeps its picture when a copy has to wait; the copy that was held back is not made; a copy is made each time the view says it is drawn; a new view counts as drawn like the one before it; iOS waits for its view too; Android does not wait; whatever the view says counts as drawn; a view that says it is no longer drawn is not heard; a widget that is gone still listens to its view; a view that was replaced is still listened to; a call the widget does not know is answered.
- `SecureRegion`, nesting and layers: a hero in a region flies; a region inside another is left out of its copies; is only in its copies (the first design of this round); copies on its own as well; a layer keeps its empty engine layer inside another region; a layer that changed places does not say so; a layer does not look where it is when a scene is put together; a layer forgets that it was part of another region, or that it was on its own; its own copies count as scenes it was taken into; a follower with nothing to follow counts as drawn; any unlinked follower counts as not drawn; nothing looks again below a follower; annotations below a region are never found; are looked for below a follower that cannot answer; only followers right below the region are looked at; any follower stops the search; a region counts as inside another wherever its layer is; wherever its render object is; a render object never says it is below another region; only the render object right above is asked; a layer is not told where its render object is; a layer whose render object is gone counts as inside; a view that says it is no longer drawn brings no frame; a frame is asked for whether or not the child is painted; a frame is asked for whatever the view says; a view that was replaced still counts when emptying it fails.
- `SecureRegion`, size: a child too wide, too high, with too many pixels is copied; a child as long as a copy can be is refused; a region that is part of another is held to the limit; the error is reported every time; never again; a copy asked for while the child is not drawn ends the error; the view keeps its picture when the child gets too large.
- `ObscuredRegion`: outer method not passed through a revealed region; hidden child interactive; hidden child readable by accessibility; hidden child focusable; a hero in the child flies; a hero in a revealed child flies; controller does not watch the app, when it starts revealed, when it is revealed later, when it is only listened to; controller keeps watching after `dispose`; `inactive` hides; `paused` does not; content is revealed while the app is off screen; the report of a hidden app on its way back hides; a watch that was stopped still hides; blur not clipped; blur stops growing at 24.
- `ObscuredText`: mask that hides nothing shows everything; readable copy also paints hidden runs; money mask keeps separators; money mask misses numerals that are not digits; a range the wrong way round is dropped; an empty range hides the character it is in.

**What the survivors were worth.** The mutations that survived a run on the way here were of two kinds. Some were two checks of the same condition, each sufficient alone; one of each pair was removed. Two pointed at tests that passed for the wrong reason, and one of those at a leak:

- Removing the reset of the engine layer of a region that moves into another one broke no test. The only test that moved a region also changed its position, which repaints it. A test that moves it without a repaint (same size, same place) passed in that direction and failed in the other one: the child of a region that left another region, unrepainted, was in Flutter's own scene. That became the `detach` rule of the second round, since replaced by the one under *Moving between the two*. The path only exists with the nesting of that round and was never in a pushed commit.
- Removing the look below a follower after every frame broke no test either. The test rebuilt the whole page, which re-attached the region's layer and told the region by another route. It now changes the target alone, from inside its own repaint and relayout boundary.

In the third round three mutations survived the first run. One was not a breakage and left the list: giving up the engine layer on the way out of a region as well as on the way in changes nothing that can be seen. The other two pointed at tests that were missing:

- Keeping the empty engine layer of a region that moves into another one broke no test, although the tests copy the outer region again after the move. When the outer region is painted again Flutter uses what it kept of the *repaint boundary* around the inner one, made in the first copy with the child in it, and never asks the inner layer. It asks when that boundary is put somewhere else without being painted again. A test now moves the inner region along inside the outer one; without the line the child is missing from the copy.
- Reporting an error when the view to empty is gone broke no test. A test now takes the view away and hides the app.

In the fourth round the 95 there were by then were run again, the six for the render tree as a second witness among them (see *When the two trees disagree*); the three for the frame a region asks for and the one for a view that was replaced came after that run and were run by themselves. One of the six survived the first run: a layer whose render object is gone counting as inside the region around it. Nothing Flutter allows gets there, because every repaint boundary above a region that was removed has to be painted again, and a debug build stops an app that takes a picture of one. A release build does not stop it, so a test now takes that picture through the layer itself.

### iOS native (`example/ios/RunnerTests`)

24 tests on the simulator, all passing; 17 of them for `SecureRegionView`: the image is in the layer tree but missing from `drawHierarchy` snapshots while an unprotected neighbor is captured; natural size; malformed and oversized updates; the image is attached to the canvas of the secure field, and nothing else is taken for one; without a canvas nothing is shown and `update` answers `no_secure_canvas`; touches pass through; `update` and `clear` over the channel; unknown calls; the image leaves the screen while the app is in the background and returns afterwards; the secure field is laid out left to right.

Five deliberate breakages of the native view each fail at least one of them: `clear()` does nothing; any layer counts as the canvas; the canvas is taken by position; `update` says nothing when there is no canvas; no limit on the number of pixels.

The Android view has no unit tests (CI does not run any for the plugin's Android code); it is covered by the emulator checks below.

### On emulators and the simulator

Rows marked † were run again with the code as it was after the first review, rows marked ‡ with the code as it was after the second, and rows marked § with the code as it is after the third, in a release build.

| Check | Android 16 (API 36) | Android 11 (API 30) | iOS simulator (iOS 26.2) |
|---|---|---|---|
| Hidden state on the display: sharp `$`, `/`, `-`, last four digits; the rest blurred † § | OK | OK († only) | OK († only) |
| Automatic fill matches the card, no `backgroundColor` given † | OK | OK | n/a (see-through) |
| Both nestings look alike | OK | OK | OK |
| First reveal after a fresh install shows the values at +1 s and +3 s | OK | OK | OK at +3 s |
| Reveal shows the values at +1 s and +3 s † § | OK | OK († only) | OK († only) |
| System screenshot, hidden and revealed † § | Black rectangles | None taken († only) | n/a |
| Screen recording, revealed † § | Black rectangles | Black rectangles († only) | n/a |
| Revealed values are displayed ‡ | OK | not rerun | OK, through the canvas the view now checks for |
| Recents thumbnail after leaving with values revealed ‡ | Black rectangles | not rerun | n/a |
| Back in the app after leaving with values revealed † ‡ § | Hidden at +1 s and +3 s; revealed again by the eye afterwards (§) | Hidden at +1 s and +3 s († only) | Hidden at +0.7 s and +2.2 s; no revealed value in any frame of a recording of the return († only) |
| No call fails with `draw_failed`, and nothing is reported, while a page covers the regions and while the app leaves and returns ‡ | OK (log) | not run | n/a |
| The app's whole log while it is opened, revealed, captured, left and returned to: no failed switch of the OpenGL context, no error from Flutter, no `draw_failed` § | OK | not run | n/a |
| Route push and pop with the page transition † | No ghost regions; regions do not fade with the page; on the way back the values are there from the first frame recorded | not rerun | On the way back the values are there from the first frame recorded |
| Forced right-to-left interface † | not run | not run | Copies in place, with and without the left-to-right attributes |
| Release build (lint, R8) † | Builds; same captures as the debug build | | |

Android 12L (API 32) behaved like Android 16 with the first version of the native view.

**The stale picture, before and after.** A scratch-only scenario in the example reveals the values, covers the page with another one without a transition, hides the values behind it two seconds later, and uncovers the page; the display is recorded and read frame by frame.

| | Android 16 emulator | iOS simulator |
|---|---|---|
| First version | The revealed values are back on screen for three frames at 60 fps, next to an eye icon that says they are hidden, before the hidden ones replace them | The revealed values are back for one recorded frame |
| After the first review | No value in the first frame; the hidden ones two frames later | No value in the first frame; the hidden ones in the next |
| After the first review, values left revealed behind the cover | The values are there in the first frame recorded | No value in the first frame; the values in the next |
| After the second review | As after the first | As after the first |
| After the third review | No value in the first frame; the hidden ones six frames later, the copy now waiting for the view to be drawn (a debug build, on a busy machine) | No value in the first two frames recorded; the hidden ones in the next |

The simulator does not enforce secure layers for host-level screenshots, so capture behavior on iOS rests on the native snapshot test above and on the device check below.

### On a device

iPhone 13, iOS 27.2.1, release build of the example app at `a004ddd` (the code as it is after the second review), checked by the maintainer on 2026-12-31 with the pay statement of the example, whose values are each a `SecureRegion` around an `ObscuredText`:

| Check | Reported |
|---|---|
| A system screenshot with the values revealed | The values are missing, the rest of the page is there. (The maintainer asked whether that was intended while the values are revealed. It is: revealing changes what is on screen, a `SecureRegion` keeps its child out of captures either way. The README and the page of the example say so.) |
| A screen recording while revealing and hiding the values | The values are missing from the recording |
| The app switcher after leaving with the values revealed | The card shows no value |
| Back in the app | The values are blurred again, and no readable value is seen on the way back |

Nothing was reported against the two checks that came before those: the values blurred on screen until the eye is tapped, and a screenshot with the values hidden.

The iPhone has not run the code of the third round. Nothing in that round touches the Swift side or what iOS captures; what changed in Dart for both platforms (the rule for a region that changes places, heroes in an `ObscuredRegion`, a view that cannot be emptied, the error about size) is covered by the Dart tests, which run every case for iOS and for Android.

Galaxy Note 9, Android 10, release build of the example at `c9e63f0` (the code as it was after the third review, with the wait for the native view): looked at by the maintainer on 2026-12-31, after the log and trace runs under [The crash on the Galaxy Note 9](#the-crash-on-the-galaxy-note-9), and reported as working. The list for that look was: the hidden and the revealed values, the fill of the regions against the card, no flicker while scrolling, a screen recording (black rectangles), a system screenshot (which Android 10 is expected to refuse while a region is visible), the recents card, and the return to the app. Nothing was reported against any of it.

The phone has run the code of the fourth round by its logs only (the 26 launches named in that section); nobody has looked at its screen since. 2.2.0 was released on that footing: the maintainer gave the go-ahead to merge and publish without reporting another look at the phone. What changed there for Android is when the native view says it is drawn and when a frame is asked for, not what the view shows. On the Android 16 emulator the final build was looked at again, capture by capture: values blurred when hidden and shown three seconds after the reveal, black rectangles in a system screenshot with the values hidden and with them revealed and in a screen recording, hidden again after a return from the background, shown again on the next reveal; nothing fatal, no failed switch of context, no error from Flutter and no `draw_failed` in the app's log.

What the iPhone adds to the simulator runs: on a device, and on an iOS version later than the one the native tests ran on (26.2), the secure field still has a canvas the view recognizes (a revealed value is displayed, which it is not without one), and the system leaves that canvas out of screenshots and recordings.

### The crash on the Galaxy Note 9

Galaxy Note 9 (SM-N960U1), Android 10, Adreno 630; Flutter 3.50.4, which draws with Impeller on OpenGL ES there. The first launch of the example after it was installed stopped as the per-widget page opened:

```
E libEGL  : eglMakeCurrentImpl:1317 error 3002 (EGL_BAD_ACCESS)
E flutter : [ERROR:flutter/impeller/toolkit/egl/egl.cc(56)] EGL Error: Bad Access (12290) in ../../../flutter/impeller/toolkit/egl/context.cc:55
F flutter : [FATAL:flutter/impeller/renderer/backend/gles/render_pass_gles.cc(1010)] Check failed: result. Must be able to encode GL commands without error.
```

(A release build gets a few steps further, through `Could not build pipeline vertex descriptors` and an incomplete framebuffer, and stops at the same check in `blit_pass_gles.cc(88)`.)

**Reproducing it.** Not every launch: 6 of the 39 launches made with builds from before the fix, and five of the six right after an install, which empties the app's shader cache. A variant that made copies in a loop from three seconds after the start never crashed (6 launches). So it was neither the copies as such nor the device's driver, but something about the first frames.

**Finding it.** A profile build with trace markers around the copy steps, started with `--trace-systrace`, and `atrace` with the scheduler events gave one crashing launch on record. In it:

| Time (ms) | Thread | What |
|---|---|---|
| 0 | raster | Starts drawing the frame before the first one with native views. 39 of its 42 ms go to compiling a shader program. |
| 3 to 15 | platform (Dart runs there) | The native views are created; the next frame, the first to hold two of them and the first to paint their children, is built and queued; five `Scene.toImage` calls follow, each returning at once: queued for the raster thread behind that frame. The thread then goes idle. |
| 41.9 | raster | Finishes, starts the queued frame, prerolls the two views, and merges its task queue into the platform thread's (`MergeWithLease`). |
| 42.1 | raster | Loses its processor, 160 µs into that frame, before it has released the OpenGL context. |
| 42.1 | platform | Wakes up on that same processor and takes the first waiting copy: `LayerTree::Flatten`, then `DoMakeRasterSnapshot`, 220 µs later. The context is still the raster thread's: `EGL_BAD_ACCESS`, and the abort. |
| 43.8 | raster | Gets a processor again. |

The engine code that makes this possible is under [Copies wait for the view](#copies-wait-for-the-view).

**Checking the fix.** The same markers show, launch by launch, whether a copy was rasterized inside its `toImage` call or left waiting in the raster queue, and on which thread each frame was drawn.

| | Builds before the fix | Builds with it |
|---|---|---|
| Launches that crashed | 6 of 39 | 0 of 34 |
| Copies left waiting while the threads changed places, in the launches that were traced | all five of the page in each of 4 launches; in a scenario that also covers the page and uncovers it, 5 to 7 of 15 in each of 3 launches | none: 100 copies in 14 launches, each rasterized inside its call |
| With the processors kept busy (twelve busy loops for the first 16 s) | 1 of 8 launches crashed | 0 of 8 |

Every launch in the table followed a fresh install. Twenty-four of the 34 were profile builds with the trace markers. The last ten were the release build of the example as it is in the repository, driven with input events over `adb`: open the per-widget page, go back, open it again, send the app to the background, bring it back. Their logs hold no failed switch of context and no error from Flutter.

After the fourth review changed what the native view reports (see *Frames Flutter throws away*), the release build with that change was run 20 more times the same way, each after a fresh install: no crash, no failed switch of context, no error from Flutter. The two builds made after that, with the Dart changes of the round in them (the render tree as a second witness, the frame a region asks for, the failure of a `clear` for a view that was replaced), were run three times each, two of the three after an install, with the same result. The last of them is the code as it is, and the build the phone was left with.

The scenario opens the example on the per-widget page, covers it with a page that keeps animating for five seconds (frames without a native view, so the threads part again) and uncovers it (they merge again), then sends the app to the background and brings it back. With the fix the reports of each view read `true`, `false`, `true` at every merge, and the copies follow the last of them; when the page is covered the views report `false` about eight frames before the threads part.

One thing the scenario showed that was not expected: sending the app to the background does not make the threads part. While the page with the native views is in front, Flutter draws into an `ImageReader` and its surface is not torn down with the window.

What the emulators could and could not have shown: none of the emulator runs of the earlier rounds crashed, on any API level. Emulators draw through another OpenGL stack and with other timing, and the log filter of those runs dropped `EGL Error` lines, which an emulator prints all the time; a failed switch of context that did not end in a crash would have gone unseen there. The run of the final build on the Android 16 emulator (rows marked § above) kept every line the app logged: there is no failed switch in it.

### The window that keeps changing size

The fourth review read its finding A out of the engine's sources (see *Frames Flutter throws away* under [Copies wait for the view](#copies-wait-for-the-view)). This run put it on a device: the Android 16 emulator, Impeller on OpenGL ES, release builds.

**The run.** Scratch-only code in the example, none of it in the repository. A `Choreographer` callback gives the Flutter view a different height on every display frame and then keeps the platform thread busy for 20 ms, so that a frame built for one size is rasterized after the next size has arrived. A text outside every region changes every 4 ms to keep frames coming. Dart counts the frames whose raster time is zero, which are the ones thrown away, and after every frame asks for a `Picture.toImage` of one pixel and notes whether the result was there when the call returned (raster work is on the platform thread) or came later (it is not), next to how many regions hold `_composited == true`.

| Run | Display frames resized | Frames thrown away | Rasterizations that left the platform thread while a region held `true` | End |
|---|---|---|---|---|
| The native view as it was (`ee827bd`), the page of the example | 60 asked for | 11 of the 50 timed, 8 in a row where the timings stop | **1, with all five regions holding `true`** | The app stops responding 1.7 s into the resizing |
| The native view with the change, the same page | 60 asked for | 10 of the 53 timed | 0. One left the platform thread, with no region holding `true`: 30 reports of `false`, each followed by `true` if a frame was drawn after it (the last five were not: the frames after them were thrown away, and then the app froze) | The app stops responding the same way |
| A page with nothing of the plugin on it: one plain Hybrid Composition view with Flutter text over it | 500 asked for | 64 of 144, 9 in a row | n/a | The app stops responding the same way |
| The native view with the change, the page of the example with its last row nested the other way round, so that nothing Flutter draws lies over a native view | 500 | 285 of 425, 9 in a row | 0. Five left the platform thread, with no region holding `true`: 475 reports of `false` | Runs to the end, and the regions show their values afterwards |

A size that is set without a layout pass (the bottom of the Flutter view moved by six pixels from a method call) is seen too: five reports of `false` and five of `true` with the next frame; the view as it was reported nothing.

**What the first row shows** is the precondition of the crash, on a device: a copy asked for at that moment would have been queued on the raster thread while Dart took the view for drawn. The crash itself also needs the race to be lost, and did not come: the app froze first.

**The freeze is Flutter's.** Thread dumps of the three runs that stopped (`debuggerd -b`, read with the engine's symbols) show the same two stacks, and nothing of the plugin in either:

```
main (platform thread)
  fml::AutoResetWaitableEvent::Wait
  flutter::PlatformViewAndroid::NotifySurfaceWindowChanged
  FlutterJNI.onSurfaceWindowChanged
  FlutterImageView.onSizeChanged

1.raster
  fml::AutoResetWaitableEvent::Wait
  flutter::AndroidExternalViewEmbedder::DestroySurfaces
  flutter::AndroidExternalViewEmbedder::PrepareFlutterView
  flutter::Rasterizer::DrawToSurfaceUnsafe
  flutter::Rasterizer::DoDraw
```

Each waits for the other. Once the threads have parted, the raster thread draws the first frame of a new size and asks the platform thread to destroy the overlay surfaces of the old size, which it does only when there are any (`surface_pool_->HasLayers()`). The platform thread, laying out the next size, is asking the raster thread to take the new surface of the Flutter view. No crash and no log line; the process stays. Flutter's tracker has it as [flutter/flutter#196508](https://github.com/flutter/flutter/issues/196508), which lists these waits and takes Hybrid Composition to be safe from them because its threads are merged. These runs show the lease running out, through frames that are thrown away, while a view is on screen.

What it takes, all three together:

1. Hybrid Composition views on screen, of any plugin.
2. An overlay surface. Flutter makes one when it draws something over such a view, and keeps it until the size changes. The page of the example has one: its last row is a `SecureRegion` inside an `ObscuredRegion`, whose blur is a `saveLayer` around the native view. A dialog or a menu over a region makes one as well. The fourth row has none and survives 285 thrown-away frames, the threads parting five times on the way.
3. A window whose size changes on consecutive display frames while nine frames in a row are thrown away, which needs the platform thread's work for each display frame to last longer than the display's interval. A rotation throws away a frame or two; six rotations in a row of the final build left the app running with its values on screen.

Not run, by reading only: after a page with regions has been left, the threads are apart in the ordinary way and the overlay surfaces are still there, so the same two waits can meet on any later run of size changes, without frames being thrown away. That is the state every app with a Hybrid Composition view is in after it has shown one, and what the upstream issue is about.

The plugin does not own the lease, the surfaces or the waits, and cannot prevent this. What it does is say so in the guide, with the nesting that makes no overlay surface.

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

## Review of the second version

A second independent review, of the code as it was after the first one (commit `1ea3915`), found one critical, two important and nine minor issues, and named gaps in the tests. Everything is fixed, or documented where it is a limit of the approach.

| # | Severity | Finding | What was done |
|---|---|---|---|
| C1 | Critical | A `Hero` inside a `SecureRegion` was painted in the open for the length of its flight: the navigator's overlay paints it, outside the region's layer. | `HeroMode(enabled: false)` around the child. The reviewer's reproduction counts the child's pixels in Flutter's own scene mid-flight: all of them before, none after. A `Hero` around a region flies protected, which is tested as well. |
| I1 | Important | A `Hero` inside a hidden `ObscuredRegion` flew as its readable self. | `HeroMode(enabled: !obscured)`. |
| I2 | Important | A region in overlay content opened from inside another region built no native view and painted its child on screen. | Nesting is decided from the layer tree; see *A region inside another one*. |
| M1 | Minor | `Ink` decorations, the proxy of a dragged list item and overlays are painted outside the region, and outside the method of an `ObscuredRegion`. | A limit of the approach. Documented in the dartdoc and the README, with the remedies. |
| M2 | Minor | Below a follower that had lost its target the region kept its picture. | `isOnScreen` and the look after every frame; see *Followers and annotations*. |
| M3 | Minor | A follower inside a region made Flutter throw on every frame, from its search for annotations. | `findAnnotations`. A follower inside a region still makes it copy on every frame; documented as a limitation. |
| M4 | Minor | Hiding or disposing of a controller from inside a lifecycle notification tripped an assertion of `AppLifecycleListener`, and a listener that had been stopped could still hide. | An observer of its own with an identity check. |
| M5 | Minor | Whether a reveal made while the app was off screen survived the return depended on the platform's reports on the way back. | Nothing is revealed off screen and only leaving hides; see *The controller and the app*. |
| M6 | Minor | Ranges the wrong way round or reaching past the text were dropped, which showed what they were meant to hide. | Both are honored. |
| M7 | Minor | A child within the limit per side could still ask for gigabytes (16 384 by 16 384), and Dart rasterized the copy before the native side refused it. | A limit on the number of pixels, checked in Dart before anything is rasterized and again in both native views; out of memory is caught on Android. |
| M8 | Minor | The money mask leaves a magnitude written after the number readable (`$1.2M`). | Documented; see *ObscuringMask*. |
| M9 | Minor | The iOS view took a sublayer of the secure field for its canvas by position alone. | Checked by class; `no_secure_canvas`. |

Gaps in the tests the review named, now covered: a native view that is created late or replaces the first; the `paused` and `detached` states; no semantics node for the native view; a controller that starts watching when it is listened to; a range that contains another; more ways for a child not to be painted (`Visibility`, `Opacity`, `IndexedStack`); heroes and `OverlayPortal`; the controller during a lifecycle notification. The Android view still has no unit tests.

Also changed in this round, without a finding behind it:

- The Android view tells Dart when its surface could not be drawn on (`draw_failed`), where it used to log and carry on.
- The two rules for a region that changes places (see *A region inside another one*), which the mutation run turned up.
- `reveal()` documents what to do where the answer to an authentication can arrive before the app is back.

The reviewer's own tests (94, in a scratch copy) were run against the final code: 83 pass. The 11 that fail each assert one of the documented limits above: six for M1, four for the copy on every frame with a follower inside a region, one for M8.

## Review of the third version

A third independent review, of the code as it was after the second one (commit `a004ddd`), set out to break the fixes of the second: 50 tests of its own, of which 12 failed on purpose. It found two issues it rated critical, three minor ones, and five statements in the documentation that the code did not meet.

| # | Severity | Finding | What was done |
|---|---|---|---|
| 1 | Critical | The child of a `SecureRegion` went into Flutter's own scene after the region left another region while neither was drawn, if the app had taken a picture of it in between: all 200 pixels of the test, on screen for as long as Flutter kept the layer. The two rules of the second round only acted on `attach` and `detach`, and neither happens there. | The layer looks at where it is each time a scene is put together; see *Moving between the two*. The reviewer's six reproductions (offstage and in a tab that is not shown, on both platforms; under a page that slides away; a picture taken from outside) fail before and pass after, and three of them are in the test suite. |
| 2 | Critical by its effect (a hidden value on screen), narrow | A `Hero` in the child of an `ObscuredRegion` that was already flying when the child was hidden went on showing the value until it landed: for the rest of a transition, or for as long as a back swipe is held. | A `Hero` inside an `ObscuredRegion` no longer flies at all, as inside a `SecureRegion`. A `Hero` around the region does, and is hidden in mid-flight with the rest; tested. The reviewer's three reproductions pass. |
| 3 | Minor | A `clear` that failed was never tried again: the view counted as empty from the moment the call was made. | It counts as holding its picture until a `clear` succeeds, so every later occasion empties it again, and the app being resumed looks at it. The reviewer's test asks for more: that the view is emptied by itself once the surface works again. Nothing tells the region when that is, and a timer was left out for a failure nobody has seen on a device; the limit is in the README. |
| 4 | Minor | The error about a child that is too large was reported again without the child having fitted in between, after a copy had been asked for while the region was not drawn. | Only a child that is drawn and fits ends the error. |
| 5 | Minor | The design document said a listener of a controller may dispose of it during a notification. It may not, like any `ChangeNotifier`. | The sentence is corrected; see *The controller and the app*. |

Statements corrected with those findings: "never painted into Flutter's own surface" and "nothing made of it in the other situation is reused" hold again with finding 1 fixed; the oversize error (4); the listener (5); `endOfFrame`, which a frame forced while the app is off screen completes early (the reveal is then refused, which is the safe outcome, and the README now says to read `isObscured`); heroes (2); and what happens when emptying the view fails (3).

What the review tried and could not break: a repaint boundary with a region in it moved as a unit; a region moved between two outer regions and out; into a place that is not drawn and then shown; `SnapshotWidget`s above, between and below two regions in every mode; frames that are painted and not composited; `OverlayPortal`; followers and their targets; several changes in one frame; regions three deep; heroes inside and around regions; the stale-picture scenarios of the first review; copying a text that was selected before it was hidden; the controller's rules about the app; a hidden child being out of reach of the keyboard, the pointer and accessibility; 1 500 random sets of ranges against an independent model of the masks. It read the Swift and Kotlin code and found nothing.

Its tests were run against the final code, with the fake native view of its helpers taught to report `composited` as the Android view now does: 47 of the 49 the test runner counts pass. The two that fail assert the limit under finding 3 and the sentence under finding 5 as it used to read.

Also changed in this round, without a finding behind it: the wait for the native view on Android (see [The crash on the Galaxy Note 9](#the-crash-on-the-galaxy-note-9)).

## Review of the fourth version

A fourth independent review looked at what had changed since the third one (`a004ddd` to `ee827bd`): the wait for the Android view, the rule for a region that changes places, heroes in an `ObscuredRegion`, a `clear` that fails, the error about size, and the documentation of all of it. For the first it read the engine and the Android embedding of Flutter 3.50.4 and Android's own view classes (API 28 to 36). It wrote 219 tests, among them 100 random walks over the wait for the view, with calls that fail or are answered late, and 80 over three regions that change places. It was kept away from every device, so what it says about devices is argued from sources; the runs under [The window that keeps changing size](#the-window-that-keeps-changing-size) were made afterwards to check it. It was then given the three changes made for its findings and reviewed those as well.

Its verdict on the code with those changes: nothing wrong found in them, and no critical or major finding left open. What remains is minor or documentation.

| # | Severity | Finding | What was done |
|---|---|---|---|
| A | Critical by the brief of the review (a copy can be started while Flutter is not drawing the view, which is the precondition of the crash), narrow in practice. Read from the sources | The threads can part without the view ever saying `false`. Frames that Flutter throws away because the window has another size by now count against the lease and reach nobody; nine in a row are enough. And a view that is not attached to a window is not told when the embedding hides it. | The view says `false` whenever the Flutter view changes size, when it is detached and when the engine lets go of the Flutter view, and `true` only while it is attached; see *Frames Flutter throws away*. On the emulator, with the window resized on every display frame: before, one rasterization left the platform thread while all five regions held `true`; after, none did, over 10 and over 285 thrown-away frames. Twenty launches of the changed build on the Galaxy Note 9, and six of the two builds after it, logged no error. The review of the change: both ways in are closed, by reading, and nothing that held is broken. It looked for other silent ways for the lease to count down and found none (a frame with nothing to draw, without a surface or dropped by the pipeline is not counted; one that cannot get its surface hides the views). The second way in was not run. |
| C1 | Major (it contradicts the documentation), narrow. Four failing tests | A repaint boundary with a region in it is taken out of another region while the page is not drawn. A picture the app then takes of that boundary, which is outside every region now, held the child: 200 of 200 pixels, on both platforms. `isInsideAnother` went by the layers, and nothing had painted them again. Flutter's own scene stayed clean. | The render objects have to agree; see *When the two trees disagree*. The reviewer's four tests fail before and pass after, as do the plugin's own (offstage, in a tab that is not shown, a region that is gone). Its 80 walks give the same counts with the change as without. |
| G3 | Minor, and a consequence of the change for A. A failing test of the Dart side, with a view that reports as that change makes it report | A `false` that comes after the frame its change of size caused is followed by no frame. A region that had to empty its view in the meantime stays empty for as long as the page stands still. | Dart asks for a frame when a view whose child is painted says `false`; see *A report that no frame follows*. Its test fails before and passes after. Its note on the change: what bounds the request is the reports, and an embedding that hid the views at the end of every frame would keep it going; that is in the same paragraph. |
| M1 | Minor, by reading | Every region that was drawn leaves one message behind for good. The embedding takes the surface out of the view hierarchy before it disposes of the view, which makes the view say `false` once more, and the widget has stopped listening by then. The message stays in `ui.channelBuffers` under a channel name that is never used again. | Left as it is. Flutter itself keeps an entry for every channel name that was ever listened to, so the message adds to something that stays anyway: together a few hundred bytes per region that was created and disposed of, by estimate and not measured. Getting rid of both takes one channel for all regions in place of one per view, which changes the contract with both native sides; see [Open items](#open-items). |
| M2 | Minor, by reading; seen to be harmless in a test | A `clear` that fails after another view has taken the place of the one it was for marked the new view as failed and as holding a picture, and reported an error about a view that is gone. The cost was one needless call later. | Such a failure is dropped, like the one of a view that no longer exists. A test and a mutation. |

**Its notes on the native view**, none of them a finding. Two comments said less than the code does (how long a wrong "not drawn" lasts; that the size is looked at in every traversal of the window, not only before a draw) and are corrected. `View.isAttachedToWindow` needs API 19 while the plugin's `build.gradle` still declares 16; nothing changes there, since Flutter's own floor is 24.

**Statements the documents did not meet**, ten of them. Four were the findings above as the documents had them (pictures an app takes; the reports handled "after both passes", which they are not: each is handled inside the native call that makes it; ten frames where it is nine; no copy left waiting) and are true or corrected with the changes. The changelog said the view "only ever" holds the child as it is being drawn, without the case of a view that cannot be emptied: added. "A `Hero` inside an `ObscuredRegion` does not fly" is not true of the heroes of a `Navigator` inside the region, which fly inside it and are hidden with the rest: the guide, the dartdoc and this document say so now. Three sentences written in this round were too wide (when the report of a change of size is handled; that the request for a frame cannot go round in circles; "each followed by `true`" in the table of runs) and are narrowed. And the guide and the dartdoc named the freeze but not what a change of size costs by itself: regions whose child is painted again blink or stay empty while a window is resized. Both say it now.

**The freeze in Flutter's engine** came out of the runs for finding A, not out of the review; see [The window that keeps changing size](#the-window-that-keeps-changing-size). Asked to rate it, the review calls it a limitation to document and not a defect of the plugin or of the change: nothing of the plugin is on either stack, any Hybrid Composition view exposes an app the same way, and nothing short of not using Hybrid Composition removes it. It adds that, held against the plugin, it would be major, because adopting `SecureRegion` is what brings Hybrid Composition into an app. By its reading a page without any native view is exposed as well once Flutter has drawn over one since the size last changed, and the newer composition mode (HCPP) does not make the raster thread wait at that point. The limitation is in the guide and the dartdoc, with the nesting that keeps the plugin from making such a surface itself.

**What it tried that held.** The wait for the view: 11 fixed sequences (the first frame, a page covered and closed, the background and back with and without a forced frame, a view replaced, a child that changes while it is not drawn, a second region, a view hidden at the end of a frame, a list scrolled, a tab, `Offstage`) and the 100 walks, in which no copy was started while the view said that it was not drawn and a region that is drawn showed its child as it is at every checkpoint (2 038 copies, 4 886 reports). By reading: `true` only ever comes from the embedding placing the view, on the platform thread and after the hand-over; a report cannot come before somebody listens; Dart runs on the platform thread on Android in this SDK; `Image.toByteData` is queued behind the copy and ahead of the frames that could end the lease. Regions that change places: 1 154 scenes reached a child in the 80 walks, none of them Flutter's own. Heroes: no shuttle for a hidden or a revealed `ObscuredRegion`, there, back and under a back swipe, nor for a `SecureRegion`. A `clear` that fails is tried again the next time the view should be empty and on resume. The error about size is reported once, and again only after a child that is drawn and fits.

Its tests against the final code, the change for M2 included: all 219 pass, as do the plugin's own 378. The suites of the earlier rounds fail where they did before (two of the third round's, which assert documented limits).

**What it did not cover**, by its own list: Flutter 3.44 to 3.49, the versions between the plugin's floor and the one it read, so whether Dart can run off the platform thread there is unchecked (a `true` could only be handled after the hand-over either way); the Kotlin was read, not compiled or run by it; the guide and the README beyond the parts on these widgets were not read sentence by sentence.

**One thing from its working notes that is not in its report**, and that holds by reading: a region whose copy is never made, because its child is too large, keeps the layers above it marked, so every frame Flutter draws adds them to the scene again and asks the region for a copy, which is refused again. It brings no frame of its own, the work per frame is a walk up the layers and a comparison of sizes, and the state is one the app has been told about as an error. Left as it is.

**The survivor.** Of the six mutations written for C1, one survived the first run: a layer whose render object is gone counting as inside the region around it. See *What the survivors were worth*.

## Open items

1. **A phone on which Flutter draws with Vulkan** has not been tried: the emulators and the Galaxy Note 9 all use OpenGL ES. (What the Note 9 shows was looked at by the maintainer; see [On a device](#on-a-device).)
2. **Android 11 and older** refuse the whole screenshot while a region is visible. That is the platform's behavior for any secure layer and is documented, but apps may want to know before adopting the widget.
3. **`semanticsLabel`** defaults to the English word "Hidden". Apps pass a translation.
4. **`SecureRegion` stays experimental** in the dartdoc, the README and the changelog for its first release. The iOS side rests on how UIKit builds a secure text field, which only the versions tried here vouch for (iOS 26.2 on the simulator, 27.2.1 on a device). The Android side rests on the embedding placing a Hybrid Composition view again for every frame that holds it, which is how the view knows that Flutter is drawing it. Where either stops being true the region stays empty: on iOS it says so (`no_secure_canvas`), on Android it does not.
5. **The race in Flutter's engine** is not reported upstream yet. Whether to report it is the maintainer's call; a draft follows.
6. **One message per region stays in Flutter's channel buffers** (finding M1 of the fourth review), next to the entry Flutter keeps for every channel name. One channel for all regions, with the view named in each call, would end both. It changes the channel contract on both native sides and their tests, and was not done on the eve of a release.
7. **The freeze in Flutter's engine** while a window keeps changing size (see [The window that keeps changing size](#the-window-that-keeps-changing-size)) is known upstream as [flutter/flutter#196508](https://github.com/flutter/flutter/issues/196508), which does not have the way into it found here. A comment for that issue is drafted below; posting it is the maintainer's call too. Until Flutter changes, a `SecureRegion` on Android carries this limit like every Hybrid Composition view. The maintainer asked for it to be made known with the release: the README (*Limitations of `SecureRegion`*), the changelog of 2.2.0 and the release notes name it first among the limits, next to the guide and the dartdoc, which had it already.

### Draft of a report for flutter/flutter

> **Android, Impeller on OpenGL ES: a raster task queued behind the first frame with a Hybrid Composition view runs before the raster thread has released the EGL context, and the app aborts**
>
> Seen with Flutter 3.50.4 (framework `fd84ba6db8`, engine `9cd60c2018`) on a Galaxy Note 9 (SM-N960U1, Android 10, Adreno 630), in about one launch in six of an app that calls `Scene.toImage` right after the frame that first shows a platform view created with `initExpensiveAndroidView`. Most often on the first launch after an install, when the frame before is slow.
>
> ```
> E libEGL  : eglMakeCurrentImpl:1317 error 3002 (EGL_BAD_ACCESS)
> E flutter : [ERROR:flutter/impeller/toolkit/egl/egl.cc(56)] EGL Error: Bad Access (12290) in ../../../flutter/impeller/toolkit/egl/context.cc:55
> F flutter : [FATAL:flutter/impeller/renderer/backend/gles/render_pass_gles.cc(1010)] Check failed: result. Must be able to encode GL commands without error.
> ```
>
> What a trace with scheduler events shows: the raster thread starts the frame, `AndroidExternalViewEmbedder::PostPrerollAction` calls `RasterThreadMerger::MergeWithLease`, and the thread is descheduled right after the task queues are merged. The platform thread wakes up and runs the snapshot task that was queued behind the frame; 220 µs later it is in `DoMakeRasterSnapshot` while the context is still current on the raster thread.
>
> In the code: `RasterThreadMerger::MergeWithLease` merges the queues (`shared_merger_->MergeWithLease`) and only then runs `merge_unmerge_callback_`, which is where `Rasterizer` releases the context (`surface_->ClearRenderContext()`). In between, the platform thread is free to run raster tasks. `DoMakeRasterSnapshot` (`shell/common/snapshot_controller_impeller.cc`) does not look at the result of `MakeRenderContextCurrent()`, and `impeller::egl::Context::MakeCurrent` dispatches `kDidMakeCurrent` whether or not `eglMakeCurrent` succeeded, so the reactor goes on without a context. `DecrementLease` and `UnMergeNowIfLastOne` have the same order on the way back: the queues part first, the context is released afterwards.
>
> Possible directions: release the context before the queues are merged (and before they are unmerged); or do not dispatch `kDidMakeCurrent` on failure and fail the snapshot when the context cannot be made current.

### Draft of a comment for flutter/flutter#196508

> **Legacy Hybrid Composition gets into the `DestroySurfaces` / `NotifySurfaceWindowChanged` wait while a platform view is on screen: discarded frames run the merge lease out**
>
> Flutter 3.50.4 (framework `fd84ba6db8`, engine `9cd60c2018`), Android 16 emulator, Impeller on OpenGL ES, release build. One platform view created with `initExpensiveAndroidView`, Flutter text drawn over it so that an overlay surface exists, and a frame scheduled every few milliseconds. A `Choreographer` callback gives the `FlutterView` a different height on every display frame and keeps the platform thread busy for 20 ms.
>
> `Rasterizer::DrawToSurfacesUnsafe` discards every layer tree whose size the view no longer has (`Shell::ShouldDiscardLayerTree`) and returns before `BeginFrame`, so `PostPrerollAction` does not extend the lease, while `Rasterizer::DoDraw` still calls `raster_thread_merger_->DecrementLease()` for it. After nine discarded frames in a row the threads are unmerged with the platform view still in the scene. The next frame that is not discarded has a new size and is drawn by the raster thread, which waits in `PrepareFlutterView` → `DestroySurfaces` for the platform thread, which is waiting for the raster thread:
>
> ```
> main
>   fml::AutoResetWaitableEvent::Wait
>   flutter::PlatformViewAndroid::NotifySurfaceWindowChanged
>   FlutterJNI.onSurfaceWindowChanged
>   FlutterImageView.onSizeChanged
>
> 1.raster
>   fml::AutoResetWaitableEvent::Wait
>   flutter::AndroidExternalViewEmbedder::DestroySurfaces
>   flutter::AndroidExternalViewEmbedder::PrepareFlutterView
>   flutter::Rasterizer::DrawToSurfaceUnsafe
>   flutter::Rasterizer::DoDraw
> ```
>
> Frame timings of that run: 64 of 144 frames with no raster time, nine in a row before the hang. On a page with five platform views and nothing drawn over any of them (no overlay surface, so `surface_pool_->HasLayers()` is false) the same resizing goes through 285 discarded frames and five unmerges and does not hang.
>
> So thread merging does not keep Hybrid Composition out of this while frames are being discarded. Not counting a discarded frame against the lease would keep the threads merged through a resize.

