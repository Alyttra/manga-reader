import 'dart:async';

import 'package:flutter/services.dart';

/// One game controller event (iOS only; the native side is `GamepadBridge.swift`).
class PadEvent {
  const PadEvent.button(this.name) : x = 0, y = 0;
  const PadEvent.stick(this.x, this.y) : name = null;

  /// Set for a button press: a, b, x, y, l, r, menu, up, down, left, right.
  final String? name;

  /// Stick position for a stick event, -1..1; y is positive when pushed up.
  final double x, y;

  bool get isStick => name == null;
}

/// Turns a stick position into a direction, with a dead zone so a resting stick does nothing.
/// Returns (dx, dy) in {-1, 0, 1}, picking the stronger axis.
(int, int) stickDirection(double x, double y, {double threshold = 0.6}) {
  if (x.abs() < threshold && y.abs() < threshold) return (0, 0);
  return x.abs() >= y.abs() ? (x > 0 ? 1 : -1, 0) : (0, y > 0 ? 1 : -1);
}

class Gamepad {
  static const _channel = EventChannel('mio/gamepad');

  /// Controller events; silent on platforms without the native bridge.
  static Stream<PadEvent> get events => _channel.receiveBroadcastStream().map((e) {
        final m = Map<Object?, Object?>.from(e as Map);
        if (m['t'] == 'stick') return PadEvent.stick((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
        return PadEvent.button(m['name'] as String);
      }).handleError((_) {});
}
