import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/core/gamepad.dart';

void main() {
  test('stick dead zone and direction', () {
    expect(stickDirection(0.2, 0.3), (0, 0));
    expect(stickDirection(0.9, 0.2), (1, 0));
    expect(stickDirection(-0.8, 0.1), (-1, 0));
    expect(stickDirection(0.1, -0.9), (0, -1));
  });
  rotationTests();
}

void rotationTests() {
  test('rotation maps held-upright stick and buttons', () {
    // Controller reports "right" when pushed toward the screen top: rotation 1.
    expect(stickQuarter(1, 0), 1);
    final up = rotatePad(const PadEvent.stick(1, 0), 1);
    expect(stickDirection(up.x, up.y), (0, 1));
    expect(rotatePad(const PadEvent.button('a'), 1).name, 'x');
    expect(rotatePad(const PadEvent.button('b'), 1).name, 'a');
  });
}
