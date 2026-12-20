import 'dart:async';

import 'package:flutter/services.dart';

import 'kv.dart';

/// One game controller event (iOS only; the native side is `GamepadBridge.swift`).
class PadEvent {
  const PadEvent.button(this.name) : x = 0, y = 0, info = null;
  const PadEvent.stick(this.x, this.y) : name = null, info = null;
  const PadEvent.info(this.info) : name = null, x = 0, y = 0;

  /// Set for a controller-connected note listing the inputs it has.
  final String? info;

  /// Set for a button press: a, b, x, y, l, r, menu, up, down, left, right.
  final String? name;

  /// Stick position for a stick event, -1..1; y is positive when pushed up.
  final double x, y;

  bool get isStick => name == null && info == null;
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

/// Buttons the user picked in calibration (raw names as the controller reports them).
/// A single Joy-Con swaps its layout, so these are learned, not assumed. Several can be bound.
Set<String> _buttons(String key, List<String> fallback) {
  final v = KV.get<List>(key);
  return v == null ? fallback.toSet() : v.map((e) => '$e').toSet();
}

Set<String> get padForwardButtons => _buttons('padForwardList', ['a']);
Set<String> get padBackButtons => _buttons('padBackList', ['b']);
set padForwardButtons(Set<String> v) => KV.set('padForwardList', v.toList());
set padBackButtons(Set<String> v) => KV.set('padBackList', v.toList());

/// Turns a stick event by [r] clockwise quarter turns undone; buttons pass through.
PadEvent rotatePad(PadEvent e, int r) {
  if (!e.isStick || r == 0) return e;
  var x = e.x, y = e.y;
  for (var i = 0; i < r; i++) {
    // undo one clockwise quarter turn
    (x, y) = (-y, x);
  }
  return PadEvent.stick(x, y);
}

class Gamepad {
  static const _channel = EventChannel('mio/gamepad');

  /// Controller events as the controller reports them; silent without the native bridge.
  static Stream<PadEvent> get rawEvents => _channel.receiveBroadcastStream().map((e) {
        final m = Map<Object?, Object?>.from(e as Map);
        if (m['t'] == 'info') return PadEvent.info(m['text'] as String);
        if (m['t'] == 'stick') return PadEvent.stick((m['x'] as num).toDouble(), (m['y'] as num).toDouble());
        return PadEvent.button(m['name'] as String);
      }).handleError((_) {});

  /// Stick turned by the calibrated rotation, so "up" is up the way you hold it.
  static Stream<PadEvent> get events => rawEvents.map((e) => rotatePad(e, padRotation));
}
