import 'package:flutter_test/flutter_test.dart';
import 'package:no_screenshot/obscured_region.dart';

// Nothing in this file starts a Flutter binding, and nothing must: these are
// the conditions of a unit test of an app's own logic, of code that runs
// before `runApp`, and of a background isolate.
void main() {
  test('a controller works where no app is running', () {
    final ObscuredRegionController controller = ObscuredRegionController(
      obscured: false,
    );
    addTearDown(controller.dispose);
    int notifications = 0;
    controller.addListener(() => notifications++);

    expect(controller.isObscured, isFalse);
    controller.obscure();
    expect(controller.isObscured, isTrue);
    controller.reveal();
    expect(controller.isObscured, isFalse);
    controller.toggle();
    expect(controller.isObscured, isTrue);
    controller.toggle();
    expect(controller.isObscured, isFalse);
    expect(notifications, 4);
  });
}
