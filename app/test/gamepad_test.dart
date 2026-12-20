import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/core/gamepad.dart';

void main() {
  test('stick dead zone and direction', () {
    expect(stickDirection(0.2, 0.3), (0, 0));
    expect(stickDirection(0.9, 0.2), (1, 0));
    expect(stickDirection(-0.8, 0.1), (-1, 0));
    expect(stickDirection(0.1, -0.9), (0, -1));
  });
}
