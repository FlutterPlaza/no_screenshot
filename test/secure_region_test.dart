import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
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
}

Color _rgba(Uint8List bytes, int i) =>
    Color.fromARGB(bytes[i + 3], bytes[i], bytes[i + 1], bytes[i + 2]);

/// Stands in for the native side: records platform view creation and what
/// each view is asked to show.
class _FakeNativeViews {
  _FakeNativeViews(this.tester, {this.answerCalls = true, this.failUpdates}) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      _handlePlatformViews,
    );
    addTearDown(() {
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

  /// What `update` calls fail with, while not null.
  PlatformException? failUpdates;

  /// What `clear` calls fail with, while not null.
  PlatformException? failClears;

  final List<Map<Object?, Object?>> created = <Map<Object?, Object?>>[];
  final List<_Update> updates = <_Update>[];

  /// The `background` argument of each `clear` call.
  final List<int?> clears = <int?>[];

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
      if (answerCalls) _listen(arguments['id']! as int);
    }
    return null;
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
          if (failClears != null) throw failClears!;
          clears.add(arguments['background'] as int?);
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

/// The color Flutter itself puts on screen at [x], [y] of the fake screen.
///
/// Platform views are not part of this image, just as they are not part of
/// Flutter's own surface.
Future<Color> _paintedByFlutter(WidgetTester tester, int x, int y) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_screenKey));
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final image = await boundary.toImage();
    try {
      return await image.toByteData();
    } finally {
      image.dispose();
    }
  }))!;
  return _rgba(bytes.buffer.asUint8List(), (y * 200 + x) * 4);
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

        // Nothing more can be done about the view; what must not happen is
        // that nobody hears of it.
        expect(tester.takeException(), isA<PlatformException>());
        expect(native.calls, <String>['update']);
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

      testWidgets('copies nothing while the app is hidden', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => _showApp(tester));
        final _FakeNativeViews native = _FakeNativeViews(tester);

        // Built and painted while the app is in the background.
        _hideApp(tester);
        await tester.pumpWidget(_screen(SecureRegion(child: _box(_red))));
        await _forceFrame(tester);
        await _settle(tester);
        expect(native.created, hasLength(1));
        expect(native.calls, isEmpty);

        await tester.pumpWidget(_screen(SecureRegion(child: _box(_blue))));
        await _forceFrame(tester);
        await _settle(tester);
        expect(native.calls, isEmpty);

        _showApp(tester);
        await _settle(tester);
        expect(native.calls, <String>['update']);
        expect(native.updates.single.pixelAt(20, 15), _blue);
        debugDefaultTargetPlatformOverride = null;
      });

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

      testWidgets('forgets the child while it is offstage', (
        WidgetTester tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        final _FakeNativeViews native = _FakeNativeViews(tester);
        Widget app({required bool offstage}) => _screen(
          Offstage(
            offstage: offstage,
            child: SecureRegion(child: _box(_red)),
          ),
        );

        await tester.pumpWidget(app(offstage: false));
        await _settle(tester);
        expect(native.calls, <String>['update']);

        await tester.pumpWidget(app(offstage: true));
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear']);

        // Nothing about the child changed, and yet it has to be copied again.
        await tester.pumpWidget(app(offstage: false));
        await _settle(tester);
        expect(native.calls, <String>['update', 'clear', 'update']);
        expect(native.updates.last.pixelAt(20, 15), _red);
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

        await tester.pumpWidget(
          _screen(
            SecureRegion(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: SecureRegion(
                  backgroundColor: _blue,
                  child: _box(_red, width: 20, height: 10),
                ),
              ),
            ),
          ),
        );
        await _settle(tester);

        // One native view, showing everything: a view of its own is something
        // the region around it could not have copied.
        expect(native.created, hasLength(1));
        final _Update update = native.updates.single;
        expect((update.width, update.height), (40, 30));
        expect(update.pixelAt(5, 5), _transparent);
        expect(update.pixelAt(20, 15), _red);
        expect(await _paintedByFlutter(tester, 20, 15), _green);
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
