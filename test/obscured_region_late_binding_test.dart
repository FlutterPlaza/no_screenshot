import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_screenshot/obscured_region.dart';

// The one test of this file needs to be the first thing that starts a Flutter
// binding in its process, so it has a file to itself.
void main() {
  test('a controller made before the app starts watches it once in use', () {
    // In `main`, say, before `runApp`: there is no app to watch yet.
    final ObscuredRegionController controller = ObscuredRegionController(
      obscured: false,
    );
    addTearDown(controller.dispose);

    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    addTearDown(
      () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    // What a region does with the controller it is given.
    controller.addListener(() {});

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(controller.isObscured, isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(controller.isObscured, isTrue);
  });
}
