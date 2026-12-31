import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:no_screenshot/src/obscuring_blur.dart';
import 'package:no_screenshot/src/obscuring_scope.dart';

/// Decides whether the [ObscuredRegion]s it is given show their content.
///
/// Share one controller between several regions to reveal and hide them
/// together, for example from a single "show" button:
///
/// ```dart
/// final controller = ObscuredRegionController(
///   autoObscureAfter: const Duration(seconds: 30),
/// );
///
/// IconButton(
///   icon: const Icon(Icons.visibility),
///   onPressed: controller.toggle,
/// )
/// ```
///
/// The controller hides the content again when the app leaves the screen,
/// whether or not a region is using it at that moment, and does not reveal
/// anything while the app is off screen: nobody can say who will be looking
/// when it comes back. See [reveal] for what that means after an
/// authentication that took over the screen.
///
/// Dispose the controller when it is no longer needed.
class ObscuredRegionController extends ChangeNotifier {
  /// Creates a controller. Content starts out hidden unless [obscured] is
  /// false.
  ObscuredRegionController({bool obscured = true, this.autoObscureAfter})
    : assert(autoObscureAfter == null || autoObscureAfter > Duration.zero),
      _obscured = obscured {
    if (!obscured) {
      _restartTimer();
      _watchApp();
    }
  }

  /// How long content stays revealed before it is hidden again.
  ///
  /// When null, content stays revealed until [obscure] or [toggle] is called
  /// or the app leaves the screen.
  final Duration? autoObscureAfter;

  bool _obscured;
  Timer? _timer;

  /// Watches the app for as long as content is revealed.
  _AppWatch? _appWatch;

  /// Whether content is currently hidden.
  bool get isObscured => _obscured;

  /// Shows the content. Calling this while content is already revealed
  /// restarts [autoObscureAfter].
  ///
  /// Does nothing while the app is off screen; [isObscured] says afterwards
  /// whether the content is shown. The answer to an authentication that took
  /// over the screen can arrive before the app is back, the result of a
  /// sign-in page on Android for one. Wait for the app first there:
  ///
  /// ```dart
  /// await WidgetsBinding.instance.endOfFrame;
  /// controller.reveal();
  /// ```
  ///
  /// A frame that is drawn while the app is still off screen ends that wait
  /// early. Nothing is revealed then either, and [isObscured] says so.
  void reveal() {
    if (!_AppWatch.isShown(_binding?.lifecycleState)) return;
    _restartTimer();
    _watchApp();
    if (!_obscured) return;
    _obscured = false;
    notifyListeners();
  }

  /// Hides the content.
  void obscure() {
    _timer?.cancel();
    _timer = null;
    _stopWatchingApp();
    if (_obscured) return;
    _obscured = true;
    notifyListeners();
  }

  /// Reveals hidden content, or hides revealed content.
  void toggle() => _obscured ? reveal() : obscure();

  void _restartTimer() {
    _timer?.cancel();
    final Duration? delay = autoObscureAfter;
    _timer = delay == null ? null : Timer(delay, obscure);
  }

  /// The app this controller is used in, if one is running.
  static WidgetsBinding? get _binding {
    try {
      return WidgetsBinding.instance;
    } catch (_) {
      // No app is running yet (or at all, in a test of something else).
      return null;
    }
  }

  /// Hides the content when the app leaves the screen.
  ///
  /// The controller does this itself, not the regions it is given to: content
  /// revealed on one page must not still be revealed when the user comes
  /// back to the app later and opens that page again.
  void _watchApp() {
    if (_appWatch != null) return;
    // Without an app to watch, the next call to [reveal] or [addListener]
    // tries again.
    final WidgetsBinding? binding = _binding;
    if (binding == null) return;
    final _AppWatch watch = _AppWatch(binding, this);
    _appWatch = watch;
    binding.addObserver(watch);
  }

  void _stopWatchingApp() {
    final _AppWatch? watch = _appWatch;
    if (watch == null) return;
    _appWatch = null;
    watch.binding.removeObserver(watch);
  }

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (!_obscured) _watchApp();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _stopWatchingApp();
    super.dispose();
  }
}

/// Hides the content of an [ObscuredRegionController] when the app leaves the
/// screen.
///
/// An observer of its own and not an `AppLifecycleListener`: the controller
/// stops watching from wherever [ObscuredRegionController.obscure] is called,
/// which may be while Flutter is telling its observers about the app, and a
/// listener must not be disposed of then.
class _AppWatch with WidgetsBindingObserver {
  _AppWatch(this.binding, this.controller)
    : _shown = isShown(binding.lifecycleState);

  final WidgetsBinding binding;
  final ObscuredRegionController controller;

  /// Whether the app was on screen when Flutter last said.
  bool _shown;

  // A system dialog over the app (a biometric prompt confirming the reveal,
  // say) makes it inactive, and must not hide the content again.
  static bool isShown(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool wasShown = _shown;
    _shown = isShown(state);
    // Flutter finishes telling the observers it had when it started, this
    // one included even if the controller has stopped it since.
    if (!identical(controller._appWatch, this)) return;
    // Only leaving hides. An app that comes back from the background is
    // reported as hidden once more on its way, which must not hide what a
    // controller created revealed in the meantime shows: it would on a
    // phone and not on a computer, where there is no such report.
    if (wasShown && !_shown) controller.obscure();
  }
}

/// Builds what an [ObscuredRegion] shows while its child is hidden.
///
/// See [ObscuringMethod.builder].
typedef ObscuringBuilder = Widget Function(BuildContext context, Widget child);

/// How an [ObscuredRegion] hides its child.
///
/// Use one of the methods below, or extend this class to write your own:
///
/// ```dart
/// class BlackBar extends ObscuringMethod {
///   const BlackBar();
///
///   @override
///   Widget build(BuildContext context, Widget child) {
///     return DecoratedBox(
///       position: DecorationPosition.foreground,
///       decoration: const BoxDecoration(color: Colors.black),
///       child: child,
///     );
///   }
/// }
/// ```
@immutable
abstract class ObscuringMethod {
  /// Lets subclasses be const.
  const ObscuringMethod();

  /// Blurs the child until nothing in it can be read. This is the default.
  ///
  /// [sigma] is the strength of the blur, in logical pixels. When null it
  /// follows the size of the child, so that large text is blurred as
  /// thoroughly as small text.
  const factory ObscuringMethod.blur({double? sigma}) = _BlurObscuringMethod;

  /// Shows a row of dots as long as the child, the way an obscured text field
  /// does. The child itself is not painted at all.
  ///
  /// The dots take [color], or the ambient text color when it is null.
  const factory ObscuringMethod.dots({Color? color}) = _DotsObscuringMethod;

  /// Shows [placeholder] in the bounds of the child, which is not painted at
  /// all.
  const factory ObscuringMethod.placeholder(Widget placeholder) =
      _PlaceholderObscuringMethod;

  /// Hides the child however [builder] likes; see [build].
  const factory ObscuringMethod.builder(ObscuringBuilder builder) =
      _BuilderObscuringMethod;

  /// Returns what to show in place of [child] while it is hidden.
  ///
  /// Put [child] somewhere in the result (painted or not) for it to keep its
  /// state, and for the region to keep its size, while it is hidden. Whatever
  /// is returned cannot be interacted with, focused, selected, or read by
  /// accessibility services.
  ///
  /// A `SecureRegion` inside the hidden child calls this again for its own
  /// content, which the widget returned here has no way to reach.
  Widget build(BuildContext context, Widget child);
}

class _BlurObscuringMethod extends ObscuringMethod {
  const _BlurObscuringMethod({this.sigma}) : assert(sigma == null || sigma > 0);

  final double? sigma;

  @override
  Widget build(BuildContext context, Widget child) =>
      ObscuringBlur(sigma: sigma, child: child);

  @override
  bool operator ==(Object other) =>
      other is _BlurObscuringMethod && other.sigma == sigma;

  @override
  int get hashCode => Object.hash(_BlurObscuringMethod, sigma);
}

class _DotsObscuringMethod extends ObscuringMethod {
  const _DotsObscuringMethod({this.color});

  final Color? color;

  @override
  Widget build(BuildContext context, Widget child) => _Covered(
    cover: _ObscuringDots(color: color),
    child: child,
  );

  @override
  bool operator ==(Object other) =>
      other is _DotsObscuringMethod && other.color == color;

  @override
  int get hashCode => Object.hash(_DotsObscuringMethod, color);
}

class _PlaceholderObscuringMethod extends ObscuringMethod {
  const _PlaceholderObscuringMethod(this.placeholder);

  final Widget placeholder;

  @override
  Widget build(BuildContext context, Widget child) =>
      _Covered(cover: placeholder, child: child);

  @override
  bool operator ==(Object other) =>
      other is _PlaceholderObscuringMethod && other.placeholder == placeholder;

  @override
  int get hashCode => Object.hash(_PlaceholderObscuringMethod, placeholder);
}

class _BuilderObscuringMethod extends ObscuringMethod {
  const _BuilderObscuringMethod(this.builder);

  final ObscuringBuilder builder;

  @override
  Widget build(BuildContext context, Widget child) => builder(context, child);

  @override
  bool operator ==(Object other) =>
      other is _BuilderObscuringMethod && other.builder == builder;

  @override
  int get hashCode => Object.hash(_BuilderObscuringMethod, builder);
}

/// Hides its [child] on screen until the user asks to see it, so a balance or
/// an account number cannot be read over their shoulder.
///
/// ```dart
/// ObscuredRegion(
///   child: Text('\$500.00'),
/// )
/// ```
///
/// While obscured, the child is blurred beyond recognition. Pass another
/// [method] to hide it differently: with a row of dots, with a placeholder,
/// or in a way of your own. To hide a text but leave part of it readable (the
/// currency symbol of an amount, the separators of a date), use
/// `ObscuredText` instead.
///
/// Tapping the region reveals the child and tapping it again hides it, unless
/// [toggleOnTap] is false. Pass a [controller] to reveal or hide from
/// elsewhere, to keep several regions in step, or to hide the content again
/// after a delay.
///
/// The child is hidden again whenever the app leaves the screen. Flutter
/// stops drawing at that point, so the picture the system keeps for the app
/// switcher still shows what was on screen; combine the region with a
/// `SecureRegion` or with one of the app switcher overlays of this plugin to
/// keep a revealed value out of it.
///
/// A method only changes what Flutter itself paints. A native view inside the
/// child (a map, a web view, a video) is drawn by the platform and is not
/// blurred; hide such a child with [ObscuringMethod.dots] or
/// [ObscuringMethod.placeholder], which do not paint the child at all.
///
/// Nor does a method reach what the child has painted elsewhere: an `Ink`
/// decoration, which the `Material` above paints (put a `Material` inside the
/// region), or a menu or a tooltip the child opened before it was hidden.
///
/// A `Hero` in the child does not fly: its flight is painted above the page,
/// outside the region, where a value that is hidden on the way would stay
/// readable until it lands. Put the `Hero` around the region instead. What
/// flies is then a region of its own, and a [controller] hides and reveals
/// it with the others. A `Navigator` in the child still flies the heroes of
/// its own pages; those flights stay inside the region and are hidden with
/// the rest.
///
/// An [ObscuredRegion] only protects against onlookers: a blurred child is
/// still painted, and a revealed one is ordinary screen content. To also keep
/// it out of screenshots and screen recordings, combine it with a
/// `SecureRegion`, either way around:
///
/// ```dart
/// SecureRegion(
///   child: ObscuredRegion(child: Text(balance)),
/// )
/// ```
///
/// Captures then leave the value out both while it is hidden and while it is
/// revealed.
class ObscuredRegion extends StatefulWidget {
  const ObscuredRegion({
    super.key,
    required this.child,
    this.controller,
    this.method = const ObscuringMethod.blur(),
    this.toggleOnTap = true,
    this.semanticsLabel = 'Hidden',
  });

  /// The widget to hide until revealed.
  ///
  /// While hidden it cannot be interacted with, focused, selected, or read by
  /// accessibility services. A field in it that is being typed in gives up
  /// the keyboard when it is hidden.
  final Widget child;

  /// Reveals and hides the child.
  ///
  /// When null, the region manages its own state and starts out obscured.
  final ObscuredRegionController? controller;

  /// How the child is hidden. Defaults to [ObscuringMethod.blur].
  final ObscuringMethod method;

  /// Whether tapping the region reveals and hides the child.
  ///
  /// Set this to false to reveal only through the [controller], for example
  /// after the user has authenticated.
  final bool toggleOnTap;

  /// What accessibility services announce in place of the hidden child.
  final String semanticsLabel;

  @override
  State<ObscuredRegion> createState() => _ObscuredRegionState();
}

class _ObscuredRegionState extends State<ObscuredRegion> {
  // Lets the child keep its state as it moves in and out of whatever the
  // method wraps it in.
  final GlobalKey _childKey = GlobalKey(debugLabel: 'ObscuredRegion child');
  ObscuredRegionController? _ownController;

  ObscuredRegionController get _controller =>
      widget.controller ?? (_ownController ??= ObscuredRegionController());

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleChange);
  }

  @override
  void didUpdateWidget(ObscuredRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    (oldWidget.controller ?? _ownController)?.removeListener(_handleChange);
    if (widget.controller != null) {
      _ownController?.dispose();
      _ownController = null;
    }
    _controller.addListener(_handleChange);
  }

  @override
  void dispose() {
    _controller.removeListener(_handleChange);
    _ownController?.dispose();
    super.dispose();
  }

  void _handleChange() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final bool obscured = _controller.isObscured;
    // Revealing a region inside one that is still obscured shows nothing.
    final ObscuringMethod? method = obscured
        ? widget.method
        : ObscuringScope.methodOf(context);

    final Widget child = KeyedSubtree(key: _childKey, child: widget.child);
    Widget result = child;
    if (obscured) {
      result = IgnorePointer(
        child: ExcludeSemantics(
          child: SelectionContainer.disabled(
            child: Builder(
              builder: (BuildContext context) =>
                  widget.method.build(context, child),
            ),
          ),
        ),
      );
    }
    // Pointers are not the only way in: without this the keyboard could still
    // move the focus to a hidden field or button and use it. Kept in place
    // while the child is revealed, so that a field that has the focus loses
    // it at the moment the child is hidden.
    result = ExcludeFocus(excluding: obscured, child: result);
    // A hero flies above the page, outside the region, where nothing hides
    // it: not a hero from a hidden child, and not one whose child is hidden
    // while it is on its way. A hero in the child stays where it is instead.
    result = HeroMode(enabled: false, child: result);
    result = ObscuringScope(method: method, child: result);
    if (widget.toggleOnTap) {
      result = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _controller.toggle,
        child: result,
      );
    }
    return Semantics(
      label: obscured ? widget.semanticsLabel : null,
      child: result,
    );
  }
}

/// Lays out [child] without painting it, and shows [cover] in its bounds.
class _Covered extends StatelessWidget {
  const _Covered({required this.cover, required this.child});

  final Widget cover;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.topLeft,
      fit: StackFit.passthrough,
      children: <Widget>[
        Visibility(
          visible: false,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: child,
        ),
        Positioned.fill(child: cover),
      ],
    );
  }
}

/// A row of dots as long as the space it is given.
class _ObscuringDots extends StatelessWidget {
  const _ObscuringDots({this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _ObscuringDotsPainter(
        color:
            color ??
            DefaultTextStyle.of(context).style.color ??
            const Color(0xFF757575),
        textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      ),
    );
  }
}

class _ObscuringDotsPainter extends CustomPainter {
  const _ObscuringDotsPainter({
    required this.color,
    required this.textDirection,
  });

  final Color color;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double diameter = math.min(
      size.shortestSide,
      (size.height * 0.3).clamp(3.0, 10.0),
    );
    final double pitch = diameter * 2;
    final int count = math.max(1, ((size.width + diameter) / pitch).floor());
    final Paint paint = Paint()..color = color;
    for (int i = 0; i < count; i++) {
      final double fromStart = diameter / 2 + i * pitch;
      canvas.drawCircle(
        Offset(
          textDirection == TextDirection.ltr
              ? fromStart
              : size.width - fromStart,
          size.height / 2,
        ),
        diameter / 2,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ObscuringDotsPainter oldDelegate) =>
      color != oldDelegate.color || textDirection != oldDelegate.textDirection;
}
