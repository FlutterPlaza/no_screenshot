import 'package:flutter/widgets.dart';
import 'package:no_screenshot/obscured_region.dart';

/// Tells the widgets below an `ObscuredRegion` how they are being hidden.
///
/// Whatever Flutter paints is hidden by the region itself. A `SecureRegion`
/// shows its child through a native view, which the region cannot reach, so
/// it reads the method from here and applies it to its own copy of the child.
class ObscuringScope extends InheritedWidget {
  const ObscuringScope({super.key, required this.method, required super.child});

  /// How the content is hidden, or null while it is revealed.
  final ObscuringMethod? method;

  /// The method hiding the content around [context], or null when nothing
  /// hides it.
  static ObscuringMethod? methodOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ObscuringScope>()?.method;

  @override
  bool updateShouldNotify(ObscuringScope oldWidget) =>
      method != oldWidget.method;
}
