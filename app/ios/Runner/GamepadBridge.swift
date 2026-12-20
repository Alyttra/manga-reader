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
    attached.removeAll()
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

  private static let aliases: [String: String] = [
    "Button A": "a", "Button B": "b", "Button X": "x", "Button Y": "y",
    "Left Shoulder": "l", "Right Shoulder": "r", "Button Menu": "menu",
  ]

  private var attached = Set<ObjectIdentifier>()

  /// Listens to every button and stick the controller reports, whichever profile it uses
  /// (a single Joy-Con may show up as a micro gamepad), so nothing is missed.
  private func attach(_ c: GCController) {
    guard attached.insert(ObjectIdentifier(c)).inserted else { return }
    let profile = c.physicalInputProfile
    let names = profile.buttons.keys.sorted() + profile.dpads.keys.sorted()
    send(["t": "info", "text": "\(c.vendorName ?? "Controller"): \(names.joined(separator: ", "))"])
    for (key, b) in profile.buttons {
      let name = GamepadBridge.aliases[key] ?? key.lowercased()
      b.pressedChangedHandler = { [weak self] _, _, pressed in
        if pressed { self?.send(["t": "button", "name": name]) }
      }
    }
    var last: (Float, Float) = (0, 0)
    let report: () -> Void = { [weak self] in
      // The stick with the biggest push wins (a Joy-Con has one; a Pro Controller has two).
      var best: (Float, Float) = (0, 0)
      for (_, d) in profile.dpads where abs(d.xAxis.value) + abs(d.yAxis.value) > abs(best.0) + abs(best.1) {
        best = (d.xAxis.value, d.yAxis.value)
      }
      if best == last { return }
      last = best
      self?.send(["t": "stick", "x": Double(best.0), "y": Double(best.1)])
    }
    for (_, d) in profile.dpads { d.valueChangedHandler = { _, _, _ in report() } }
  }
}
