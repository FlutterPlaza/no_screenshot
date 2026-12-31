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
/// Dispose the controller when it is no longer needed.
class ObscuredRegionController extends ChangeNotifier {
  /// Creates a controller. Content starts out hidden unless [obscured] is
  /// false.
  ObscuredRegionController({bool obscured = true, this.autoObscureAfter})
    : assert(autoObscureAfter == null || autoObscureAfter > Duration.zero),
      _obscured = obscured {
    if (!obscured) _restartTimer();
  }

  /// How long content stays revealed before it is hidden again.
  ///
  /// When null, content stays revealed until [obscure] or [toggle] is called
  /// or the app leaves the foreground.
  final Duration? autoObscureAfter;

  bool _obscured;
  Timer? _timer;

  /// Whether content is currently hidden.
  bool get isObscured => _obscured;

  /// Shows the content. Calling this while content is already revealed
  /// restarts [autoObscureAfter].
  void reveal() {
    _restartTimer();
    if (!_obscured) return;
    _obscured = false;
    notifyListeners();
  }

  /// Hides the content.
  void obscure() {
    _timer?.cancel();
    _timer = null;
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

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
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
  /// is returned cannot be interacted with, selected, or read by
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
/// The child is hidden again whenever the app leaves the foreground. Flutter
/// stops drawing at that point, so the picture the system keeps for the app
/// switcher still shows what was on screen; combine the region with a
/// `SecureRegion` or with one of the app switcher overlays of this plugin to
/// keep a revealed value out of it.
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
  /// While hidden it cannot be interacted with, selected, or read by
  /// accessibility services.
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
  late final AppLifecycleListener _lifecycle;

  ObscuredRegionController get _controller =>
      widget.controller ?? (_ownController ??= ObscuredRegionController());

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleChange);
    // `hidden` rather than `inactive`: a system dialog over the app (a
    // biometric prompt confirming the reveal, say) must not hide it again.
    _lifecycle = AppLifecycleListener(onHide: () => _controller.obscure());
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
    _lifecycle.dispose();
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
