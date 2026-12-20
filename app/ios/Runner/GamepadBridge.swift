import Flutter
import GameController

/// Forwards game controller input (a single Joy-Con, Pro Controller, etc.) to Dart.
/// Events: {"t": "button", "name": "a"} on press, {"t": "stick", "x": Double, "y": Double} on change
/// (y is positive when pushed up).
final class GamepadBridge: NSObject, FlutterStreamHandler {
  private var sink: FlutterEventSink?

  static func register(with messenger: FlutterBinaryMessenger) -> GamepadBridge {
    let bridge = GamepadBridge()
    FlutterEventChannel(name: "mio/gamepad", binaryMessenger: messenger).setStreamHandler(bridge)
    return bridge
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    let nc = NotificationCenter.default
    nc.addObserver(self, selector: #selector(connected(_:)), name: .GCControllerDidConnect, object: nil)
    GCController.shouldMonitorBackgroundEvents = false
    for c in GCController.controllers() { attach(c) }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    NotificationCenter.default.removeObserver(self)
    sink = nil
    return nil
  }

  @objc private func connected(_ n: Notification) {
    if let c = n.object as? GCController { attach(c) }
  }

  private func send(_ m: [String: Any]) {
    DispatchQueue.main.async { self.sink?(m) }
  }

  private func attach(_ c: GCController) {
    func button(_ b: GCControllerButtonInput?, _ name: String) {
      b?.pressedChangedHandler = { [weak self] _, _, pressed in
        if pressed { self?.send(["t": "button", "name": name]) }
      }
    }
    if let g = c.extendedGamepad {
      button(g.buttonA, "a"); button(g.buttonB, "b"); button(g.buttonX, "x"); button(g.buttonY, "y")
      button(g.leftShoulder, "l"); button(g.rightShoulder, "r")
      button(g.buttonMenu, "menu")
      button(g.dpad.up, "up"); button(g.dpad.down, "down"); button(g.dpad.left, "left"); button(g.dpad.right, "right")
      var last: (Float, Float) = (0, 0)
      let report: () -> Void = { [weak self, weak g] in
        guard let g = g else { return }
        // A single Joy-Con reports its stick as the left stick; with two sticks, the larger push wins.
        let l = g.leftThumbstick, r = g.rightThumbstick
        let useL = abs(l.xAxis.value) + abs(l.yAxis.value) >= abs(r.xAxis.value) + abs(r.yAxis.value)
        let x = useL ? l.xAxis.value : r.xAxis.value, y = useL ? l.yAxis.value : r.yAxis.value
        if x == last.0 && y == last.1 { return }
        last = (x, y)
        self?.send(["t": "stick", "x": Double(x), "y": Double(y)])
      }
      g.leftThumbstick.valueChangedHandler = { _, _, _ in report() }
      g.rightThumbstick.valueChangedHandler = { _, _, _ in report() }
    } else if let g = c.microGamepad {
      button(g.buttonA, "a"); button(g.buttonX, "x"); button(g.buttonMenu, "menu")
      g.dpad.valueChangedHandler = { [weak self] _, x, y in
        self?.send(["t": "stick", "x": Double(x), "y": Double(y)])
      }
    }
  }
}
