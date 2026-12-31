import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/src/obscuring_blur.dart';

const Color _red = Color(0xFFFF0000);
const Color _green = Color(0xFF00FF00);
const Color _blue = Color(0xFF0000FF);
const Color _black = Color(0xFF000000);

final GlobalKey _screenKey = GlobalKey();

/// A 200x200 green "screen" with [child] at its top left corner.
Widget _screen(Widget child, {TextDirection direction = TextDirection.ltr}) {
  return Directionality(
    textDirection: direction,
    child: DefaultTextStyle(
      style: const TextStyle(color: _black),
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: _screenKey,
          child: SizedBox(
            width: 200,
            height: 200,
            child: ColoredBox(
              color: _green,
              child: Align(alignment: Alignment.topLeft, child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

/// A red box standing in for a sensitive value.
Widget _secret({double width = 60, double height = 20}) => SizedBox(
  width: width,
  height: height,
  child: const ColoredBox(color: _red),
);

/// A 2x2 red speck in the middle of an empty 60x20 box, standing in for the
/// strokes of a text: pure red at (30, 10) when sharp, all but gone once
/// blurred.
Widget _speck() => const SizedBox(
  width: 60,
  height: 20,
  child: Center(
    child: SizedBox(width: 2, height: 2, child: ColoredBox(color: _red)),
  ),
);

/// The fake screen, in RGBA.
Future<ByteData> _screenPixels(WidgetTester tester) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_screenKey));
  return (await tester.runAsync<ByteData?>(() async {
    final image = await boundary.toImage();
    try {
      return await image.toByteData();
    } finally {
      image.dispose();
    }
  }))!;
}

/// The color on the fake screen at [x], [y].
Future<Color> _colorAt(WidgetTester tester, int x, int y) async {
  final ByteData bytes = await _screenPixels(tester);
  final int i = (y * 200 + x) * 4;
  return Color.fromARGB(
    bytes.getUint8(i + 3),
    bytes.getUint8(i),
    bytes.getUint8(i + 1),
    bytes.getUint8(i + 2),
  );
}

/// Where on the fake screen something is plain red, as (x, y).
Future<List<(int, int)>> _redPixels(WidgetTester tester) async {
  final ByteData bytes = await _screenPixels(tester);
  return <(int, int)>[
    for (int i = 0; i < bytes.lengthInBytes; i += 4)
      if (bytes.getUint8(i) > 200 &&
          bytes.getUint8(i + 1) < 60 &&
          bytes.getUint8(i + 2) < 60)
        ((i ~/ 4) % 200, (i ~/ 4) ~/ 200),
  ];
}

/// Tells Flutter about the state of the app the way the platform does, which
/// has it pass through the states in between as well.
Future<void> _sendLifecycle(WidgetTester tester, AppLifecycleState state) {
  return tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.lifecycle.name,
    SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
    (_) {},
  );
}

/// Calls [onState] whenever the state of the app changes.
class _AppObserver with WidgetsBindingObserver {
  _AppObserver(this.onState);

  final void Function(AppLifecycleState state) onState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onState(state);
}

/// Matches a color in which next to nothing of the red speck is left.
final Matcher _blurredAway = predicate<Color>(
  (Color color) => color.r < 0.15 && color.g > 0.85,
  'the background with at most a trace of red',
);

class _Tint extends ObscuringMethod {
  const _Tint();

  @override
  Widget build(BuildContext context, Widget child) {
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: const BoxDecoration(color: _blue),
      child: child,
    );
  }
}

class _Registrar implements SelectionRegistrar {
  @override
  void add(Selectable selectable) {}

  @override
  void remove(Selectable selectable) {}
}

void main() {
  setUp(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.implicitView!.devicePixelRatio = 1.0;
    addTearDown(binding.platformDispatcher.implicitView!.reset);
  });

  group('ObscuredRegion', () {
    testWidgets('blurs the child until tapped', (WidgetTester tester) async {
      await tester.pumpWidget(_screen(ObscuredRegion(child: _speck())));

      expect(await _colorAt(tester, 30, 10), _blurredAway);

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(await _colorAt(tester, 30, 10), _red);
    });

    testWidgets('hides the child again on a second tap', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_screen(ObscuredRegion(child: _speck())));

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();
      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(await _colorAt(tester, 30, 10), _blurredAway);
    });

    testWidgets('blurs more the larger the child is', (
      WidgetTester tester,
    ) async {
      expect(RenderObscuringBlur.sigmaFor(const Size(60, 20)), 6);
      expect(RenderObscuringBlur.sigmaFor(const Size(300, 50)), 15);
      // A figure four times as tall takes four times the blur to hide: this
      // is no place for a ceiling a headline amount would reach.
      expect(RenderObscuringBlur.sigmaFor(const Size(900, 200)), 60);
      // Within bounds all the same: tiny children are still blurred, and the
      // blur stops growing where no text is that large.
      expect(RenderObscuringBlur.sigmaFor(const Size(60, 6)), 4);
      expect(RenderObscuringBlur.sigmaFor(const Size(2000, 1000)), 120);

      await tester.pumpWidget(_screen(ObscuredRegion(child: _speck())));
      expect(
        tester
            .renderObject<RenderObscuringBlur>(find.byType(ObscuringBlur))
            .sigma,
        isNull,
      );
    });

    testWidgets('keeps the blur within the bounds of the child', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.blur(sigma: 2),
            child: _secret(),
          ),
        ),
      );

      // Faded out at the edge instead of spilling over what is next to it.
      // The middle is compared loosely: how a blur rounds is up to the
      // machine it runs on.
      final Color middle = await _colorAt(tester, 30, 10);
      final Color edge = await _colorAt(tester, 58, 10);
      expect(middle.r, greaterThan(0.95));
      expect(middle.g, lessThan(0.05));
      expect(edge.g, greaterThan(middle.g + 0.2));
      expect(await _colorAt(tester, 61, 10), _green);
      expect(await _colorAt(tester, 30, 21), _green);
    });

    testWidgets('blurs by the sigma it is given', (WidgetTester tester) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.blur(sigma: 0.4),
            child: _speck(),
          ),
        ),
      );

      // Barely blurred: most of the speck is still where it was.
      final Color weak = await _colorAt(tester, 30, 10);
      expect(weak.r, greaterThan(0.5));

      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.blur(sigma: 8),
            child: _speck(),
          ),
        ),
      );
      expect(await _colorAt(tester, 30, 10), _blurredAway);
    });

    for (final (String name, ObscuringMethod method)
        in <(String, ObscuringMethod)>[
          ('blur', const ObscuringMethod.blur()),
          ('dots', const ObscuringMethod.dots()),
          ('placeholder', const ObscuringMethod.placeholder(SizedBox())),
          ('a custom method', const _Tint()),
        ]) {
      testWidgets('keeps the size and the state of the child with $name', (
        WidgetTester tester,
      ) async {
        final Widget region = ObscuredRegion(
          method: method,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) =>
                _secret(width: 80, height: 30),
          ),
        );

        await tester.pumpWidget(_screen(region));
        final State hidden = tester.state(find.byType(StatefulBuilder));
        expect(tester.getSize(find.byType(ObscuredRegion)), const Size(80, 30));

        await tester.tap(find.byType(ObscuredRegion));
        await tester.pump();

        expect(tester.state(find.byType(StatefulBuilder)), same(hidden));
        expect(tester.getSize(find.byType(ObscuredRegion)), const Size(80, 30));

        await tester.tap(find.byType(ObscuredRegion));
        await tester.pump();

        expect(tester.state(find.byType(StatefulBuilder)), same(hidden));
      });
    }

    testWidgets('dots: paints dots instead of the child', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.dots(),
            child: _secret(),
          ),
        ),
      );

      // Nothing of the child is painted; a dot sits on the middle line.
      expect(await _colorAt(tester, 30, 2), _green);
      expect(await _colorAt(tester, 3, 10), _black);

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(await _colorAt(tester, 30, 2), _red);
      expect(await _colorAt(tester, 3, 10), _red);
    });

    testWidgets('dots: fill the width, from the start of the line', (
      WidgetTester tester,
    ) async {
      Widget region() => ObscuredRegion(
        method: const ObscuringMethod.dots(),
        child: _secret(),
      );

      // 20 high: dots are 6 wide and 12 apart, so 5 fit in 60.
      await tester.pumpWidget(_screen(region()));
      expect(await _colorAt(tester, 3, 10), _black);
      expect(await _colorAt(tester, 9, 10), _green);
      expect(await _colorAt(tester, 51, 10), _black);
      expect(await _colorAt(tester, 57, 10), _green);

      await tester.pumpWidget(_screen(region(), direction: TextDirection.rtl));
      expect(await _colorAt(tester, 56, 10), _black);
      expect(await _colorAt(tester, 2, 10), _green);
    });

    testWidgets('dots: take the color they are given', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.dots(color: _blue),
            child: _secret(),
          ),
        ),
      );

      expect(await _colorAt(tester, 3, 10), _blue);
    });

    testWidgets('placeholder: shown in the bounds of the child', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: const ObscuringMethod.placeholder(ColoredBox(color: _blue)),
            child: _secret(),
          ),
        ),
      );

      expect(await _colorAt(tester, 1, 1), _blue);
      expect(await _colorAt(tester, 59, 19), _blue);
      expect(await _colorAt(tester, 61, 10), _green);
    });

    testWidgets('builder: shows whatever it returns', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            method: ObscuringMethod.builder(
              (BuildContext context, Widget child) => const SizedBox(
                width: 10,
                height: 10,
                child: ColoredBox(color: _blue),
              ),
            ),
            child: _secret(),
          ),
        ),
      );

      // The child was left out, so the region is as large as its stand-in.
      expect(tester.getSize(find.byType(ObscuredRegion)), const Size(10, 10));
      expect(await _colorAt(tester, 5, 5), _blue);
      expect(await _colorAt(tester, 30, 10), _green);

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(tester.getSize(find.byType(ObscuredRegion)), const Size(60, 20));
      expect(await _colorAt(tester, 30, 10), _red);
    });

    testWidgets('accepts a method written from scratch', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(ObscuredRegion(method: const _Tint(), child: _secret())),
      );

      expect(await _colorAt(tester, 30, 10), _blue);
    });

    test('methods that hide alike are equal', () {
      // Lets widgets that depend on the method skip pointless rebuilds.
      Widget builder(BuildContext context, Widget child) => child;
      const Widget placeholder = SizedBox();
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.blur(), ObscuringMethod.blur());
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.blur(sigma: 3), ObscuringMethod.blur(sigma: 3));
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.blur(sigma: 3), isNot(ObscuringMethod.blur()));
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.dots(), ObscuringMethod.dots());
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.dots(color: _red), isNot(ObscuringMethod.dots()));
      // ignore: prefer_const_constructors
      expect(ObscuringMethod.dots(), isNot(ObscuringMethod.blur()));
      expect(
        // ignore: prefer_const_constructors
        ObscuringMethod.placeholder(placeholder),
        // ignore: prefer_const_constructors
        ObscuringMethod.placeholder(placeholder),
      );
      expect(
        ObscuringMethod.builder(builder),
        ObscuringMethod.builder(builder),
      );
      expect(
        // ignore: prefer_const_constructors
        <ObscuringMethod>{ObscuringMethod.blur(), ObscuringMethod.blur()},
        hasLength(1),
      );
    });

    testWidgets('does not let taps through to the hidden child', (
      WidgetTester tester,
    ) async {
      int childTaps = 0;
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            child: GestureDetector(onTap: () => childTaps++, child: _secret()),
          ),
        ),
      );

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();
      expect(childTaps, 0);
      expect(await _colorAt(tester, 30, 10), _red);

      // Once revealed, the child handles its own taps and stays visible.
      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();
      expect(childTaps, 1);
      expect(await _colorAt(tester, 30, 10), _red);
    });

    testWidgets('keeps the keyboard focus out of the hidden child', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      final FocusNode before = FocusNode(debugLabel: 'before');
      final FocusNode hidden = FocusNode(debugLabel: 'hidden');
      final FocusNode after = FocusNode(debugLabel: 'after');
      addTearDown(before.dispose);
      addTearDown(hidden.dispose);
      addTearDown(after.dispose);

      await tester.pumpWidget(
        _screen(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Focus(focusNode: before, child: _secret()),
              ObscuredRegion(
                controller: controller,
                child: Focus(focusNode: hidden, child: _secret()),
              ),
              Focus(focusNode: after, child: _secret()),
            ],
          ),
        ),
      );

      // Neither "next" on the keyboard nor the app itself can put the focus
      // on a field or a button nobody can see: Enter would press it, and
      // "select all" and "copy" would read it.
      before.requestFocus();
      await tester.pump();
      before.nextFocus();
      await tester.pump();
      expect(after.hasPrimaryFocus, isTrue);
      hidden.requestFocus();
      await tester.pump();
      expect(hidden.hasFocus, isFalse);

      controller.reveal();
      await tester.pump();
      before.requestFocus();
      await tester.pump();
      before.nextFocus();
      await tester.pump();
      expect(hidden.hasPrimaryFocus, isTrue);
    });

    testWidgets('takes the keyboard focus away from a child it hides', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        obscured: false,
      );
      addTearDown(controller.dispose);
      final FocusNode field = FocusNode(debugLabel: 'field');
      addTearDown(field.dispose);

      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            controller: controller,
            child: Focus(focusNode: field, child: _secret()),
          ),
        ),
      );
      field.requestFocus();
      await tester.pump();
      expect(field.hasPrimaryFocus, isTrue);

      // Hidden while it is being typed in, by the delay for example: what is
      // typed next must not go on landing in it, unseen.
      controller.obscure();
      await tester.pump();
      expect(field.hasFocus, isFalse);
    });

    testWidgets('ignores taps when toggleOnTap is false', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      int childTaps = 0;
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            controller: controller,
            toggleOnTap: false,
            child: GestureDetector(onTap: () => childTaps++, child: _speck()),
          ),
        ),
      );

      await tester.tap(find.byType(ObscuredRegion), warnIfMissed: false);
      await tester.pump();
      expect(controller.isObscured, isTrue);
      expect(childTaps, 0);

      controller.reveal();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _red);
    });

    testWidgets('one controller reveals and hides several regions', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _screen(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ObscuredRegion(controller: controller, child: _speck()),
              const SizedBox(height: 40),
              ObscuredRegion(controller: controller, child: _speck()),
            ],
          ),
        ),
      );
      expect(await _colorAt(tester, 30, 10), _blurredAway);
      expect(await _colorAt(tester, 30, 70), _blurredAway);

      controller.toggle();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _red);
      expect(await _colorAt(tester, 30, 70), _red);

      controller.toggle();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _blurredAway);
      expect(await _colorAt(tester, 30, 70), _blurredAway);
    });

    testWidgets('follows a controller that is swapped or removed', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController first = ObscuredRegionController();
      final ObscuredRegionController second = ObscuredRegionController(
        obscured: false,
      );
      addTearDown(first.dispose);
      addTearDown(second.dispose);

      await tester.pumpWidget(
        _screen(ObscuredRegion(controller: first, child: _speck())),
      );
      expect(await _colorAt(tester, 30, 10), _blurredAway);

      await tester.pumpWidget(
        _screen(ObscuredRegion(controller: second, child: _speck())),
      );
      expect(await _colorAt(tester, 30, 10), _red);

      // The old controller no longer drives the region.
      first.reveal();
      second.obscure();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _blurredAway);

      // Without a controller the region goes back to managing itself.
      await tester.pumpWidget(_screen(ObscuredRegion(child: _speck())));
      expect(await _colorAt(tester, 30, 10), _blurredAway);
      second.reveal();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _blurredAway);
      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _red);

      // And hands over to a controller given later.
      await tester.pumpWidget(
        _screen(ObscuredRegion(controller: first, child: _speck())),
      );
      expect(await _colorAt(tester, 30, 10), _red);
      first.obscure();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _blurredAway);
    });

    testWidgets('hides the child when the app leaves the foreground', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        obscured: false,
      );
      addTearDown(controller.dispose);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pumpWidget(
        _screen(ObscuredRegion(controller: controller, child: _speck())),
      );

      // A system dialog over the app does not hide the content.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(controller.isObscured, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(controller.isObscured, isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(controller.isObscured, isTrue);
      expect(await _colorAt(tester, 30, 10), _blurredAway);
    });

    for (final (String name, ObscuringMethod method)
        in <(String, ObscuringMethod)>[
          ('blur', const ObscuringMethod.blur()),
          ('dots', const ObscuringMethod.dots(color: _blue)),
        ]) {
      testWidgets('$name: keeps a hero in the child from flying', (
        WidgetTester tester,
      ) async {
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        final HeroController heroes = HeroController();
        addTearDown(heroes.dispose);
        final ObscuredRegionController controller = ObscuredRegionController();
        addTearDown(controller.dispose);
        Route<void> page(Alignment alignment) => PageRouteBuilder<void>(
          transitionDuration: const Duration(milliseconds: 300),
          pageBuilder: (_, _, _) => Align(
            alignment: alignment,
            child: ObscuredRegion(
              controller: controller,
              method: method,
              toggleOnTap: false,
              child: Hero(tag: 'secret', child: _speck()),
            ),
          ),
        );
        Future<void> openSecondPage() async {
          navigator.currentState!.push(page(Alignment.bottomRight));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
        }

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              observers: <NavigatorObserver>[heroes],
              onGenerateRoute: (_) => page(Alignment.topLeft),
            ),
          ),
        );
        expect(await _redPixels(tester), isEmpty);

        // A hero flies in the overlay of the navigator, above the pages and
        // outside whatever hides it on either of them.
        await openSecondPage();
        expect(await _redPixels(tester), isEmpty);
        await tester.pumpAndSettle();
        expect(await _redPixels(tester), isEmpty);

        // Nor does it fly while the child is revealed: it could be hidden on
        // its way, and nothing would hide what is flying. Half way through,
        // the speck is on both pages and nowhere in between.
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        controller.reveal();
        await tester.pump();
        expect(await _redPixels(tester), hasLength(4));
        await openSecondPage();
        final List<(int, int)> shown = await _redPixels(tester);
        expect(shown, hasLength(8));
        for (final (int x, int y) in shown) {
          expect(
            (x < 40 && y < 20) || (x > 160 && y > 180),
            isTrue,
            reason: 'red at $x, $y',
          );
        }
        controller.obscure();
        await tester.pump();
        expect(await _redPixels(tester), isEmpty);
        await tester.pumpAndSettle();
      });

      testWidgets('$name: hides a region that flies in a hero', (
        WidgetTester tester,
      ) async {
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        final HeroController heroes = HeroController();
        addTearDown(heroes.dispose);
        final ObscuredRegionController controller = ObscuredRegionController();
        addTearDown(controller.dispose);
        Route<void> page(Alignment alignment) => PageRouteBuilder<void>(
          transitionDuration: const Duration(milliseconds: 300),
          pageBuilder: (_, _, _) => Align(
            alignment: alignment,
            child: Hero(
              tag: 'secret',
              child: ObscuredRegion(
                controller: controller,
                method: method,
                toggleOnTap: false,
                child: _speck(),
              ),
            ),
          ),
        );
        Future<void> openSecondPage() async {
          navigator.currentState!.push(page(Alignment.bottomRight));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
        }

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              observers: <NavigatorObserver>[heroes],
              onGenerateRoute: (_) => page(Alignment.topLeft),
            ),
          ),
        );

        // What flies is a region of its own, hidden like the two it flies
        // between.
        await openSecondPage();
        expect(await _redPixels(tester), isEmpty);
        await tester.pumpAndSettle();
        expect(await _redPixels(tester), isEmpty);

        // Revealed, the speck is on its way, on neither page.
        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        controller.reveal();
        await tester.pump();
        expect(await _redPixels(tester), hasLength(4));
        await openSecondPage();
        final List<(int, int)> flying = await _redPixels(tester);
        expect(flying, isNotEmpty);
        for (final (int x, int y) in flying) {
          expect(x, inExclusiveRange(40, 160));
          expect(y, inExclusiveRange(20, 180));
        }

        // Hidden on its way, it is hidden there too, at once.
        controller.obscure();
        for (int frame = 0; frame < 12; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(await _redPixels(tester), isEmpty, reason: 'frame $frame');
        }
        await tester.pumpAndSettle();
        expect(await _redPixels(tester), isEmpty);
      });
    }

    testWidgets('announces a label instead of the hidden child', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            semanticsLabel: 'Balance hidden',
            child: Semantics(label: 'Five hundred dollars', child: _secret()),
          ),
        ),
      );

      expect(find.bySemanticsLabel('Balance hidden'), findsOneWidget);
      expect(find.bySemanticsLabel('Five hundred dollars'), findsNothing);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Balance hidden')),
        matchesSemantics(label: 'Balance hidden', hasTapAction: true),
      );

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(find.bySemanticsLabel('Balance hidden'), findsNothing);
      expect(find.bySemanticsLabel('Five hundred dollars'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('keeps the hidden child out of text selections', (
      WidgetTester tester,
    ) async {
      final _Registrar registrar = _Registrar();
      await tester.pumpWidget(
        _screen(
          SelectionRegistrarScope(
            registrar: registrar,
            child: ObscuredRegion(child: _secret()),
          ),
        ),
      );
      SelectionRegistrar? ofChild() => SelectionContainer.maybeOf(
        tester.element(find.byType(ColoredBox).last),
      );

      // Otherwise "select all" and "copy" would hand over the blurred text.
      expect(ofChild(), isNull);

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();

      expect(ofChild(), same(registrar));
    });

    testWidgets('stays hidden when revealed inside a region that is not', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController outer = ObscuredRegionController();
      final ObscuredRegionController inner = ObscuredRegionController(
        obscured: false,
      );
      addTearDown(outer.dispose);
      addTearDown(inner.dispose);
      await tester.pumpWidget(
        _screen(
          ObscuredRegion(
            controller: outer,
            child: ObscuredRegion(controller: inner, child: _speck()),
          ),
        ),
      );

      expect(await _colorAt(tester, 30, 10), _blurredAway);

      outer.reveal();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _red);

      inner.obscure();
      await tester.pump();
      expect(await _colorAt(tester, 30, 10), _blurredAway);
    });
  });

  group('ObscuredRegionController', () {
    testWidgets('hides the content when the app is hidden, in use or not', (
      WidgetTester tester,
    ) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      // Revealed on a page the user has left since: no region is around to
      // see the app go, and the content must not be found revealed on that
      // page the next day.
      final ObscuredRegionController started = ObscuredRegionController(
        obscured: false,
      );
      final ObscuredRegionController revealed = ObscuredRegionController()
        ..reveal();
      final ObscuredRegionController toggled = ObscuredRegionController()
        ..toggle();
      addTearDown(started.dispose);
      addTearDown(revealed.dispose);
      addTearDown(toggled.dispose);
      int notifications = 0;
      revealed.addListener(() => notifications++);

      // A system dialog over the app does not hide the content.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(started.isObscured, isFalse);
      expect(revealed.isObscured, isFalse);
      expect(toggled.isObscured, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(started.isObscured, isTrue);
      expect(revealed.isObscured, isTrue);
      expect(toggled.isObscured, isTrue);
      expect(notifications, 1);

      // Revealed again after that, it is hidden again the next time.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      revealed.reveal();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(revealed.isObscured, isTrue);
      expect(notifications, 3);
    });

    testWidgets('hides the content of an app that is paused or detached', (
      WidgetTester tester,
    ) async {
      Future<void> send(AppLifecycleState state) {
        return tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.lifecycle.name,
          SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
          (_) {},
        );
      }

      addTearDown(() => send(AppLifecycleState.resumed));
      await send(AppLifecycleState.resumed);

      for (final AppLifecycleState state in <AppLifecycleState>[
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        final ObscuredRegionController controller = ObscuredRegionController(
          obscured: false,
        );
        addTearDown(controller.dispose);

        await send(state);
        expect(controller.isObscured, isTrue, reason: '$state');
        await send(AppLifecycleState.resumed);
      }
    });

    testWidgets('reveals nothing while the app is off screen', (
      WidgetTester tester,
    ) async {
      addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
      await _sendLifecycle(tester, AppLifecycleState.resumed);

      for (final AppLifecycleState state in <AppLifecycleState>[
        // A window that is minimized, a tab that is not the one shown.
        AppLifecycleState.hidden,
        // An app in the background of a phone.
        AppLifecycleState.paused,
      ]) {
        final ObscuredRegionController controller = ObscuredRegionController(
          autoObscureAfter: const Duration(seconds: 30),
        );
        addTearDown(controller.dispose);
        int notifications = 0;
        controller.addListener(() => notifications++);

        // A timer, a message, an answer that took its time: nobody is
        // looking now, and nobody can say who will be later.
        await _sendLifecycle(tester, state);
        controller.reveal();
        expect(controller.isObscured, isTrue, reason: '$state');
        controller.toggle();
        expect(controller.isObscured, isTrue, reason: '$state');
        expect(notifications, 0, reason: '$state');

        await _sendLifecycle(tester, AppLifecycleState.resumed);
        expect(controller.isObscured, isTrue, reason: '$state');
        // Nothing was left running either.
        await tester.pump(const Duration(seconds: 31));
        expect(notifications, 0, reason: '$state');

        controller.reveal();
        expect(controller.isObscured, isFalse, reason: '$state');
        controller.obscure();
      }
    });

    testWidgets('reveals once the app is back, for who waits for that', (
      WidgetTester tester,
    ) async {
      addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
      await _sendLifecycle(tester, AppLifecycleState.resumed);
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);

      // A sign-in page that took over the screen. Its answer can reach the
      // app before the news that the app is on screen again.
      await _sendLifecycle(tester, AppLifecycleState.paused);
      bool asked = false;
      unawaited(
        tester.binding.endOfFrame.then((_) {
          asked = true;
          controller.reveal();
        }),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(asked, isFalse);
      expect(controller.isObscured, isTrue);

      await _sendLifecycle(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(asked, isTrue);
      expect(controller.isObscured, isFalse);
    });

    testWidgets('reveals under a system dialog', (WidgetTester tester) async {
      addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
      await _sendLifecycle(tester, AppLifecycleState.resumed);
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);

      // The prompt that asks for a fingerprint is still up when the app is
      // told the answer.
      await _sendLifecycle(tester, AppLifecycleState.inactive);
      controller.reveal();
      expect(controller.isObscured, isFalse);
      await _sendLifecycle(tester, AppLifecycleState.resumed);
      expect(controller.isObscured, isFalse);
    });

    testWidgets('leaves content that starts revealed off screen as it is', (
      WidgetTester tester,
    ) async {
      addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
      await _sendLifecycle(tester, AppLifecycleState.resumed);

      for (final AppLifecycleState state in <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        await _sendLifecycle(tester, state);
        final ObscuredRegionController controller = ObscuredRegionController(
          obscured: false,
        );
        addTearDown(controller.dispose);

        // On its way back from the background of a phone the app is said to
        // be hidden once more, which is not the same as leaving.
        await _sendLifecycle(tester, AppLifecycleState.resumed);
        expect(controller.isObscured, isFalse, reason: '$state');

        await _sendLifecycle(tester, state);
        expect(controller.isObscured, isTrue, reason: '$state');
        await _sendLifecycle(tester, AppLifecycleState.resumed);
      }
    });

    testWidgets('can be hidden and disposed of while the app is leaving', (
      WidgetTester tester,
    ) async {
      addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
      await _sendLifecycle(tester, AppLifecycleState.resumed);
      final ObscuredRegionController hidden = ObscuredRegionController();
      final ObscuredRegionController disposed = ObscuredRegionController();
      addTearDown(hidden.dispose);

      // An app that hides its values itself when it leaves, as many do, and
      // drops what it no longer needs. It is told before the controllers
      // are, which only start watching once they reveal something.
      final _AppObserver appsOwn = _AppObserver((AppLifecycleState state) {
        if (state != AppLifecycleState.hidden) return;
        hidden.obscure();
        disposed.dispose();
      });
      tester.binding.addObserver(appsOwn);
      addTearDown(() => tester.binding.removeObserver(appsOwn));
      hidden.reveal();
      disposed.reveal();

      await _sendLifecycle(tester, AppLifecycleState.paused);
      expect(tester.takeException(), isNull);
      expect(hidden.isObscured, isTrue);
    });

    testWidgets('stops watching the app once disposed', (
      WidgetTester tester,
    ) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      ObscuredRegionController(obscured: false).dispose();
      (ObscuredRegionController()..reveal()).dispose();

      // A controller that is gone has nothing to hide, or to tell anybody.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(tester.takeException(), isNull);
    });

    test('starts obscured and notifies only on changes', () {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications++);

      expect(controller.isObscured, isTrue);
      controller.obscure();
      expect(notifications, 0);
      controller.reveal();
      controller.reveal();
      expect(controller.isObscured, isFalse);
      expect(notifications, 1);
      controller.toggle();
      expect(controller.isObscured, isTrue);
      expect(notifications, 2);
    });

    testWidgets('hides the content again after autoObscureAfter', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        autoObscureAfter: const Duration(seconds: 10),
      );
      addTearDown(controller.dispose);

      controller.reveal();
      await tester.pump(const Duration(seconds: 9));
      expect(controller.isObscured, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.isObscured, isTrue);
    });

    testWidgets('revealing again restarts the delay', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        autoObscureAfter: const Duration(seconds: 10),
      );
      addTearDown(controller.dispose);

      controller.reveal();
      await tester.pump(const Duration(seconds: 9));
      controller.reveal();
      await tester.pump(const Duration(seconds: 9));
      expect(controller.isObscured, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.isObscured, isTrue);
    });

    testWidgets('hiding by hand cancels the delay', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        autoObscureAfter: const Duration(seconds: 10),
      );
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.reveal();
      controller.obscure();
      await tester.pump(const Duration(seconds: 11));

      expect(notifications, 2);
    });

    testWidgets('applies the delay to content that starts revealed', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        obscured: false,
        autoObscureAfter: const Duration(seconds: 10),
      );
      addTearDown(controller.dispose);

      await tester.pump(const Duration(seconds: 10));

      expect(controller.isObscured, isTrue);
    });

    testWidgets('disposing cancels the delay', (WidgetTester tester) async {
      final ObscuredRegionController controller = ObscuredRegionController(
        autoObscureAfter: const Duration(seconds: 10),
      );
      controller.reveal();
      controller.dispose();

      // A timer left running would fail the test as still pending.
      await tester.pump(const Duration(seconds: 11));
    });
  });
}
