import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:no_screenshot/constants.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/src/obscuring_scope.dart';

/// Hides only its [child] from screenshots and screen recordings, leaving the
/// rest of the screen capturable.
///
/// **Experimental.** Supported on iOS and Android only; see [isSupported].
///
/// ```dart
/// Row(
///   children: [
///     const Text('Account number: '),
///     SecureRegion(child: Text(accountNumber)),
///   ],
/// )
/// ```
///
/// Unlike `SecureWidget` and `NoScreenshot.screenshotOff()`, which protect the
/// whole window, a [SecureRegion] protects a single rectangle. The operating
/// system can only do that for content it draws itself, so the child is never
/// painted into Flutter's own (capturable) surface: it is rasterized off
/// screen and shown through a small native view that the system keeps out of
/// captures. The child stays in the widget tree, so layout, gestures, focus
/// and semantics work as usual.
///
/// What a capture shows in place of the child:
///
///  * **iOS** — nothing. Screenshots, screen recordings and mirroring show
///    whatever is behind the region.
///  * **Android** — a black rectangle, in screenshots, screen recordings,
///    casting and the recents thumbnail. Android 11 and older cannot leave
///    part of a screenshot out: there the system refuses to take one at all
///    while the region is visible, as it does for a window protected with
///    `screenshotOff()`.
///
/// A [SecureRegion] protects against captures, not against onlookers. Combine
/// it with an `ObscuredRegion` or an `ObscuredText`, either way around, to
/// also keep the child hidden on screen until the user asks to see it:
///
/// ```dart
/// SecureRegion(
///   child: ObscuredText(balance, mask: ObscuringMask.money),
/// )
/// ```
///
/// With the [SecureRegion] on the outside, as here, nothing is drawn over its
/// native view, which is the cheaper way round on Android.
///
/// Limitations:
///
///  * The region is a platform view, with the usual costs and restrictions of
///    one. On Android it uses Hybrid Composition, which slows down rendering
///    of the whole Flutter view while the region is on screen.
///  * On Android, an app that shows regions can stop responding while its
///    window is resized continuously, as when the edge of a freeform window
///    is dragged. The cause is a deadlock in Flutter's engine that every
///    Hybrid Composition view is exposed to
///    (https://github.com/flutter/flutter/issues/196508). It needs Flutter
///    to have drawn something over a region first: a dialog or a menu above
///    one, or an `ObscuredRegion` that blurs around it.
///  * On Android the region is an opaque rectangle; see [backgroundColor]. It
///    does not fade with the route it is on either.
///  * The native copy trails the child by a frame or two, and the region is
///    empty until the first copy arrives and again each time it comes back
///    on screen: when the app returns to the foreground, when the route
///    above it is popped, when its tab is selected, when it scrolls back
///    into view. On Android no copy is made before Flutter has drawn the
///    native view itself, which is a frame or two later still, nor between
///    a change of size of the app's window and the next frame Flutter draws:
///    a region whose child is painted again in the meantime is empty for
///    that long, which is a frame after a rotation and can be the whole time
///    while a window is being resized. Use it for content that is static or
///    changes occasionally, not for animations or video.
///  * The child is clipped to its own bounds, and must not contain platform
///    views, textures, or an `Overlay` or `Navigator` of its own. A
///    [SecureRegion] inside another one is simply part of it. A copy cannot
///    be larger than 16 384 pixels on a side or 16 777 216 pixels in all,
///    counted in device pixels; a larger region stays empty and reports an
///    error.
///  * Only what the child paints in its own place is protected. What it has
///    painted elsewhere is ordinary Flutter content: overlays it opens
///    (menus, tooltips, text selection handles, the item being dragged out
///    of a list), and `Ink` decorations, which the `Material` above paints.
///    Put the region around the content of an overlay, and a `Material`
///    inside the region, to protect those too.
///  * A `Hero` inside the region does not fly: its flight would be painted
///    above the page, in the open. Put the `Hero` around the region instead.
///  * iOS apps running on a Mac ("Designed for iPad") are shown normally but
///    not protected, like the rest of this plugin.
class SecureRegion extends StatefulWidget {
  const SecureRegion({super.key, required this.child, this.backgroundColor});

  /// The widget to keep out of screenshots and screen recordings.
  final Widget child;

  /// Painted behind [child].
  ///
  /// On iOS the region is see-through wherever the child paints nothing, and
  /// this can be left null. On Android it cannot be: there the region is
  /// filled with this color, or, when it is null, with the color of the
  /// nearest ancestor that paints one (a `Material`, a `ColoredBox`, a
  /// `DecoratedBox` with a plain color). Set it when that guess is wrong, for
  /// example over a gradient or an image.
  ///
  /// The color of the ancestor is read when the region is built and each time
  /// its child is copied. A change in between shows with the next of those.
  final Color? backgroundColor;

  /// Whether the current platform can protect a single widget.
  ///
  /// When this is false, a [SecureRegion] shows its child unprotected. Use
  /// `SecureWidget` there to protect the whole window instead.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  @override
  State<SecureRegion> createState() => _SecureRegionState();
}

/// The largest copy the native views take, in device pixels: along one side,
/// and in all (64 MiB of RGBA).
const int _maximumDimension = 16384;
const int _maximumPixels = 16777216;

class _SecureRegionState extends State<SecureRegion> {
  final GlobalKey _contentKey = GlobalKey(debugLabel: 'SecureRegion content');

  // Lets the child keep its state when an ObscuredRegion around the region
  // starts or stops hiding it.
  final GlobalKey _childKey = GlobalKey(debugLabel: 'SecureRegion child');

  /// Channel of the native view currently showing the child, once created.
  MethodChannel? _channel;
  double? _pixelRatio;
  AppLifecycleListener? _lifecycle;

  /// What the native view shows where the copy is transparent or missing.
  /// Null where the view can be see-through instead.
  Color? _fill;

  /// The child changed since the last copy was started.
  bool _contentDirty = false;
  bool _captureScheduled = false;
  bool _captureRunning = false;

  /// Goes up each time the native view is emptied. A copy started before
  /// that shows the child as it was, and is dropped.
  int _generation = 0;

  /// The last copy did not reach the native view, or the view could not be
  /// emptied: it does not show what it should.
  bool _copyFailed = false;

  /// The child is too large to copy, and that has been reported.
  bool _oversizeReported = false;

  /// The native view has no picture to show: it is new, or the last thing it
  /// was told was to forget the one it had.
  bool _nativeEmpty = true;

  /// The app is hidden, or is back but has not drawn a frame since. Nothing
  /// is copied in the meantime; see [_suspend].
  bool _suspended = false;
  bool _resumeScheduled = false;
  AppLifecycleState? _lifecycleState;

  /// Whether the child was among what Flutter drew in the last frame.
  bool _painted = false;
  bool _paintedCheckScheduled = false;

  /// Android only: the native view has said that Flutter is drawing it.
  ///
  /// Flutter draws a frame that holds a Hybrid Composition view on the
  /// platform thread. For the first such frame the raster thread hands all
  /// its work over, and a copy that is still waiting to be rasterized can be
  /// picked up on the platform thread before the raster thread has let go of
  /// the OpenGL context. The engine then draws without a context and stops
  /// the app. So no copy is started before the view has been drawn: from
  /// then on a copy is rasterized at once, where the frames are, and none is
  /// left waiting when the threads change places.
  bool _composited = false;

  /// Whether copies wait for the native view to say it is being drawn.
  static bool get _waitsForCompositing =>
      defaultTargetPlatform == TargetPlatform.android;

  static bool _isShown(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    if (!SecureRegion.isSupported) return;
    _lifecycleState = SchedulerBinding.instance.lifecycleState;
    _suspended = !_isShown(_lifecycleState);
    _lifecycle = AppLifecycleListener(onStateChange: _handleLifecycleState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final double pixelRatio =
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        View.of(context).devicePixelRatio;
    if (pixelRatio != _pixelRatio) {
      _pixelRatio = pixelRatio;
      _requestCapture();
    }
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _channel?.setMethodCallHandler(null);
    _channel = null;
    super.dispose();
  }

  void _handleViewCreated(int id) {
    // A view that was replaced says nothing about the one in its place.
    _channel?.setMethodCallHandler(null);
    final MethodChannel channel = MethodChannel('$secureRegionViewType/$id');
    _channel = channel;
    _nativeEmpty = true;
    _composited = false;
    if (_waitsForCompositing) channel.setMethodCallHandler(_handleViewCall);
    _requestCapture();
  }

  /// What the native view tells this widget; see [_composited].
  Future<void> _handleViewCall(MethodCall call) async {
    if (call.method != 'composited') throw MissingPluginException();
    final bool composited = call.arguments == true;
    if (composited == _composited) return;
    _composited = composited;
    if (composited) {
      // The copy that was held back, if the child still needs one.
      if (_contentDirty) _scheduleCapture();
    } else if (_painted) {
      // The view only says that it is drawn again when Flutter draws a frame
      // with it, and nothing else may be asking for one: a change of size
      // can be noticed after the frame it caused. The region would then
      // wait, empty if its child has changed, for as long as the page stands
      // still.
      SchedulerBinding.instance.ensureVisualUpdate();
    }
  }

  void _handleLifecycleState(AppLifecycleState state) {
    final bool wasShown = _isShown(_lifecycleState);
    _lifecycleState = state;
    if (!_isShown(state)) {
      _suspend();
      return;
    }
    if (!wasShown) {
      // What the child last painted dates from before the app was hidden.
      _suspend();
      _resumeAfterFrame();
    }
    if (state == AppLifecycleState.resumed && _copyFailed) _requestCapture();
  }

  /// Empties the native view and stops copying into it.
  ///
  /// Flutter draws nothing while the app is hidden. Whatever changes in the
  /// meantime (an `ObscuredRegion` hiding the child as the app leaves, say)
  /// only shows in what the child paints once a frame has been drawn again,
  /// so a copy made before then would bring the old picture back.
  void _suspend() {
    if (_suspended) return;
    _suspended = true;
    _empty();
  }

  /// Starts copying again once the app has drawn a frame.
  void _resumeAfterFrame() {
    SchedulerBinding.instance.ensureVisualUpdate();
    if (_resumeScheduled) return;
    _resumeScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _resumeScheduled = false;
      // Hidden again before it drew anything: the next time starts over.
      if (!mounted || !_isShown(_lifecycleState)) return;
      _suspended = false;
      _requestCapture();
    }, debugLabel: 'SecureRegion.show');
  }

  /// Called whenever the child joins or leaves what Flutter draws.
  ///
  /// Repainting what is around the region takes its layer out of the layer
  /// tree and puts it back within the same frame, so only where the layer is
  /// once the frame is over counts.
  void _handleAttachmentChanged() {
    if (_paintedCheckScheduled) return;
    _paintedCheckScheduled = true;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      scheduleMicrotask(_checkPainted);
    } else {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _checkPainted(),
        debugLabel: 'SecureRegion.painted',
      );
    }
  }

  void _checkPainted() {
    _paintedCheckScheduled = false;
    if (!mounted) return;
    final RenderObject? content = _contentKey.currentContext
        ?.findRenderObject();
    final bool painted =
        content is _RenderSecureRegionContent && content.isPainted;
    if (content is _RenderSecureRegionContent && content.isBelowFollower) {
      // A follower takes what is below it off the screen when it loses its
      // leader, and puts it back when it finds one, without a layer being
      // attached or detached. So this is looked at again after every frame.
      _paintedCheckScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _checkPainted(),
        debugLabel: 'SecureRegion.painted',
      );
    }
    if (painted == _painted) return;
    _painted = painted;
    if (painted) {
      // The layer can come back just as it was, without anything else asking
      // for a copy.
      _requestCapture();
    } else {
      // Under another route, in a tab that is not selected, offstage: nobody
      // sees the region now, and nothing says when the child changes until
      // somebody does. By then it may look different, so the view must not
      // come back showing what it shows now.
      _empty();
    }
  }

  /// Empties the native view at once, without waiting for a frame.
  ///
  /// The view keeps showing its last picture for as long as nobody replaces
  /// it, and that picture may be of a value that has since been hidden.
  void _empty() {
    _generation++;
    final MethodChannel? channel = _channel;
    if (channel == null || _nativeEmpty) return;
    _nativeEmpty = true;
    channel
        .invokeMethod<void>('clear', <String, Object?>{
          'background': _fill?.toARGB32(),
        })
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            // A view that is already gone has nothing left to show, and
            // neither has one that another has taken the place of since.
            if (error is MissingPluginException) return;
            if (!identical(channel, _channel)) return;
            // This one still shows its picture. It is emptied again the
            // next time it should be empty, and the app coming back is one
            // more occasion to look at it.
            _nativeEmpty = false;
            _copyFailed = true;
            _report(error, stack, 'while emptying a SecureRegion');
          },
        );
  }

  void _report(Object error, StackTrace stack, String context) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'no_screenshot',
        context: ErrorDescription(context),
      ),
    );
  }

  /// Copies the child into the native view after the current frame.
  ///
  /// Called while the frame is being composited, so it must not touch the
  /// widget or render trees.
  void _requestCapture() {
    _contentDirty = true;
    _scheduleCapture();
  }

  void _scheduleCapture() {
    if (_captureScheduled || _captureRunning || _channel == null) return;
    _captureScheduled = true;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      scheduleMicrotask(_capture);
    } else {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _capture(),
        debugLabel: 'SecureRegion.capture',
      );
    }
  }

  Future<void> _capture() async {
    _captureScheduled = false;
    final MethodChannel? channel = _channel;
    final double? pixelRatio = _pixelRatio;
    // While suspended the child stays marked as changed, for the copy that is
    // asked for once the app has drawn a frame again.
    if (!mounted || _suspended || channel == null || pixelRatio == null) {
      return;
    }
    if (_waitsForCompositing && !_composited) {
      // The child stays marked as changed here too, for when the view says
      // it is drawn. Until then the view must not come back with a picture
      // that is out of date.
      _empty();
      return;
    }
    final RenderObject? content = _contentKey.currentContext
        ?.findRenderObject();
    if (content is! _RenderSecureRegionContent) return;
    // Only where this region is the one to show the child: inside another
    // region it is that one's copy that counts, however large this child.
    if (content.isPainted && content.isTooLargeAt(pixelRatio)) {
      // Not even rasterized: the native view would refuse it, and before
      // that it would have to be held in memory three times over.
      _contentDirty = false;
      _empty();
      if (!_oversizeReported) {
        _oversizeReported = true;
        final Size size = content.size * pixelRatio;
        _report(
          FlutterError(
            'A SecureRegion cannot show a child of '
            '${size.width.ceil()} x ${size.height.ceil()} pixels. The '
            'limit is $_maximumDimension pixels on a side and '
            '$_maximumPixels pixels in all. The region stays empty.',
          ),
          StackTrace.current,
          'while copying a SecureRegion into its secure surface',
        );
      }
      return;
    }
    // Only a child that is drawn and fits says that this is over. A copy
    // asked for while it is not drawn says nothing about its size.
    if (content.isPainted) _oversizeReported = false;

    _captureRunning = true;
    _contentDirty = false;
    final int generation = _generation;
    // An ancestor can change color without this widget being rebuilt, so the
    // fill is looked up again for every copy.
    if (_fill != null) _fill = _resolveFill();
    final int? background = _fill?.toARGB32();
    // Whether the view is still there and has not been emptied since.
    bool current() => identical(channel, _channel) && generation == _generation;
    try {
      final ui.Image? image = await content.toImage(pixelRatio);
      if (image == null) {
        // The child is not being drawn, or has no size: whatever the view
        // shows, it is not what the child looks like now.
        if (mounted && current()) _empty();
        return;
      }
      final int width = image.width;
      final int height = image.height;
      final ByteData? bytes;
      try {
        bytes = await image.toByteData();
      } finally {
        image.dispose();
      }
      if (bytes == null) throw StateError('The copy could not be read back.');
      // The view was replaced, removed or emptied while the copy was being
      // made.
      if (!current()) return;
      _nativeEmpty = false;
      await channel.invokeMethod<void>('update', <String, Object?>{
        'width': width,
        'height': height,
        'pixelRatio': pixelRatio,
        'background': background,
        'pixels': bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        ),
      });
      _copyFailed = false;
    } on MissingPluginException {
      // The native view was disposed before the copy reached it.
    } catch (error, stack) {
      // The region goes empty rather than falling back to painting the child
      // where it can be captured, or keeping a picture of what it used to
      // be.
      _copyFailed = true;
      if (mounted && identical(channel, _channel)) _empty();
      _report(
        error,
        stack,
        'while copying a SecureRegion into its secure surface',
      );
    } finally {
      _captureRunning = false;
      if (mounted && _contentDirty) _requestCapture();
    }
  }

  /// The color Android fills the region with: [SecureRegion.backgroundColor]
  /// over whatever the ancestors paint behind the region, as far up as it
  /// takes to get an opaque color.
  Color _resolveFill() {
    const Color transparent = Color(0x00000000);
    Color fill = widget.backgroundColor ?? transparent;
    if (fill.a < 1.0) {
      context.visitAncestorElements((Element element) {
        final Widget ancestor = element.widget;
        Color? color;
        if (ancestor is ColoredBox) {
          color = ancestor.color;
        } else if (ancestor is PhysicalModel) {
          color = ancestor.color;
        } else if (ancestor is PhysicalShape) {
          color = ancestor.color;
        } else if (ancestor is DecoratedBox &&
            ancestor.position == DecorationPosition.background) {
          final Decoration decoration = ancestor.decoration;
          if (decoration is BoxDecoration) {
            color = decoration.color;
          } else if (decoration is ShapeDecoration) {
            color = decoration.color;
          }
        }
        if (color != null) fill = Color.alphaBlend(fill, color);
        return fill.a < 1.0;
      });
    }
    if (fill.a < 1.0) {
      final bool dark =
          MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark;
      fill = Color.alphaBlend(
        fill,
        dark ? const Color(0xFF000000) : const Color(0xFFFFFFFF),
      );
    }
    return fill;
  }

  @override
  Widget build(BuildContext context) {
    final Color? backgroundColor = widget.backgroundColor;
    Widget background(Widget child) => backgroundColor == null
        ? child
        : ColoredBox(color: backgroundColor, child: child);

    final Widget child = KeyedSubtree(key: _childKey, child: widget.child);
    if (!SecureRegion.isSupported) return background(child);

    // An ObscuredRegion around this one hides what Flutter paints. The child
    // is not among that, so it is hidden here instead, in the copy.
    final ObscuringMethod? obscuring = ObscuringScope.methodOf(context);
    final Widget content = obscuring == null
        ? child
        : Builder(
            builder: (BuildContext context) => obscuring.build(context, child),
          );

    final Color? fill = defaultTargetPlatform == TargetPlatform.android
        ? _resolveFill()
        : null;
    if (fill != _fill) {
      _fill = fill;
      _requestCapture();
    }

    return background(
      Stack(
        alignment: Alignment.topLeft,
        fit: StackFit.passthrough,
        children: <Widget>[
          Positioned.fill(
            // Nothing in the native view takes input, so it must not be a
            // stop for the keyboard focus on its way from one field to the
            // next either.
            child: ExcludeFocus(
              child: ExcludeSemantics(
                child: IgnorePointer(
                  child: _SecureSurface(
                    fill: fill,
                    onCreated: _handleViewCreated,
                  ),
                ),
              ),
            ),
          ),
          _SecureRegionContent(
            key: _contentKey,
            onChanged: _requestCapture,
            onAttachmentChanged: _handleAttachmentChanged,
            // The flight of a hero is painted above the page, outside the
            // region. A hero in here stays where it is instead.
            child: HeroMode(enabled: false, child: content),
          ),
        ],
      ),
    );
  }
}

/// The native view that displays the copy of the child.
class _SecureSurface extends StatelessWidget {
  const _SecureSurface({required this.fill, required this.onCreated});

  /// What the view shows until the first copy arrives; see
  /// [_SecureRegionState._fill].
  final Color? fill;
  final PlatformViewCreatedCallback onCreated;

  @override
  Widget build(BuildContext context) {
    final TextDirection layoutDirection =
        Directionality.maybeOf(context) ?? TextDirection.ltr;
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return UiKitView(
        viewType: secureRegionViewType,
        layoutDirection: layoutDirection,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        onPlatformViewCreated: onCreated,
      );
    }
    // Hybrid Composition keeps the native view in the Android view hierarchy.
    // The other modes draw it into a Flutter texture, which would put the
    // content straight back into the capturable Flutter surface.
    return PlatformViewLink(
      viewType: secureRegionViewType,
      surfaceFactory:
          (BuildContext context, PlatformViewController controller) {
            return AndroidViewSurface(
              controller: controller as AndroidViewController,
              gestureRecognizers:
                  const <Factory<OneSequenceGestureRecognizer>>{},
              hitTestBehavior: PlatformViewHitTestBehavior.transparent,
            );
          },
      onCreatePlatformView: (PlatformViewCreationParams params) {
        return PlatformViewsService.initExpensiveAndroidView(
            id: params.id,
            viewType: secureRegionViewType,
            layoutDirection: layoutDirection,
            creationParams: <String, Object?>{'background': fill?.toARGB32()},
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..addOnPlatformViewCreatedListener(onCreated)
          ..create();
      },
    );
  }
}

/// Lays out, hit tests and paints [child] as usual, but keeps what it paints
/// out of the scene Flutter puts on screen.
class _SecureRegionContent extends SingleChildRenderObjectWidget {
  const _SecureRegionContent({
    super.key,
    required this.onChanged,
    required this.onAttachmentChanged,
    required Widget super.child,
  });

  /// Called during compositing whenever the child's appearance changed.
  final VoidCallback onChanged;

  /// Called, in the middle of a frame as a rule, whenever what the child
  /// paints joins or leaves what Flutter draws.
  final VoidCallback onAttachmentChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSecureRegionContent(
        onChanged: onChanged,
        onAttachmentChanged: onAttachmentChanged,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSecureRegionContent renderObject,
  ) {
    renderObject
      ..onChanged = onChanged
      ..onAttachmentChanged = onAttachmentChanged;
  }
}

class _RenderSecureRegionContent extends RenderProxyBox {
  _RenderSecureRegionContent({
    required this.onChanged,
    required this.onAttachmentChanged,
  });

  VoidCallback onChanged;
  VoidCallback onAttachmentChanged;

  final LayerHandle<_SecureContentLayer> _contentLayer =
      LayerHandle<_SecureContentLayer>();

  // Keeps repaints of the surroundings from repainting (and re-copying) the
  // child, and repaints of the child from repainting the surroundings.
  @override
  bool get isRepaintBoundary => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final _SecureContentLayer layer = _contentLayer.layer ??=
        _SecureContentLayer();
    layer
      ..onChanged = _handleChanged
      ..onAttachmentChanged = _handleAttachmentChanged
      ..isBelowAnother = _isBelowAnother;
    context.pushLayer(layer, super.paint, offset);
  }

  void _handleChanged() => onChanged();

  void _handleAttachmentChanged() => onAttachmentChanged();

  /// Whether the child of another region is where this render object is now.
  bool _isBelowAnother() {
    for (RenderObject? node = parent; node != null; node = node.parent) {
      if (node is _RenderSecureRegionContent) return true;
    }
    return false;
  }

  /// Whether the child is among what Flutter draws, and this region is the
  /// one to show it.
  ///
  /// It is not while the region is offstage, under an opaque route or
  /// otherwise skipped by an ancestor: the child is not repainted then, so
  /// what its layer holds may be out of date. Nor is it inside another
  /// region, whose copies it is part of, or below a follower that has
  /// nothing to follow: the child is repainted there, but nothing says so.
  bool get isPainted => _contentLayer.layer?.isOnScreen ?? false;

  /// Whether [isPainted] can change without the layer being attached or
  /// detached.
  bool get isBelowFollower => _contentLayer.layer?.isBelowFollower ?? false;

  /// Whether the child is too large for the native view at [pixelRatio].
  bool isTooLargeAt(double pixelRatio) {
    if (!hasSize) return false;
    final int width = (size.width * pixelRatio).ceil();
    final int height = (size.height * pixelRatio).ceil();
    return width > _maximumDimension ||
        height > _maximumDimension ||
        width * height > _maximumPixels;
  }

  /// Rasterizes the child, or returns null when there is nothing to show:
  /// it has not been painted yet, is not being drawn, or has no size.
  Future<ui.Image?> toImage(double pixelRatio) async {
    final _SecureContentLayer? layer = _contentLayer.layer;
    if (layer == null || !layer.isOnScreen || !hasSize || size.isEmpty) {
      return null;
    }
    return layer.toImage(size, pixelRatio);
  }

  @override
  void dispose() {
    _contentLayer.layer
      ?..onChanged = null
      ..onAttachmentChanged = null
      ..isBelowAnother = null;
    _contentLayer.layer = null;
    super.dispose();
  }
}

/// Holds everything the child paints.
///
/// The layer stays in the layer tree so the child keeps painting like any
/// other widget, but it only hands its children to the scene built by
/// [toImage]. To the scene that goes on screen, and to any other that takes
/// it in from outside, it contributes an empty layer.
///
/// Inside the layer of another region it is a layer like any other, which
/// makes its child part of what that region shows.
class _SecureContentLayer extends ContainerLayer {
  VoidCallback? onChanged;
  VoidCallback? onAttachmentChanged;

  /// Whether the render object this layer belongs to is inside the child of
  /// another region now; see [isInsideAnother].
  bool Function()? isBelowAnother;
  bool _capturing = false;

  /// What this layer added to the last scene that took it in from outside:
  /// its children, as part of another region, or nothing. Null before the
  /// first such scene.
  bool? _addedChildren;

  /// Whether this layer is inside the layer of another region, and still
  /// belongs there.
  ///
  /// What matters is where the child is painted, not where its widget is: a
  /// region in a menu opened from inside another region is painted by the
  /// overlay, outside that region, and needs a view of its own.
  ///
  /// The layers say where the child was painted last. While nothing around
  /// it is drawn, a region can leave another one without being painted
  /// again, and its layer then stays where it was. So the render objects
  /// have to agree: where the two differ the region counts as on its own,
  /// which adds nothing to any scene.
  bool get isInsideAnother {
    for (Layer? layer = parent; layer != null; layer = layer.parent) {
      if (layer is _SecureContentLayer) return isBelowAnother?.call() ?? false;
    }
    return false;
  }

  /// Whether the scene Flutter puts on screen gets as far as this layer.
  ///
  /// It does not get into another region, nor below a follower that has no
  /// leader and is not shown without one.
  bool get isOnScreen {
    if (!attached) return false;
    for (Layer? layer = parent; layer != null; layer = layer.parent) {
      if (layer is _SecureContentLayer) return false;
      if (layer is FollowerLayer &&
          layer.link.leader == null &&
          !(layer.showWhenUnlinked ?? true)) {
        return false;
      }
    }
    return true;
  }

  /// Whether a follower above this layer decides, frame by frame, whether
  /// the layer is drawn.
  bool get isBelowFollower {
    for (Layer? layer = parent; layer != null; layer = layer.parent) {
      if (layer is FollowerLayer && !(layer.showWhenUnlinked ?? true)) {
        return true;
      }
    }
    return false;
  }

  @override
  void attach(Object owner) {
    super.attach(owner);
    onAttachmentChanged?.call();
  }

  @override
  void detach() {
    super.detach();
    onAttachmentChanged?.call();
  }

  // What this layer adds to a scene depends on where it is: nothing on its
  // own, its children inside another region. Flutter keeps what a layer was
  // made into for as long as nothing below it changes, and uses that again
  // in the next scene. A layer can go from one place to the other without
  // anything below it changing or being painted again, and, while nothing
  // around it is drawn, without being attached or detached either.
  //
  // So the layer looks at where it is each time a scene is put together.
  // Flutter first asks every layer of a scene whether it changed, and a
  // layer that would now add something else says it did. All the layers
  // above then start over, and nothing they made of this one in the other
  // place is used again.
  @override
  void updateSubtreeNeedsAddToScene() {
    final bool inside = isInsideAnother;
    if (_addedChildren != null && _addedChildren != inside) {
      // The empty layer from the time on its own would stand in for the
      // child in the copies of the region around it.
      if (inside) engineLayer = null;
      markNeedsAddToScene();
    }
    super.updateSubtreeNeedsAddToScene();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    // Its own copy. Nothing above the layer is made from it, so it does not
    // count as a scene the layer was taken into.
    if (_capturing) {
      addChildrenToScene(builder);
      return;
    }
    // Nothing gets inside another region but the copies of that region and
    // pictures taken of parts of its child, and this layer is part of that
    // child. It keeps no engine layer there: what the layers around it retain
    // is then always the child.
    if (isInsideAnother) {
      _addedChildren = true;
      addChildrenToScene(builder);
      return;
    }
    _addedChildren = false;
    // Having an engine layer lets the framework retain this layer while
    // nothing below it changes, so this method is only reached when the child
    // actually needs a new copy (or on first use).
    engineLayer = builder.pushOffset(
      0,
      0,
      oldLayer: engineLayer as ui.OffsetEngineLayer?,
    );
    builder.pop();
    onChanged?.call();
  }

  // Flutter looks through the layers on every frame, for the style of the
  // status bar. A follower only learns where it is when it is added to a
  // scene, which below this layer is the next copy and not the frame being
  // drawn, and asked before that it throws.
  @override
  bool findAnnotations<S extends Object>(
    AnnotationResult<S> result,
    Offset localPosition, {
    required bool onlyFirst,
  }) {
    if (_hasLostFollower(this)) return false;
    return super.findAnnotations<S>(
      result,
      localPosition,
      onlyFirst: onlyFirst,
    );
  }

  /// Whether a follower below [layer] has a leader and does not know where
  /// that puts it.
  static bool _hasLostFollower(ContainerLayer layer) {
    for (
      Layer? child = layer.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      if (child is FollowerLayer &&
          child.link.leader != null &&
          child.getLastTransform() == null) {
        return true;
      }
      if (child is ContainerLayer && _hasLostFollower(child)) return true;
    }
    return false;
  }

  Future<ui.Image> toImage(Size size, double pixelRatio) async {
    final ui.SceneBuilder builder = ui.SceneBuilder();
    builder.pushTransform(
      Matrix4.diagonal3Values(pixelRatio, pixelRatio, 1).storage,
    );
    final ui.Scene scene;
    _capturing = true;
    try {
      scene = buildScene(builder);
    } finally {
      _capturing = false;
    }
    try {
      return await scene.toImage(
        (size.width * pixelRatio).ceil(),
        (size.height * pixelRatio).ceil(),
      );
    } finally {
      scene.dispose();
    }
  }
}
