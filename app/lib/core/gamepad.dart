import 'dart:async';

import 'package:flutter/services.dart';

import 'kv.dart';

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

/// Clockwise quarter turns (0..3) from the controller's own "up" to the way it is held.
/// Set by calibration in Settings: a single Joy-Con held upright reports its stick and
/// buttons turned.
int get padRotation => (KV.get<int>('padRotation') ?? 0) % 4;
set padRotation(int v) => KV.set('padRotation', v % 4);

/// Index (0 up, 1 right, 2 down, 3 left) of a stick push, or null inside the dead zone.
int? stickQuarter(double x, double y, {double threshold = 0.6}) => switch (stickDirection(x, y, threshold: threshold)) {
      (0, 1) => 0,
      (1, 0) => 1,
      (0, -1) => 2,
      (-1, 0) => 3,
      _ => null,
    };

/// Face buttons clockwise from the top of the diamond.
const _diamond = ['x', 'a', 'b', 'y'];

PadEvent rotatePad(PadEvent e, int r) {
  if (r == 0) return e;
  if (e.isStick) {
    var x = e.x, y = e.y;
    for (var i = 0; i < r; i++) {
      // undo one clockwise quarter turn
      (x, y) = (-y, x);
    }
    return PadEvent.stick(x, y);
  }
  final i = _diamond.indexOf(e.name!);
  return i < 0 ? e : PadEvent.button(_diamond[(i - r) % 4]);
}

class Gamepad {
  static const _channel = EventChannel('mio/gamepad');

  /// Controller events as the controller reports them; silent without the native bridge.
  static Stream<PadEvent> get rawEvents => _channel.receiveBroadcastStream().map((e) {
        final m = Map<Object?, Object?>.from(e as Map);
        if (m['t'] == 'stick') return PadEvent.stick((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
        return PadEvent.button(m['name'] as String);
      }).handleError((_) {});

  /// Events turned by the calibrated rotation, so "up" is up the way you hold it.
  static Stream<PadEvent> get events => rawEvents.map((e) => rotatePad(e, padRotation));
}
