import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_screenshot/constants.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/secure_region.dart';

const Color _red = Color(0xFFFF0000);
const Color _green = Color(0xFF00FF00);
const Color _blue = Color(0xFF0000FF);
const Color _transparent = Color(0x00000000);

/// One `update` call received by a fake native view.
class _Update {
  _Update(this.viewId, Map<Object?, Object?> arguments)
    : width = arguments['width']! as int,
      height = arguments['height']! as int,
      background = arguments['background'] as int?,
      pixels = arguments['pixels']! as Uint8List;

  final int viewId;
  final int width;
  final int height;
  final int? background;
  final Uint8List pixels;

  Color pixelAt(int x, int y) => _rgba(pixels, (y * width + x) * 4);

  /// How many pixels of the copy are red.
  int get redPixels => _countRed(pixels);
}

int _countRed(Uint8List bytes) {
  int count = 0;
  for (int i = 0; i < bytes.length; i += 4) {
    if (bytes[i] > 200 && bytes[i + 1] < 60 && bytes[i + 2] < 60) count++;
  }
  return count;
}

Color _rgba(Uint8List bytes, int i) =>
    Color.fromARGB(bytes[i + 3], bytes[i], bytes[i + 1], bytes[i + 2]);

/// Stands in for the native side: records platform view creation and what
/// each view is asked to show.
class _FakeNativeViews {
  _FakeNativeViews(
    this.tester, {
    this.answerCalls = true,
    this.failUpdates,
    this.reportsCompositing = true,
  }) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      _handlePlatformViews,
    );
    _watchFrames();
    addTearDown(() {
      _disposed = true;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      );
      for (final MethodChannel channel in _channels) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      }
    });
  }

  final WidgetTester tester;

  /// When false, views are created but nothing listens on their channel, as
  /// when a view is disposed while a copy is on its way.
  final bool answerCalls;

  /// Whether every view says by itself when Flutter starts and stops drawing
  /// it, as the Android view does: after each frame, going by whether the
  /// frame holds the view. Set to false to say so with [setComposited].
  bool reportsCompositing;
  bool _disposed = false;

  /// What each view last told Dart about being drawn.
  final Map<int, bool> _composited = <int, bool>{};

  /// What `update` calls fail with, while not null.
  PlatformException? failUpdates;

  /// What `clear` calls fail with, while not null.
  PlatformException? failClears;

  /// What `clear` calls wait for before they are answered, while not null.
  Completer<void>? holdClears;

  final List<Map<Object?, Object?>> created = <Map<Object?, Object?>>[];
  final List<_Update> updates = <_Update>[];

  /// The `background` argument of each `clear` call.
  final List<int?> clears = <int?>[];

  /// The view each `clear` call was for.
  final List<int> clearedViews = <int>[];

  /// The name of every call that was answered, in the order they came.
  final List<String> calls = <String>[];
  final List<MethodChannel> _channels = <MethodChannel>[];

  /// The `background` the view was created with.
  int? get createdBackground {
    final Uint8List? params = created.single['params'] as Uint8List?;
    if (params == null) return null;
    final Object? decoded = const StandardMessageCodec().decodeMessage(
      ByteData.sublistView(params),
    );
    return (decoded! as Map<Object?, Object?>)['background'] as int?;
  }

  Future<Object?> _handlePlatformViews(MethodCall call) async {
    if (call.method == 'create') {
      final Map<Object?, Object?> arguments =
          call.arguments as Map<Object?, Object?>;
      created.add(arguments);
      _composited[arguments['id']! as int] = false;
      if (answerCalls) _listen(arguments['id']! as int);
    }
    return null;
  }

  void _watchFrames() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      if (reportsCompositing) _reportCompositing();
      _watchFrames();
    });
  }

  /// Tells Dart which views the frame that was just drawn holds, where that
  /// is news.
  void _reportCompositing() {
    final Set<int> drawn = <int>{};
    void visit(Layer? layer) {
      if (layer is PlatformViewLayer) drawn.add(layer.viewId);
      if (layer is ContainerLayer) {
        for (
          Layer? child = layer.firstChild;
          child != null;
          child = child.nextSibling
        ) {
          visit(child);
        }
      }
    }

    for (final RenderView view in tester.binding.renderViews) {
      visit(view.debugLayer);
    }
    for (final int viewId in _composited.keys.toList()) {
      final bool now = drawn.contains(viewId);
      if (_composited[viewId] != now) setComposited(viewId, now);
    }
  }

  /// Has the view say that Flutter is drawing it, or has stopped.
  ///
  /// Only the Android view says so. Returns whether anything was listening.
  Future<bool> setComposited(int viewId, bool value) async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    final ByteData? reply = await sendFromView(viewId, 'composited', value);
    // Nothing listens until the widget has heard that its view exists: the
    // view is asked again after the next frame.
    if (reply != null) _composited[viewId] = value;
    return reply != null;
  }

  /// Sends a call from a view to its widget. Returns the reply, which is null
  /// when nothing was listening or the call was not understood.
  Future<ByteData?> sendFromView(int viewId, String method, Object? arguments) {
    final Completer<ByteData?> reply = Completer<ByteData?>();
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      '$secureRegionViewType/$viewId',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      ),
      reply.complete,
    );
    return reply.future;
  }

  /// Takes a view away without its widget hearing of it: nothing answers on
  /// its channel after that.
  void forget(int viewId) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel('$secureRegionViewType/$viewId'),
      null,
    );
  }

  void _listen(int viewId) {
    final MethodChannel channel = MethodChannel(
      '$secureRegionViewType/$viewId',
    );
    _channels.add(channel);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      MethodCall call,
    ) async {
      final Map<Object?, Object?> arguments =
          call.arguments as Map<Object?, Object?>;
      switch (call.method) {
        case 'update':
          if (failUpdates != null) throw failUpdates!;
          updates.add(_Update(viewId, arguments));
        case 'clear':
          await holdClears?.future;
          if (failClears != null) throw failClears!;
          clears.add(arguments['background'] as int?);
          clearedViews.add(viewId);
        default:
          fail('Unexpected call ${call.method}');
      }
      calls.add(call.method);
      return null;
    });
  }
}

/// Lets the engine finish rasterizing and reading back pending copies.
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

final GlobalKey _screenKey = GlobalKey();

/// A 200x200 green "screen" with [child] at its top left corner.
Widget _screen(
  Widget child, {
  AlignmentGeometry alignment = Alignment.topLeft,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: _screenKey,
        child: SizedBox(
          width: 200,
          height: 200,
          child: ColoredBox(
            color: _green,
            child: Align(alignment: alignment, child: child),
          ),
        ),
      ),
    ),
  );
}

Widget _box(Color color, {double width = 40, double height = 30}) => SizedBox(
  width: width,
  height: height,
  child: ColoredBox(color: color),
);

/// A 2x2 red speck in the middle of an empty 60x20 box, standing in for the
/// strokes of a text: opaque red at (30, 10) when sharp, all but gone once
/// blurred.
Widget _speck() => const SizedBox(
  width: 60,
  height: 20,
  child: Center(
    child: SizedBox(width: 2, height: 2, child: ColoredBox(color: _red)),
  ),
);

/// Matches a pixel of a copy in which next to nothing of the speck is left.
final Matcher _blurredAway = predicate<Color>(
  (Color color) => color.a < 0.15,
  'at most a trace of the speck',
);

/// Takes the app to the background, as far as Flutter can tell.
void _hideApp(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
}

/// Brings the app back to the foreground.
void _showApp(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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

/// Lets pending copies run their course, as [_settle] does, but without
/// drawing a frame.
Future<void> _settleWithoutFrames(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

/// Draws a frame although the app is hidden, as Flutter does when the app is
/// started in the background or its window changes size there.
Future<void> _forceFrame(WidgetTester tester) async {
  tester.binding.scheduleForcedFrame();
  await tester.pump();
}

/// A page that covers the whole fake screen, and so whatever is under it.
Route<void> _coveringPage() => PageRouteBuilder<void>(
  pageBuilder: (_, _, _) => const ColoredBox(color: _blue),
);

/// What Flutter itself puts on the fake screen, in RGBA.
///
/// Platform views are not part of this image, just as they are not part of
/// Flutter's own surface.
Future<Uint8List> _flutterScreen(WidgetTester tester) {
  return _pictureOf(
    tester,
    tester.renderObject<RenderRepaintBoundary>(find.byKey(_screenKey)),
  );
}

/// The picture an app takes of some of its own widgets, in RGBA.
Future<Uint8List> _pictureOf(
  WidgetTester tester,
  RenderRepaintBoundary boundary,
) async {
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final image = await boundary.toImage();
    try {
      return await image.toByteData();
    } finally {
      image.dispose();
    }
  }))!;
  return bytes.buffer.asUint8List();
}

/// A 20x10 red box in a region of its own, in a card the app can take a
/// picture of through [card].
Widget _cardWithRegion(GlobalKey card) => RepaintBoundary(
  key: card,
  child: SizedBox(
    width: 20,
    height: 10,
    child: SecureRegion(child: _box(_red, width: 20, height: 10)),
  ),
);

/// The color Flutter itself puts on screen at [x], [y] of the fake screen.
Future<Color> _paintedByFlutter(WidgetTester tester, int x, int y) async {
  return _rgba(await _flutterScreen(tester), (y * 200 + x) * 4);
}

/// How many pixels of the fake screen Flutter itself paints red.
Future<int> _redPaintedByFlutter(WidgetTester tester) async {
  return _countRed(await _flutterScreen(tester));
}

/// A navigator whose pages fly their heroes, starting on [first].
Widget _flyingPages(
  WidgetTester tester,
  GlobalKey<NavigatorState> navigator,
  Route<void> first,
) {
  final HeroController heroes = HeroController();
  addTearDown(heroes.dispose);
  return _screen(
    Navigator(
      key: navigator,
      observers: <NavigatorObserver>[heroes],
      onGenerateRoute: (_) => first,
    ),
  );
}

/// A page with [child] in the corner [alignment] says, that takes 300 ms to
/// appear.
Route<void> _cornerPage(Alignment alignment, Widget child) {
  return PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (_, _, _) => Align(alignment: alignment, child: child),
  );
}

void main() {
  setUp(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.implicitView!.devicePixelRatio = 1.0;
    addTearDown(binding.platformDispatcher.implicitView!.reset);
  });

  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.iOS,
    TargetPlatform.android,
  ]) {
    group('on $platform', () {
      testWidgets('reports per-widget protection as supported', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        expect(SecureRegion.isSupported, isTrue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('shows the child through a native view only', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);

        expect(native.created, hasLength(1));
        expect(native.created.single['viewType'], secureRegionViewType);
        final _Update update = native.updates.single;
        expect(update.viewId, native.created.single['id']);
        expect((update.width, update.height), (40, 30));
        expect(update.pixels, hasLength(40 * 30 * 4));
        expect(update.pixelAt(0, 0), _red);
        expect(update.pixelAt(39, 29), _red);

        // Flutter's own surface must not contain the child.
        expect(await _paintedByFlutter(tester, 20, 15), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('copies the child again when it repaints', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
        await _settle(tester);

        expect(native.created, hasLength(1));
        expect(native.updates, hasLength(2));
        expect(native.updates.last.pixelAt(20, 15), _blue);
        expect(await _paintedByFlutter(tester, 20, 15), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('notices repaints behind a nested repaint boundary', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final ValueNotifier<Color> color = ValueNotifier<Color>(_red);
        addTearDown(color.dispose);

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: RepaintBoundary(
                child: ValueListenableBuilder<Color>(
                  valueListenable: color,
                  builder: (BuildContext context, Color value, _) =>
                      _box(value),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(native.updates.single.pixelAt(20, 15), _red);

        color.value = _blue;
        await tester.pump();
        await _settle(tester);

        expect(native.updates, hasLength(2));
        expect(native.updates.last.pixelAt(20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('does not copy again when only its surroundings change', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        // Moves the region without changing what it shows.
        await tester.pumpWidget(
          _screen(
            SecureRegion(child: _box(_red)),
            alignment: Alignment.bottomRight,
          ),
        );
        await _settle(tester);

        expect(
          tester.getTopLeft(find.byType(SecureRegion)),
          const Offset(160, 170),
        );
        expect(native.updates, hasLength(1));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('copies at the device pixel ratio and follows its changes', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        tester.view.devicePixelRatio = 2.0;

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(
          (native.updates.single.width, native.updates.single.height),
          (80, 60),
        );

        tester.view.devicePixelRatio = 3.0;
        await tester.pump();
        await _settle(tester);

        expect(
          (native.updates.last.width, native.updates.last.height),
          (120, 90),
        );
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('keeps the child interactive', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        int taps = 0;

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: GestureDetector(onTap: () => taps++, child: _box(_red)),
            ),
          ),
        );
        await _settle(tester);
        await tester.tap(find.byType(SecureRegion));

        expect(taps, 1);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('takes the size of its child', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);

        await tester.pumpWidget(
          _screen(SecureRegion(child: _box(_red, width: 70, height: 20))),
        );

        expect(tester.getSize(find.byType(SecureRegion)), const Size(70, 20));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('ignores a native view that went away mid-copy', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(
          tester,
          answerCalls: false,
        );

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);

        expect(native.created, hasLength(1));
        expect(tester.takeException(), isNull);
        expect(await _paintedByFlutter(tester, 20, 15), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('reports a failed copy and keeps the child off screen', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(
          tester,
          failUpdates: PlatformException(code: 'invalid_arguments'),
        );

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);

        expect(tester.takeException(), isA<PlatformException>());
        expect(await _paintedByFlutter(tester, 20, 15), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('empties the native view when a copy fails', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        native.failUpdates = PlatformException(code: 'invalid_arguments');
        await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
        await _settle(tester);

        // The view must not go on showing the red box as if it were current.
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.calls, <String>['update', 'clear']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('reports a native view that cannot be emptied', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        native.failClears = PlatformException(code: 'unavailable');
        _hideApp(tester);
        await _settle(tester);

        // Nothing more can be done about the view for now; what must not
        // happen is that nobody hears of it.
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.calls, <String>['update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('tries again to empty a native view that could not be', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (_, _, _) => Align(
                  alignment: Alignment.topLeft,
                  child: SecureRegion(child: _box(_red)),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(native.calls, <String>['update']);

        // Under a page the view is emptied, and that fails: it still holds
        // the red box.
        native.failClears = PlatformException(code: 'draw_failed');
        navigator.currentState!.push(_coveringPage());
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.calls, <String>['update']);

        // The next thing that asks for a copy finds nothing to copy, and
        // that the view is not empty yet.
        native.failClears = null;
        tester.binding.platformDispatcher.implicitView!.devicePixelRatio = 2.0;
        await tester.pump();
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('looks at a view that could not be emptied when the app is '
          'resumed', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (_, _, _) => Align(
                  alignment: Alignment.topLeft,
                  child: SecureRegion(child: _box(_red)),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        native.failClears = PlatformException(code: 'draw_failed');
        navigator.currentState!.push(_coveringPage());
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.calls, <String>['update']);

        // Something of the system's was over the app for a moment. The page
        // is still over the region, and nothing else would look at the view
        // again before the page goes.
        native.failClears = null;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('says nothing when the view to empty is gone', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(native.calls, <String>['update']);

        // A view that no longer exists shows nothing: that is not an error,
        // and there is nothing to try again.
        native.forget(native.created.single['id']! as int);
        _hideApp(tester);
        await _settle(tester);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('says nothing when the view to empty was replaced before '
          'it could not be', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        Widget app({required bool offstage, Color? backgroundColor}) => _screen(
          Offstage(
            offstage: offstage,
            child: SecureRegion(
              backgroundColor: backgroundColor,
              child: _box(_red),
            ),
          ),
        );

        await tester.pumpWidget(app(offstage: false));
        await _settle(tester);
        expect(native.calls, <String>['update']);

        // The view is emptied as its child stops being drawn, and the
        // answer is a long time coming.
        final Completer<void> answer = Completer<void>();
        native
          ..holdClears = answer
          ..failClears = PlatformException(code: 'draw_failed');
        await tester.pumpWidget(app(offstage: true));
        await _settle(tester);

        // Meanwhile another view takes the place of the first, and is given
        // the child.
        await tester.pumpWidget(app(offstage: false, backgroundColor: _blue));
        await _settle(tester);
        expect(native.created, hasLength(2));
        expect(native.calls, <String>['update', 'update']);
        expect(native.updates.last.viewId, native.created.last['id']);

        // The first view could not be emptied. It is gone, and what it says
        // is nothing to the one in its place: no error, and nothing to look
        // at again when the app is resumed.
        answer.complete();
        await _settle(tester);
        native
          ..holdClears = null
          ..failClears = null;
        expect(tester.takeException(), isNull);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _settle(tester);
        expect(native.calls, <String>['update', 'update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('tries a failed copy again when the app is resumed', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(
          tester,
          failUpdates: PlatformException(code: 'invalid_arguments'),
        );

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.updates, isEmpty);

        native.failUpdates = null;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _settle(tester);

        expect(native.updates.single.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('empties the native view while the app is hidden', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(native.calls, <String>['update']);

        _hideApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // Back in the foreground the child is copied again, unchanged or not.
        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        expect(native.updates.last.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('drops a copy the app was hidden in the middle of', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        // The first copy is still being made.
        _hideApp(tester);
        await _settle(tester);

        // The view never had anything to show, so there is nothing to forget.
        expect(native.calls, isEmpty);

        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('does not start again a copy the app was hidden during', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final ValueNotifier<Color> color = ValueNotifier<Color>(_red);
        addTearDown(color.dispose);

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: ValueListenableBuilder<Color>(
                valueListenable: color,
                builder: (BuildContext context, Color value, _) => _box(value),
              ),
            ),
          ),
        );
        // The first copy is being made when the child changes, which calls
        // for another one after it. Then the app is hidden.
        await tester.pump();
        color.value = _blue;
        await tester.pump();
        _hideApp(tester);
        await _settle(tester);

        expect(native.calls, isEmpty);

        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update']);
        expect(native.updates.single.pixelAt(20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });

      for (final AppLifecycleState state in <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        testWidgets('copies nothing while the app is ${state.name}', (
          WidgetTester tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
          final _FakeNativeViews native = _FakeNativeViews(tester);

          // Built and painted while the app is in the background.
          await _sendLifecycle(tester, state);
          await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
          await _forceFrame(tester);
          await _settle(tester);
          expect(native.created, hasLength(1));
          expect(native.calls, isEmpty);

          await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
          await _forceFrame(tester);
          await _settle(tester);
          expect(native.calls, isEmpty);

          await _sendLifecycle(tester, AppLifecycleState.resumed);
          await _settle(tester);
          expect(native.calls, <String>['update']);
          expect(native.updates.single.pixelAt(20, 15), _blue);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('waits for a frame before it copies a shown app', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(
          tester,
          failUpdates: PlatformException(code: 'invalid_arguments'),
        );
        final ObscuredRegionController controller = ObscuredRegionController(
          obscured: false,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: ObscuredRegion(controller: controller, child: _speck()),
            ),
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isA<PlatformException>());
        native.failUpdates = null;

        // Hidden and shown again without a frame in between, as on a device.
        // The value was hidden on the way out, but the child has not been
        // painted since: neither the failed copy that is due again nor
        // anything else may copy it as it is.
        _hideApp(tester);
        expect(controller.isObscured, isTrue);
        _showApp(tester);
        await _settleWithoutFrames(tester);
        expect(native.updates, isEmpty);

        await _settle(tester);
        expect(native.updates.single.pixelAt(30, 10), _blurredAway);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('starts over when the app is hidden again before a frame', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        _hideApp(tester);
        _showApp(tester);
        _hideApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('copies again when the app is back from being detached', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _sendLifecycle(tester, AppLifecycleState.resumed));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await _sendLifecycle(tester, AppLifecycleState.resumed);
        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(native.calls, <String>['update']);

        await _sendLifecycle(tester, AppLifecycleState.detached);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // Android brings an app back this way after the user left it with
        // the back button.
        await _sendLifecycle(tester, AppLifecycleState.resumed);
        await _settleWithoutFrames(tester);
        expect(native.calls, <String>['update', 'clear']);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('forgets the child while a page covers it', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        final ObscuredRegionController controller = ObscuredRegionController(
          obscured: false,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (_, _, _) => Align(
                  alignment: Alignment.topLeft,
                  child: SecureRegion(
                    child: ObscuredRegion(
                      controller: controller,
                      child: _speck(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(native.updates.single.pixelAt(30, 10), _red);

        // Flutter stops painting what is under the new page, the child
        // included, so from here on the view could only show the past.
        navigator.currentState!.push(_coveringPage());
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // The value is hidden while nobody can see it...
        controller.obscure();
        await tester.pump();
        await _settle(tester);
        // ...and the app leaves and comes back, which asks for a copy.
        _hideApp(tester);
        await _settle(tester);
        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // Back on screen, the view has nothing to show until it is given the
        // child as it looks now.
        navigator.currentState!.pop();
        await tester.pump();
        expect(native.calls, <String>['update', 'clear']);
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        expect(native.updates.last.pixelAt(30, 10), _blurredAway);
        debugDefaultTargetPlatformOverride = null;
      });

      for (final (String how, Widget Function(bool, Widget) wrap)
          in <(String, Widget Function(bool hidden, Widget child))>[
            (
              'offstage',
              (bool hidden, Widget child) =>
                  Offstage(offstage: hidden, child: child),
            ),
            (
              'not visible',
              (bool hidden, Widget child) => Visibility(
                visible: !hidden,
                maintainState: true,
                child: child,
              ),
            ),
            (
              'see-through',
              (bool hidden, Widget child) =>
                  Opacity(opacity: hidden ? 0 : 1, child: child),
            ),
            (
              'not the one a stack shows',
              (bool hidden, Widget child) => IndexedStack(
                index: hidden ? 1 : 0,
                children: <Widget>[child, _box(_blue)],
              ),
            ),
          ]) {
        testWidgets('forgets the child while it is $how', (
          WidgetTester tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          Widget app({required bool hidden}) =>
              _screen(wrap(hidden, SecureRegion(child: _box(_red))));

          await tester.pumpWidget(app(hidden: false));
          await _settle(tester);
          expect(native.calls, <String>['update']);

          await tester.pumpWidget(app(hidden: true));
          await _settle(tester);
          expect(native.created, hasLength(1));
          expect(native.calls, <String>['update', 'clear']);

          // Nothing about the child changed, and yet it has to be copied
          // again.
          await tester.pumpWidget(app(hidden: false));
          await _settle(tester);
          expect(native.calls, <String>['update', 'clear', 'update']);
          expect(native.updates.last.pixelAt(20, 15), _red);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('forgets the child while what it follows is gone', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final LayerLink link = LayerLink();
        final ValueNotifier<bool> target = ValueNotifier<bool>(true);
        final ValueNotifier<Color> color = ValueNotifier<Color>(_red);
        addTearDown(target.dispose);
        addTearDown(color.dispose);
        // A bubble attached to something else on the page, as the options of
        // a field and the details of a row are. The two are painted apart, as
        // a row of a list and what is above the list are: each has its size
        // from outside and a layer of its own, so one changes without
        // anything being done to the other.
        await tester.pumpWidget(
          _screen(
            SizedBox(
              width: 200,
              height: 200,
              child: Stack(
                children: <Widget>[
                  Positioned(
                    left: 0,
                    top: 100,
                    width: 40,
                    height: 30,
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: target,
                        builder: (_, bool there, _) => there
                            ? CompositedTransformTarget(
                                link: link,
                                child: _box(_green),
                              )
                            : _box(_green),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 40,
                    height: 30,
                    child: RepaintBoundary(
                      child: CompositedTransformFollower(
                        link: link,
                        showWhenUnlinked: false,
                        child: SecureRegion(
                          child: ValueListenableBuilder<Color>(
                            valueListenable: color,
                            builder: (_, Color value, _) => _box(value),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(native.calls, <String>['update']);

        // With nothing to follow, the follower is left out of what Flutter
        // draws, region and native view included. Nothing says so: the
        // layers stay where they are.
        target.value = false;
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // What the child turns into meanwhile is not copied...
        color.value = _blue;
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // ...before the follower is drawn again, and then it is.
        target.value = true;
        await _settle(tester);
        expect(native.created, hasLength(1));
        expect(native.calls, <String>['update', 'clear', 'update']);
        expect(native.updates.last.pixelAt(20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('is shown by a follower that needs nothing to follow', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final LayerLink link = LayerLink();

        // Such a follower draws what is in it wherever it is told to when it
        // has no target, so the region is on screen all along.
        await tester.pumpWidget(
          _screen(
            CompositedTransformFollower(
              link: link,
              child: SecureRegion(child: _box(_red)),
            ),
          ),
        );
        await _settle(tester);
        await tester.pump();
        await _settle(tester);
        expect(native.calls, <String>['update']);
        expect(native.updates.single.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('forgets the child while it is scrolled out of view', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final ScrollController scroll = ScrollController();
        addTearDown(scroll.dispose);

        await tester.pumpWidget(
          _screen(
            ListView(
              controller: scroll,
              children: <Widget>[
                Align(
                  alignment: Alignment.topLeft,
                  child: SecureRegion(child: _box(_red)),
                ),
                const SizedBox(height: 400),
              ],
            ),
          ),
        );
        await _settle(tester);
        expect(native.calls, <String>['update']);

        // Just out of view: the list keeps the region around, but no longer
        // paints it.
        scroll.jumpTo(100);
        await tester.pump();
        await _settle(tester);
        expect(find.byType(SecureRegion, skipOffstage: false), findsOneWidget);
        expect(native.created, hasLength(1));
        expect(native.calls, <String>['update', 'clear']);

        scroll.jumpTo(0);
        await tester.pump();
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('forgets a child that has no size left', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        await tester.pumpWidget(
          _screen(SecureRegion(child: _box(_red, width: 0))),
        );
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        expect(native.updates.last.pixelAt(20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('is passed over by the keyboard focus', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final FocusNode before = FocusNode(debugLabel: 'before');
        final FocusNode after = FocusNode(debugLabel: 'after');
        addTearDown(before.dispose);
        addTearDown(after.dispose);

        await tester.pumpWidget(
          _screen(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Focus(focusNode: before, child: _box(_blue)),
                SecureRegion(child: _box(_red)),
                Focus(focusNode: after, child: _box(_blue)),
              ],
            ),
          ),
        );
        await _settle(tester);

        // "Next" on the keyboard must go from one field to the other, not to
        // a native view that shows nothing to type in.
        before.requestFocus();
        await tester.pump();
        expect(before.hasPrimaryFocus, isTrue);
        before.nextFocus();
        await tester.pump();
        expect(after.hasPrimaryFocus, isTrue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('takes a region inside it as part of its child', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        Widget app(Color color) => _screen(
          SecureRegion(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: SecureRegion(
                backgroundColor: _blue,
                child: _box(color, width: 20, height: 10),
              ),
            ),
          ),
        );

        await tester.pumpWidget(app(_red));
        await _settle(tester);

        // The region inside has a native view like any other, but nothing is
        // put in it: that view is itself inside the other region, which
        // could not have copied it. The other region shows everything.
        expect(native.created, hasLength(2));
        final Object? outer = native.created.first['id'];
        Set<Object?> viewsShowing() => <Object?>{
          for (final _Update update in native.updates) update.viewId,
        };
        expect(viewsShowing(), <Object?>{outer});
        final _Update update = native.updates.last;
        expect((update.width, update.height), (40, 30));
        expect(update.pixelAt(5, 5), _transparent);
        expect(update.pixelAt(20, 15), _red);
        expect(await _redPaintedByFlutter(tester), 0);

        // The region inside changes, and the one around it copies.
        await tester.pumpWidget(app(_green));
        await _settle(tester);
        expect(viewsShowing(), <Object?>{outer});
        expect(native.clears, isEmpty);
        expect(native.updates.last.pixelAt(20, 15), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('keeps a region inside it in pictures of its child', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey part = GlobalKey();
        Widget app(Color color) => _screen(
          SecureRegion(
            child: RepaintBoundary(
              key: part,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: SecureRegion(child: _box(color, width: 20, height: 10)),
              ),
            ),
          ),
        );

        await tester.pumpWidget(app(_red));
        await _settle(tester);
        // Two changes in a row: the copy of the first is still being made
        // when the second is painted, so that one is copied later.
        await tester.pumpWidget(app(_blue));
        await tester.pumpWidget(app(_red));

        // Meanwhile the app takes a picture of some of its own widgets, to
        // share it, say. From inside a region that is the app's business,
        // and the region in there is part of the picture like the rest.
        final RenderRepaintBoundary boundary = tester
            .renderObject<RenderRepaintBoundary>(find.byKey(part));
        final ByteData picture = (await tester.runAsync<ByteData?>(() async {
          final image = await boundary.toImage();
          try {
            return await image.toByteData();
          } finally {
            image.dispose();
          }
        }))!;
        expect(_rgba(picture.buffer.asUint8List(), (15 * 40 + 20) * 4), _red);

        // The copy made after that is of the whole child, as ever.
        await _settle(tester);
        expect(native.updates.last.viewId, native.created.first['id']);
        expect(native.updates.last.pixelAt(20, 15), _red);
        expect(native.updates.last.pixelAt(5, 5), _transparent);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('follows a region into another one and out again', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey key = GlobalKey();
        final Widget region = SecureRegion(
          key: key,
          child: _box(_red, width: 20, height: 10),
        );

        await tester.pumpWidget(_screen(region));
        await _settle(tester);
        final Object? own = native.created.single['id'];
        expect(native.updates.single.viewId, own);

        // Inside another region its child is part of what that one shows,
        // and its own view, which is no longer on screen, is emptied.
        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: Padding(padding: const EdgeInsets.all(10), child: region),
            ),
          ),
        );
        await _settle(tester);
        expect(native.created, hasLength(2));
        final Object? other = native.created.last['id'];
        expect(native.clearedViews, <Object?>[own]);
        expect(native.updates.last.viewId, other);
        expect(native.updates.last.pixelAt(5, 5), _transparent);
        expect(native.updates.last.pixelAt(20, 15), _red);
        expect(await _redPaintedByFlutter(tester), 0);

        // On its own again, it shows its child itself.
        await tester.pumpWidget(_screen(region));
        await _settle(tester);
        expect(native.created, hasLength(2));
        expect(native.updates.last.viewId, own);
        expect(native.updates.last.pixelAt(10, 5), _red);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      for (final bool belowFollower in <bool>[false, true]) {
        testWidgets('takes in a region that arrives as it was painted'
            '${belowFollower ? ', below a follower' : ''}', (
          WidgetTester tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          final LayerLink link = LayerLink();
          final GlobalKey key = GlobalKey();
          // The same size and the same place wherever it goes: nothing asks
          // for it to be painted again when it moves.
          final Widget region = SizedBox(
            width: 20,
            height: 10,
            child: SecureRegion(
              key: key,
              child: _box(_red, width: 20, height: 10),
            ),
          );
          Widget inside(Color neighbour) => _screen(
            SecureRegion(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (belowFollower)
                    CompositedTransformFollower(link: link, child: region)
                  else
                    region,
                  _box(neighbour, width: 20, height: 10),
                ],
              ),
            ),
          );

          await tester.pumpWidget(_screen(region));
          await _settle(tester);
          final Object? own = native.created.single['id'];
          expect(native.updates.last.viewId, own);

          await tester.pumpWidget(inside(_blue));
          await _settle(tester);
          final Object? other = native.created.last['id'];
          expect(native.updates.last.viewId, other);
          expect(native.updates.last.pixelAt(10, 5), _red);
          expect(native.updates.last.pixelAt(30, 5), _blue);

          // And in every copy after that, whatever makes the outer region
          // take one.
          await tester.pumpWidget(inside(_transparent));
          await _settle(tester);
          expect(native.updates.last.viewId, other);
          expect(native.updates.last.pixelAt(10, 5), _red);
          expect(native.updates.last.pixelAt(30, 5), _transparent);
          expect(await _redPaintedByFlutter(tester), 0);
          expect(tester.takeException(), isNull);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('goes on showing a region that arrived when it is put '
          'elsewhere inside the other', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey key = GlobalKey();
        final Widget region = SizedBox(
          width: 20,
          height: 10,
          child: SecureRegion(
            key: key,
            child: _box(_red, width: 20, height: 10),
          ),
        );
        Widget inside({required double after}) => _screen(
          SecureRegion(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(width: after, height: 10),
                region,
              ],
            ),
          ),
        );

        await tester.pumpWidget(_screen(region));
        await _settle(tester);
        await tester.pumpWidget(inside(after: 0));
        await _settle(tester);
        final Object? other = native.created.last['id'];
        expect(native.updates.last.viewId, other);
        expect(native.updates.last.pixelAt(10, 5), _red);

        // Nothing of the inner region is painted again for this: Flutter
        // puts what it kept of it in another place. What it kept from the
        // time the region was on its own is empty, and must not be that.
        await tester.pumpWidget(inside(after: 20));
        await _settle(tester);
        expect(native.updates.last.viewId, other);
        expect(native.updates.last.pixelAt(10, 5), _transparent);
        expect(native.updates.last.pixelAt(30, 5), _red);
        expect(await _redPaintedByFlutter(tester), 0);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      });

      for (final bool copiedFirst in <bool>[false, true]) {
        testWidgets('keeps a region off the screen that leaves as it was '
            'painted${copiedFirst ? ', and is copied before the frame' : ''}', (
          WidgetTester tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          final GlobalKey key = GlobalKey();
          final Widget region = SizedBox(
            width: 20,
            height: 10,
            child: SecureRegion(
              key: key,
              child: _box(_red, width: 20, height: 10),
            ),
          );

          await tester.pumpWidget(_screen(SecureRegion(child: region)));
          await _settle(tester);
          final Object? outer = native.created.first['id'];
          final Object? own = native.created.last['id'];
          expect(native.updates.last.viewId, outer);
          expect(native.updates.last.pixelAt(10, 5), _red);

          // What Flutter kept of it from the copies of the outer region is
          // the child itself. On its own, none of that may be put on screen.
          if (copiedFirst) {
            // A frame that is painted and not shown, as before an app's
            // first one: the region is copied, for its own view now, before
            // Flutter puts together what goes on screen.
            await tester.pumpWidget(_screen(region), phase: EnginePhase.paint);
            await _settleWithoutFrames(tester);
            await tester.pump();
          } else {
            await tester.pumpWidget(_screen(region));
          }
          expect(await _redPaintedByFlutter(tester), 0);
          await _settle(tester);
          expect(await _redPaintedByFlutter(tester), 0);
          expect(native.updates.last.viewId, own);
          expect(native.updates.last.pixelAt(10, 5), _red);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('keeps a region out of a picture it leaves into', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final SnapshotController snapshot = SnapshotController(
          allowSnapshotting: true,
        );
        addTearDown(snapshot.dispose);
        final GlobalKey key = GlobalKey();
        final Widget region = SizedBox(
          width: 20,
          height: 10,
          child: SecureRegion(
            key: key,
            child: _box(_red, width: 20, height: 10),
          ),
        );

        await tester.pumpWidget(_screen(SecureRegion(child: region)));
        await _settle(tester);

        // Out of the outer region and straight into something that draws a
        // picture of what is in it: the layers of the region are taken from
        // one to the other without ever being in the tree in between.
        await tester.pumpWidget(
          _screen(
            SnapshotWidget(
              controller: snapshot,
              mode: SnapshotMode.forced,
              child: region,
            ),
          ),
        );
        expect(await _redPaintedByFlutter(tester), 0);
        await _settle(tester);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      // Flutter keeps what it made of the layers between two regions, and
      // inside another region that holds the child. Nothing tells the inner
      // region when it leaves the outer one while neither is drawn.
      for (final String how in <String>['offstage', 'in a tab not shown']) {
        testWidgets('keeps a region off the screen that left another one '
            '$how, after a picture', (WidgetTester tester) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          final GlobalKey card = GlobalKey();
          final Widget region = _cardWithRegion(card);
          Widget app({required bool shown, required bool wrapped}) {
            final Widget page = Align(
              alignment: Alignment.topLeft,
              child: wrapped ? SecureRegion(child: region) : region,
            );
            return _screen(
              how == 'offstage'
                  ? Offstage(offstage: !shown, child: page)
                  : IndexedStack(
                      index: shown ? 0 : 1,
                      children: <Widget>[page, _box(_blue)],
                    ),
            );
          }

          await tester.pumpWidget(app(shown: true, wrapped: true));
          await _settle(tester);
          expect(native.updates.last.pixelAt(10, 5), _red);

          await tester.pumpWidget(app(shown: false, wrapped: true));
          await _settle(tester);
          // The app takes a picture of the card, from inside the outer
          // region: the child is part of it, and of what Flutter keeps.
          final RenderRepaintBoundary boundary = tester
              .renderObject<RenderRepaintBoundary>(
                find.byKey(card, skipOffstage: false),
              );
          expect(_countRed(await _pictureOf(tester, boundary)), 200);

          // The outer region goes while nothing is drawn, and with it what
          // made the picture one of part of a region.
          await tester.pumpWidget(app(shown: false, wrapped: false));
          await _settle(tester);
          expect(_countRed(await _pictureOf(tester, boundary)), 0);

          await tester.pumpWidget(app(shown: true, wrapped: false));
          expect(await _redPaintedByFlutter(tester), 0);
          await _settle(tester);
          expect(await _redPaintedByFlutter(tester), 0);
          expect(native.updates.last.viewId, native.created.last['id']);
          expect(native.updates.last.pixelAt(10, 5), _red);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('keeps a region off the screen that left another one under '
          'a page, after a picture', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final GlobalKey card = GlobalKey();
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        final ValueNotifier<bool> wrapped = ValueNotifier<bool>(true);
        addTearDown(wrapped.dispose);
        final Widget region = _cardWithRegion(card);

        await tester.pumpWidget(
          _screen(
            Navigator(
              key: navigator,
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (_, _, _) => ValueListenableBuilder<bool>(
                  valueListenable: wrapped,
                  builder: (_, bool isWrapped, _) => Align(
                    alignment: Alignment.topLeft,
                    child: isWrapped ? SecureRegion(child: region) : region,
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);

        // A page that slides off to the side when it is closed, which shows
        // the page under it for as long as that takes.
        navigator.currentState!.push(
          PageRouteBuilder<void>(
            reverseTransitionDuration: const Duration(milliseconds: 300),
            pageBuilder: (_, _, _) => const ColoredBox(color: _blue),
            transitionsBuilder:
                (_, Animation<double> animation, _, Widget child) =>
                    SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(1, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
          ),
        );
        await tester.pumpAndSettle();
        await _settle(tester);

        final RenderRepaintBoundary boundary = tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(card, skipOffstage: false),
            );
        expect(_countRed(await _pictureOf(tester, boundary)), 200);
        wrapped.value = false;
        await tester.pump();
        await _settle(tester);

        navigator.currentState!.pop();
        await tester.pump();
        for (int frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(await _redPaintedByFlutter(tester), 0, reason: 'frame $frame');
        }
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      // Here the outer region stays, and so does its layer, with the layers
      // of what left it still below: nothing was painted since. Only the
      // render objects know that the card is on its own.
      for (final String how in <String>['offstage', 'in a tab not shown']) {
        testWidgets('keeps a region out of a picture of what it left another '
            'one in, $how', (WidgetTester tester) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          final GlobalKey card = GlobalKey();
          final Widget region = _cardWithRegion(card);
          Widget app({required bool shown, required bool inside}) {
            final Widget page = Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SecureRegion(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _box(_blue, width: 20, height: 10),
                      if (inside) region,
                    ],
                  ),
                ),
                if (!inside) region,
              ],
            );
            return _screen(
              how == 'offstage'
                  ? Offstage(offstage: !shown, child: page)
                  : IndexedStack(
                      index: shown ? 0 : 1,
                      alignment: Alignment.topLeft,
                      children: <Widget>[page, _box(_green)],
                    ),
            );
          }

          await tester.pumpWidget(app(shown: true, inside: true));
          await _settle(tester);
          final Object? outer = native.created.first['id'];
          expect(native.updates.last.viewId, outer);
          expect(native.updates.last.pixelAt(30, 5), _red);

          await tester.pumpWidget(app(shown: false, inside: true));
          await _settle(tester);
          await tester.pumpWidget(app(shown: false, inside: false));
          await _settle(tester);

          // Flutter lets the app take this picture: nothing in the card has
          // to be painted again for having moved.
          final RenderRepaintBoundary boundary = tester
              .renderObject<RenderRepaintBoundary>(
                find.byKey(card, skipOffstage: false),
              );
          expect(boundary.debugNeedsPaint, isFalse);
          expect(_countRed(await _pictureOf(tester, boundary)), 0);

          await tester.pumpWidget(app(shown: true, inside: false));
          expect(await _redPaintedByFlutter(tester), 0);
          await _settle(tester);
          expect(await _redPaintedByFlutter(tester), 0);
          expect(_countRed(await _pictureOf(tester, boundary)), 0);
          // On its own again, the region shows its child itself.
          expect(native.updates.last.viewId, isNot(outer));
          expect(native.updates.last.pixelAt(10, 5), _red);
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('keeps a region that is gone out of a picture of what it '
          'was painted in', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final GlobalKey card = GlobalKey();
        Widget app({required bool shown, required bool there}) => _screen(
          Offstage(
            offstage: !shown,
            child: Align(
              alignment: Alignment.topLeft,
              child: SecureRegion(
                child: RepaintBoundary(
                  key: card,
                  child: SizedBox(
                    width: 20,
                    height: 10,
                    child: there
                        ? SecureRegion(child: _box(_red, width: 20, height: 10))
                        : null,
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(app(shown: true, there: true));
        await _settle(tester);
        await tester.pumpWidget(app(shown: false, there: true));
        await _settle(tester);
        await tester.pumpWidget(app(shown: false, there: false));
        await _settle(tester);

        // The card has to be painted again, and nothing does so while the
        // page is not drawn: its layers are still those of the region that
        // is gone. In a debug build Flutter stops an app that asks for a
        // picture now. A release build has no such check.
        final RenderRepaintBoundary boundary = tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(card, skipOffstage: false),
            );
        expect(boundary.debugNeedsPaint, isTrue);
        final OffsetLayer layer = boundary.debugLayer! as OffsetLayer;
        final ByteData picture = (await tester.runAsync<ByteData?>(() async {
          final image = await layer.toImage(Offset.zero & boundary.size);
          try {
            return await image.toByteData();
          } finally {
            image.dispose();
          }
        }))!;
        expect(_countRed(picture.buffer.asUint8List()), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('shows a region inside it again after a snapshot', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final SnapshotController snapshot = SnapshotController();
        addTearDown(snapshot.dispose);
        // What a transition does to the page it moves: it draws a picture of
        // it for as long as it lasts, and the page itself after that.
        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: SnapshotWidget(
                controller: snapshot,
                mode: SnapshotMode.forced,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: SecureRegion(child: _box(_red, width: 20, height: 10)),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        final Object? outer = native.created.first['id'];
        expect(native.updates.last.viewId, outer);
        expect(native.updates.last.pixelAt(20, 15), _red);

        // The picture is taken away from the outer region, where the inner
        // one is on its own and gives nothing.
        snapshot.allowSnapshotting = true;
        await _settle(tester);
        expect(native.updates.last.viewId, outer);
        expect(native.updates.last.redPixels, 0);
        expect(await _redPaintedByFlutter(tester), 0);

        snapshot.allowSnapshotting = false;
        await _settle(tester);
        expect(native.updates.last.viewId, outer);
        expect(native.updates.last.pixelAt(20, 15), _red);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('lets what is outside follow a target in its child', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final LayerLink link = LayerLink();
        // The handles of a selection, the options of a field: they are in
        // an overlay and follow something in the child.
        await tester.pumpWidget(
          _screen(
            Stack(
              children: <Widget>[
                Positioned(
                  left: 50,
                  top: 70,
                  child: SecureRegion(
                    child: CompositedTransformTarget(
                      link: link,
                      child: _box(_red),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  child: CompositedTransformFollower(
                    link: link,
                    showWhenUnlinked: false,
                    offset: const Offset(0, 30),
                    child: _box(_blue, width: 10, height: 10),
                  ),
                ),
              ],
            ),
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(native.updates.last.pixelAt(20, 15), _red);
        // Right below the child, wherever that is.
        expect(await _paintedByFlutter(tester, 55, 105), _blue);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('leaves a region its own view where an overlay paints it', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final OverlayPortalController portal = OverlayPortalController()
          ..show();
        // A menu opened from inside a region, with a region of its own
        // around what it shows: the widget of that region is inside the
        // first one, but the overlay paints it, somewhere else.
        late final OverlayEntry entry;
        addTearDown(
          () => entry
            ..remove()
            ..dispose(),
        );
        entry = OverlayEntry(
          builder: (BuildContext context) => Align(
            alignment: Alignment.topLeft,
            child: SecureRegion(
              child: OverlayPortal(
                controller: portal,
                overlayChildBuilder: (BuildContext context) => Positioned(
                  left: 100,
                  top: 100,
                  child: SecureRegion(child: _box(_red)),
                ),
                child: _box(_blue),
              ),
            ),
          ),
        );

        await tester.pumpWidget(
          _screen(Overlay(initialEntries: <OverlayEntry>[entry])),
        );
        await _settle(tester);

        expect(native.created, hasLength(2));
        expect(await _redPaintedByFlutter(tester), 0);
        final Map<int, _Update> shown = <int, _Update>{
          for (final _Update update in native.updates) update.viewId: update,
        };
        expect(shown, hasLength(2));
        expect(shown[native.created.first['id']]!.pixelAt(20, 15), _blue);
        expect(shown[native.created.last['id']]!.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('keeps a hero in its child from flying in the open', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        Route<void> page(Alignment alignment) => _cornerPage(
          alignment,
          SecureRegion(
            child: Hero(tag: 'secret', child: _box(_red)),
          ),
        );

        await tester.pumpWidget(
          _flyingPages(tester, navigator, page(Alignment.topLeft)),
        );
        await _settle(tester);
        expect(await _redPaintedByFlutter(tester), 0);

        // A hero flies in the overlay of the navigator, above the pages and
        // outside whatever is around it on either of them.
        navigator.currentState!.push(page(Alignment.bottomRight));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(await _redPaintedByFlutter(tester), 0);

        await tester.pumpAndSettle();
        await _settle(tester);
        expect(await _redPaintedByFlutter(tester), 0);
        // It stayed where it was, and is shown there.
        expect(native.created, hasLength(2));
        expect(native.updates.last.viewId, native.created.last['id']);
        expect(native.updates.last.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('protects a hero that flies with the region in it', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        Route<void> page(Alignment alignment) => _cornerPage(
          alignment,
          Hero(
            tag: 'secret',
            child: SecureRegion(child: _box(_red)),
          ),
        );

        await tester.pumpWidget(
          _flyingPages(tester, navigator, page(Alignment.topLeft)),
        );
        await _settle(tester);
        final int atRest = native.created.length;

        navigator.currentState!.push(page(Alignment.bottomRight));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        await _settle(tester);

        // What flies is another region around the same child, with a native
        // view of its own that is given the child to show.
        expect(await _redPaintedByFlutter(tester), 0);
        final Set<Object?> before = <Object?>{
          for (final Map<Object?, Object?> view in native.created.take(atRest))
            view['id'],
        };
        final Iterable<_Update> inFlight = native.updates.where(
          (_Update update) => !before.contains(update.viewId),
        );
        expect(inFlight, isNotEmpty);
        expect(inFlight.last.pixelAt(20, 15), _red);

        await tester.pumpAndSettle();
        await _settle(tester);
        expect(await _redPaintedByFlutter(tester), 0);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('survives a follower in its child', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final LayerLink link = LayerLink();

        // On every frame Flutter asks the layers what the status bar should
        // look like. A follower can only answer once it has been drawn, and
        // in a region that is in the copy made after the frame.
        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: AnnotatedRegion<String>(
                value: 'dark icons',
                child: SizedBox(
                  width: 60,
                  height: 40,
                  child: Stack(
                    children: <Widget>[
                      CompositedTransformTarget(link: link, child: _box(_blue)),
                      RepaintBoundary(
                        child: CompositedTransformFollower(
                          link: link,
                          child: _box(_red, width: 10, height: 10),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        await _settle(tester);
        expect(tester.takeException(), isNull);
        expect(native.updates.last.pixelAt(5, 5), _red);
        expect(native.updates.last.pixelAt(30, 5), _blue);

        // Once the follower has been drawn it can answer, and the answer of
        // what is around it is found again.
        final ContainerLayer screen =
            tester.binding.renderViews.single.debugLayer!;
        expect(screen.find<String>(const Offset(50, 35)), 'dark icons');
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('lets Flutter find what its child says about the page', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);

        // The way an app bar says which color the status bar icons take.
        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: AnnotatedRegion<String>(
                value: 'dark icons',
                child: _box(_red),
              ),
            ),
          ),
        );
        await _settle(tester);

        final ContainerLayer screen =
            tester.binding.renderViews.single.debugLayer!;
        expect(screen.find<String>(const Offset(20, 15)), 'dark icons');
        expect(screen.find<String>(const Offset(120, 15)), isNull);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('leaves a child that is too large empty, and says so once', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        // 40 x 30 as a screen with that many pixels to the point shows it.
        Widget app(double pixelRatio, Color color, {bool drawn = true}) =>
            MediaQuery(
              data: MediaQueryData(devicePixelRatio: pixelRatio),
              child: Offstage(
                offstage: !drawn,
                child: _screen(SecureRegion(child: _box(color))),
              ),
            );

        // 20 000 pixels wide.
        await tester.pumpWidget(app(500, _red));
        await _settle(tester);
        expect(native.calls, isEmpty);
        expect(
          tester.takeException(),
          isA<FlutterError>().having(
            (FlutterError error) => error.message,
            'message',
            allOf(contains('20000 x 15000'), contains('16384')),
          ),
        );

        // Still too large: nothing more to say.
        await tester.pumpWidget(app(500, _blue));
        await _settle(tester);
        expect(native.calls, isEmpty);
        expect(tester.takeException(), isNull);

        // Nor after a copy was asked for while the region was not drawn (a
        // screen with other pixels asks for one), which says nothing about
        // the size of the child. 16 000 x 12 000 is too many pixels as well.
        await tester.pumpWidget(app(500, _blue, drawn: false));
        await _settle(tester);
        await tester.pumpWidget(app(400, _blue, drawn: false));
        await _settle(tester);
        await tester.pumpWidget(app(400, _blue));
        await _settle(tester);
        expect(native.calls, isEmpty);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(app(1, _blue));
        await _settle(tester);
        expect(native.calls, <String>['update']);
        expect(native.updates.single.pixelAt(20, 15), _blue);

        // 4 800 x 3 600: short enough either way, and too many pixels. What
        // the view shows is not the child any more, so it goes.
        await tester.pumpWidget(app(120, _blue));
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);
        expect(
          tester.takeException(),
          isA<FlutterError>().having(
            (FlutterError error) => error.message,
            'message',
            contains('4800 x 3600'),
          ),
        );
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('has no limit for a region that is part of another', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        // A row of a list in a region, itself a region, and far longer than
        // a copy can be. The copy is of what the list shows of it.
        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: SizedBox(
                width: 40,
                height: 30,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SecureRegion(
                    child: _box(_red, width: 20000, height: 30),
                  ),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);
        expect(native.updates.last.viewId, native.created.first['id']);
        expect(native.updates.last.width, 40);
        expect(native.updates.last.height, 30);
        expect(native.updates.last.pixelAt(39, 29), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      for (final String side in <String>['wide', 'high']) {
        testWidgets('copies a child as $side as a copy can be, and no more', (
          WidgetTester tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          final _FakeNativeViews native = _FakeNativeViews(tester);
          // At 8 192 pixels to the point, one pixel across and [points] long.
          const double pixel = 1 / 8192;
          Widget app(double points) => MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 8192),
            child: _screen(
              SecureRegion(
                child: side == 'wide'
                    ? _box(_red, width: points, height: pixel)
                    : _box(_red, width: pixel, height: points),
              ),
            ),
          );

          // 16 385 pixels.
          await tester.pumpWidget(app(2 + pixel));
          await _settle(tester);
          expect(native.calls, isEmpty);
          expect(tester.takeException(), isA<FlutterError>());

          // 16 384 pixels.
          await tester.pumpWidget(app(2));
          await _settle(tester);
          expect(native.calls, <String>['update']);
          final _Update update = native.updates.single;
          expect((
            update.width,
            update.height,
          ), side == 'wide' ? (16384, 1) : (1, 16384));
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('copies the child into a view that replaces the first', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _settle(tester);
        expect(native.updates.single.viewId, native.created.single['id']);

        // A background goes around everything the region is made of, native
        // view included: that one is made anew. The child is kept as it is,
        // so nothing else asks for a copy.
        await tester.pumpWidget(
          _screen(SecureRegion(backgroundColor: _blue, child: _box(_red))),
        );
        await _settle(tester);
        expect(native.created, hasLength(2));
        expect(native.updates.last.viewId, native.created.last['id']);
        expect(native.updates.last.pixelAt(20, 15), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('tells accessibility about the child, not the native view', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final SemanticsHandle semantics = tester.ensureSemantics();

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: Semantics(label: 'Balance', child: _box(_red)),
            ),
          ),
        );
        await _settle(tester);

        expect(find.bySemanticsLabel('Balance'), findsOneWidget);
        // A native view that shows a picture has nothing to say, and would
        // only be one more stop on the way through the page.
        final List<int> platformViews = <int>[];
        void visit(SemanticsNode node) {
          final int? id = node.platformViewId;
          if (id != null) platformViews.add(id);
          node.visitChildren((SemanticsNode child) {
            visit(child);
            return true;
          });
        }

        visit(
          tester
              .binding
              .renderViews
              .single
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!,
        );
        expect(platformViews, isEmpty);
        semantics.dispose();
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('keeps the state of its child when it is hidden and shown', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        _FakeNativeViews(tester);
        final ObscuredRegionController controller = ObscuredRegionController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _screen(
            ObscuredRegion(
              controller: controller,
              child: SecureRegion(
                child: StatefulBuilder(
                  builder: (BuildContext context, StateSetter setState) =>
                      _speck(),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);
        final State hidden = tester.state(find.byType(StatefulBuilder));

        controller.reveal();
        await tester.pump();
        await _settle(tester);
        expect(tester.state(find.byType(StatefulBuilder)), same(hidden));

        controller.obscure();
        await tester.pump();
        await _settle(tester);
        expect(tester.state(find.byType(StatefulBuilder)), same(hidden));
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('blurs its copy inside an obscured region', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final ObscuredRegionController controller = ObscuredRegionController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _screen(
            ObscuredRegion(
              controller: controller,
              child: SecureRegion(child: _speck()),
            ),
          ),
        );
        await _settle(tester);

        // The blur around the region cannot reach the native view, so the
        // copy shown there has to be blurred itself.
        expect(native.updates.single.pixelAt(30, 10), _blurredAway);
        expect(await _paintedByFlutter(tester, 30, 10), _green);

        controller.reveal();
        await tester.pump();
        await _settle(tester);

        expect(native.updates, hasLength(2));
        expect(native.updates.last.pixelAt(30, 10), _red);
        expect(await _paintedByFlutter(tester, 30, 10), _green);

        controller.obscure();
        await tester.pump();
        await _settle(tester);

        expect(native.updates, hasLength(3));
        expect(native.updates.last.pixelAt(30, 10), _blurredAway);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('blurs its copy under a revealed region in a hidden one', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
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
              child: ObscuredRegion(
                controller: inner,
                child: SecureRegion(child: _speck()),
              ),
            ),
          ),
        );
        await _settle(tester);
        expect(native.updates.single.pixelAt(30, 10), _blurredAway);

        outer.reveal();
        await tester.pump();
        await _settle(tester);
        expect(native.updates.last.pixelAt(30, 10), _red);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('is not shown at all by a method that does not paint it', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        final ObscuredRegionController controller = ObscuredRegionController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _screen(
            ObscuredRegion(
              controller: controller,
              method: const ObscuringMethod.dots(color: _blue),
              child: SecureRegion(child: _speck()),
            ),
          ),
        );
        await _settle(tester);

        // Hidden: dots painted by Flutter, nothing sent to the native view.
        expect(native.updates, isEmpty);
        expect(await _paintedByFlutter(tester, 3, 10), _blue);

        controller.reveal();
        await tester.pump();
        await _settle(tester);

        expect(native.updates.single.pixelAt(30, 10), _red);
        expect(await _paintedByFlutter(tester, 3, 10), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('copies an obscured region inside it as it looks', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(
          _screen(SecureRegion(child: ObscuredRegion(child: _speck()))),
        );
        await _settle(tester);

        expect(native.updates.single.pixelAt(30, 10), _blurredAway);
        expect(await _paintedByFlutter(tester, 30, 10), _green);

        await tester.tap(find.byType(ObscuredRegion));
        await tester.pump();
        await _settle(tester);

        expect(native.updates.last.pixelAt(30, 10), _red);
        expect(await _paintedByFlutter(tester, 30, 10), _green);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets(
        'never shows a revealed value again after the app was hidden',
        (WidgetTester tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => _showApp(tester));
          final _FakeNativeViews native = _FakeNativeViews(tester);
          final ObscuredRegionController controller = ObscuredRegionController(
            obscured: false,
          );
          addTearDown(controller.dispose);

          await tester.pumpWidget(
            _screen(
              SecureRegion(
                child: ObscuredRegion(controller: controller, child: _speck()),
              ),
            ),
          );
          await _settle(tester);
          expect(native.updates.single.pixelAt(30, 10), _red);

          // Leaving hides the value, but Flutter draws no frame to show it.
          _hideApp(tester);
          await _settle(tester);
          expect(controller.isObscured, isTrue);
          expect(native.calls, <String>['update', 'clear']);

          _showApp(tester);
          await _settle(tester);
          expect(native.calls, <String>['update', 'clear', 'update']);
          expect(native.updates.last.pixelAt(30, 10), _blurredAway);
          debugDefaultTargetPlatformOverride = null;
        },
      );

      testWidgets('stops copying once removed', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        // Removed while the first copy is still being made.
        await tester.pumpWidget(_screen(_box(_blue)));
        await _settle(tester);

        expect(native.updates, isEmpty);
        expect(tester.takeException(), isNull);
        expect(await _paintedByFlutter(tester, 20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });
    });
  }

  testWidgets('asks Android for a Hybrid Composition view', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final _FakeNativeViews native = _FakeNativeViews(tester);

    await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
    await _settle(tester);

    expect(native.created.single['hybrid'], isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  // Flutter's engine stops the app when a copy is waiting to be rasterized
  // while the raster thread hands its work to the platform thread, which it
  // does for the first frame that holds a Hybrid Composition view.
  group('on Android, before Flutter draws the native view', () {
    testWidgets('makes no copy', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      expect(native.created, hasLength(1));
      expect(native.calls, isEmpty);
      expect(await _redPaintedByFlutter(tester), 0);

      final int viewId = native.created.single['id']! as int;
      expect(await native.setComposited(viewId, true), isTrue);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      expect(native.updates.single.pixelAt(20, 15), _red);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('copies the child as it is once the view is drawn', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
      await _settle(tester);
      expect(native.calls, isEmpty);

      await native.setComposited(native.created.single['id']! as int, true);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      expect(native.updates.single.pixelAt(20, 15), _blue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('makes no copy of a change either, and drops the old picture', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await native.setComposited(viewId, true);
      await _settle(tester);
      expect(native.calls, <String>['update']);

      // Flutter stops drawing the view. It keeps its picture for as long as
      // that still shows the child.
      await native.setComposited(viewId, false);
      await _settle(tester);
      expect(native.calls, <String>['update']);

      // The view would come back with the red box otherwise.
      await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear']);

      await native.setComposited(viewId, true);
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear', 'update']);
      expect(native.updates.last.pixelAt(20, 15), _blue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('keeps the picture of a child that did not change', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await native.setComposited(viewId, true);
      await _settle(tester);

      await native.setComposited(viewId, false);
      await _settle(tester);
      await native.setComposited(viewId, true);
      await _settle(tester);
      // Told twice over that it is drawn, too.
      await native.sendFromView(viewId, 'composited', true);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('asks for a frame when the view says it is no longer drawn', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await native.setComposited(viewId, true);
      // Drawn: there is nothing to wait for.
      expect(tester.binding.hasScheduledFrame, isFalse);
      await _settle(tester);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // The page stands still, and only a frame with the view in it makes
      // the view say that it is drawn again.
      await native.setComposited(viewId, false);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('asks for no frame for a view whose child is not drawn', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );
      Widget app({required bool offstage}) => _screen(
        Offstage(
          offstage: offstage,
          child: SecureRegion(child: _box(_red)),
        ),
      );

      await tester.pumpWidget(app(offstage: false));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await native.setComposited(viewId, true);
      await _settle(tester);

      // A frame that leaves the view out: no later one brings it back.
      await tester.pumpWidget(app(offstage: true));
      await _settle(tester);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await native.setComposited(viewId, false);
      expect(tester.binding.hasScheduledFrame, isFalse);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('drops a copy it was about to make when the view is hidden '
        'again at once', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;

      // The first frame that holds a view is drawn twice over, and the view
      // is hidden in between. Both arrive before the widget gets to copy.
      final Future<bool> drawn = native.setComposited(viewId, true);
      final Future<bool> hidden = native.setComposited(viewId, false);
      await drawn;
      await hidden;
      await _settle(tester);
      expect(native.calls, isEmpty);

      await native.setComposited(viewId, true);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      expect(native.updates.single.pixelAt(20, 15), _red);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('lets a copy that is under way finish', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;

      // The copy starts as soon as the view has said it is drawn, and the
      // view is hidden while the copy is being rasterized.
      await native.setComposited(viewId, true);
      await native.setComposited(viewId, false);
      await _settle(tester);
      expect(native.calls, <String>['update']);
      expect(native.updates.single.pixelAt(20, 15), _red);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('waits for a view that replaces the first', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int first = native.created.single['id']! as int;
      await native.setComposited(first, true);
      await _settle(tester);
      expect(native.updates.single.viewId, first);

      // The native view is made anew, as in 'copies the child into a view
      // that replaces the first'.
      await tester.pumpWidget(
        _screen(SecureRegion(backgroundColor: _blue, child: _box(_red))),
      );
      await _settle(tester);
      expect(native.created, hasLength(2));
      final int second = native.created.last['id']! as int;
      expect(native.updates, hasLength(1));

      // What the view that is gone says does not count for the new one.
      expect(await native.setComposited(first, true), isFalse);
      await _settle(tester);
      expect(native.updates, hasLength(1));

      await native.setComposited(second, true);
      await _settle(tester);
      expect(native.updates, hasLength(2));
      expect(native.updates.last.viewId, second);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('waits again after the app was hidden', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => _showApp(tester));
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await native.setComposited(viewId, true);
      await _settle(tester);
      expect(native.calls, <String>['update']);

      // Android takes the window away, and with it the view.
      _hideApp(tester);
      await native.setComposited(viewId, false);
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear']);

      // Back in front, the first frame is drawn on the raster thread again.
      _showApp(tester);
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear']);

      await native.setComposited(viewId, true);
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear', 'update']);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('stops listening to its view once removed', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;
      await tester.pumpWidget(_screen(_box(_blue)));
      await _settle(tester);

      expect(await native.setComposited(viewId, true), isFalse);
      await _settle(tester);
      expect(native.calls, isEmpty);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('does not answer calls it does not know', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(
        tester,
        reportsCompositing: false,
      );

      await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
      await _settle(tester);
      final int viewId = native.created.single['id']! as int;

      expect(await native.sendFromView(viewId, 'drawn', true), isNull);
      await _settle(tester);
      expect(native.calls, isEmpty);
      // Anything but true means the view is not drawn.
      expect(await native.sendFromView(viewId, 'composited', 1), isNotNull);
      await _settle(tester);
      expect(native.calls, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('follows the frames when the view reports by itself', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);
      final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        _screen(
          Navigator(
            key: navigator,
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => Align(
                alignment: Alignment.topLeft,
                child: SecureRegion(child: _box(_red)),
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(native.calls, <String>['update']);

      // Under a page that covers it, the view is no longer part of the
      // frames, and says so.
      navigator.currentState!.push(_coveringPage());
      await tester.pumpAndSettle();
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear']);

      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await _settle(tester);
      expect(native.calls, <String>['update', 'clear', 'update']);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  testWidgets('does not wait for the native view on iOS', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final _FakeNativeViews native = _FakeNativeViews(
      tester,
      reportsCompositing: false,
    );

    await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
    await _settle(tester);
    expect(native.calls, <String>['update']);
    // Nothing listens there either.
    expect(
      await native.sendFromView(
        native.created.single['id']! as int,
        'composited',
        true,
      ),
      isNull,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  group('backgroundColor', () {
    Widget padded({Color? backgroundColor}) => SecureRegion(
      backgroundColor: backgroundColor,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: _box(_red, width: 20, height: 20),
      ),
    );

    testWidgets('is painted behind the native view on iOS', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(_screen(padded(backgroundColor: _blue)));
      await _settle(tester);

      // The view is see-through there, so the color is ordinary content.
      final _Update update = native.updates.single;
      expect((update.width, update.height), (40, 40));
      expect(update.background, isNull);
      expect(update.pixelAt(2, 2), _transparent);
      expect(update.pixelAt(20, 20), _red);
      expect(await _paintedByFlutter(tester, 2, 2), _blue);
      expect(await _paintedByFlutter(tester, 20, 20), _blue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('leaves the region see-through on iOS when null', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(_screen(padded()));
      await _settle(tester);
      _hideApp(tester);
      addTearDown(() => _showApp(tester));
      await _settle(tester);

      expect(native.createdBackground, isNull);
      expect(native.updates.single.background, isNull);
      expect(native.clears.single, isNull);
      expect(await _paintedByFlutter(tester, 2, 2), _green);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('fills the native view on Android', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(_screen(padded(backgroundColor: _blue)));
      await _settle(tester);
      _hideApp(tester);
      addTearDown(() => _showApp(tester));
      await _settle(tester);

      // From the moment the view exists, with or without a copy to show.
      expect(native.createdBackground, 0xFF0000FF);
      expect(native.updates.single.background, 0xFF0000FF);
      expect(native.clears.single, 0xFF0000FF);
      expect(native.updates.single.pixelAt(2, 2), _transparent);
      expect(native.updates.single.pixelAt(20, 20), _red);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('defaults on Android to what is painted behind the region', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      // The green box of the fake screen.
      await tester.pumpWidget(_screen(padded()));
      await _settle(tester);
      expect(native.createdBackground, 0xFF00FF00);
      expect(native.updates.single.background, 0xFF00FF00);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('passes on a change of what is behind it on Android', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(
        _screen(ColoredBox(color: _red, child: padded())),
      );
      await _settle(tester);
      expect(native.updates.single.background, 0xFFFF0000);

      // The child is the same, and so is the view.
      await tester.pumpWidget(
        _screen(ColoredBox(color: _blue, child: padded())),
      );
      await _settle(tester);
      expect(native.created, hasLength(1));
      expect(native.updates, hasLength(2));
      expect(native.updates.last.background, 0xFF0000FF);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('looks up what is behind it for every copy on Android', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);
      final ValueNotifier<Color> shade = ValueNotifier<Color>(_red);
      addTearDown(shade.dispose);
      // The same widget every time, so nothing has the region build again
      // when the color around it changes.
      final Widget region = SecureRegion(
        child: ValueListenableBuilder<Color>(
          valueListenable: shade,
          builder: (BuildContext context, Color shade, Widget? child) =>
              _box(shade),
        ),
      );

      await tester.pumpWidget(_screen(ColoredBox(color: _blue, child: region)));
      await _settle(tester);
      expect(native.updates.single.background, 0xFF0000FF);

      // As when a new theme changes a card and the text on it.
      await tester.pumpWidget(_screen(ColoredBox(color: _red, child: region)));
      shade.value = _green;
      await _settle(tester);
      expect(native.updates, hasLength(2));
      expect(native.updates.last.pixelAt(5, 5), _green);
      expect(native.updates.last.background, 0xFFFF0000);
      debugDefaultTargetPlatformOverride = null;
    });

    for (final (String name, Widget Function(Widget child) behind)
        in <(String, Widget Function(Widget child))>[
          (
            'PhysicalModel',
            (Widget child) => PhysicalModel(color: _blue, child: child),
          ),
          (
            'PhysicalShape',
            (Widget child) => PhysicalShape(
              color: _blue,
              clipper: const ShapeBorderClipper(
                shape: RoundedRectangleBorder(),
              ),
              child: child,
            ),
          ),
          (
            'BoxDecoration',
            (Widget child) => DecoratedBox(
              decoration: const BoxDecoration(color: _blue),
              child: child,
            ),
          ),
          (
            'ShapeDecoration',
            (Widget child) => DecoratedBox(
              decoration: const ShapeDecoration(
                color: _blue,
                shape: RoundedRectangleBorder(),
              ),
              child: child,
            ),
          ),
        ]) {
      testWidgets('finds the color of a $name on Android', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final _FakeNativeViews native = _FakeNativeViews(tester);

        await tester.pumpWidget(_screen(behind(padded())));
        await _settle(tester);

        expect(native.updates.single.background, 0xFF0000FF);
        debugDefaultTargetPlatformOverride = null;
      });
    }

    testWidgets('looks past what does not paint a plain color on Android', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(
        _screen(
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: const BoxDecoration(color: _transparent),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(colors: <Color>[_red, _blue]),
              ),
              child: padded(),
            ),
          ),
        ),
      );
      await _settle(tester);

      expect(native.updates.single.background, 0xFF00FF00);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('blends see-through colors on Android', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);
      const Color veil = Color(0x80FFFFFF);
      const Color tint = Color(0x800000FF);

      await tester.pumpWidget(
        _screen(
          ColoredBox(
            color: tint,
            child: padded(backgroundColor: veil),
          ),
        ),
      );
      await _settle(tester);

      expect(
        native.updates.single.background,
        Color.alphaBlend(veil, Color.alphaBlend(tint, _green)).toARGB32(),
      );
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('falls back on Android to the brightness of the platform', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final _FakeNativeViews native = _FakeNativeViews(tester);
      Widget bare(Brightness brightness) => MediaQuery(
        data: MediaQueryData(platformBrightness: brightness),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Align(alignment: Alignment.topLeft, child: padded()),
        ),
      );

      await tester.pumpWidget(bare(Brightness.light));
      await _settle(tester);
      expect(native.updates.single.background, 0xFFFFFFFF);

      await tester.pumpWidget(bare(Brightness.dark));
      await _settle(tester);
      expect(native.updates.last.background, 0xFF000000);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('paints the child normally on $platform', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final _FakeNativeViews native = _FakeNativeViews(tester);

      await tester.pumpWidget(
        _screen(
          SecureRegion(
            backgroundColor: _blue,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: _box(_red, width: 20, height: 20),
            ),
          ),
        ),
      );
      await _settle(tester);

      expect(SecureRegion.isSupported, isFalse);
      expect(native.created, isEmpty);
      expect(await _paintedByFlutter(tester, 2, 2), _blue);
      expect(await _paintedByFlutter(tester, 20, 20), _red);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('is hidden by an obscured region around it on $platform', (
      WidgetTester tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      _FakeNativeViews(tester);

      await tester.pumpWidget(
        _screen(ObscuredRegion(child: SecureRegion(child: _speck()))),
      );
      await _settle(tester);
      final Color hidden = await _paintedByFlutter(tester, 30, 10);
      expect(hidden.r, lessThan(0.15));

      await tester.tap(find.byType(ObscuredRegion));
      await tester.pump();
      expect(await _paintedByFlutter(tester, 30, 10), _red);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
