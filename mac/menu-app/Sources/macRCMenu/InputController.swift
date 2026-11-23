import AppKit
import ApplicationServices

@MainActor final class InputController {
  private var scroll = ScrollAccumulator()
  var permitted: Bool { AXIsProcessTrusted() }
  func requirePermission() throws {
    guard permitted else {
      throw bridgeError("Enable macRC in System Settings → Privacy & Security → Accessibility")
    }
  }
  func requestPermission() {
    let options =
      [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
  }
  func handle(_ c: [String: Any]) throws {
    try requirePermission()
    switch c["type"] as? String {
    case "move":
      guard let dx = c["dx"] as? Double, let dy = c["dy"] as? Double, dx.isFinite, dy.isFinite,
        abs(dx) <= 2000, abs(dy) <= 2000
      else { throw bridgeError("Invalid movement") }
      let sensitivity = min(5, max(0.1, c["sensitivity"] as? Double ?? 1))
      let acceleration = min(2, max(0, c["acceleration"] as? Double ?? 0.15))
      let factor = sensitivity * (1 + acceleration * min(3, hypot(dx, dy) / 40))
      let p = CGEvent(source: nil)?.location ?? .zero
      let screens = NSScreen.screens.compactMap { screen -> CGRect? in
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        else { return nil }
        return CGDisplayBounds(id)
      }
      let bounds = screens.reduce(CGRect.null) { $0.union($1) }
      let q = CGPoint(
        x: min(bounds.maxX - 1, max(bounds.minX, p.x + dx * factor)),
        y: min(bounds.maxY - 1, max(bounds.minY, p.y + dy * factor)))
      CGEvent(
        mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?
        .post(tap: .cghidEventTap)
    case "click":
      let right = c["button"] as? String == "right"
      let p = CGEvent(source: nil)?.location ?? .zero
      CGEvent(
        mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown,
        mouseCursorPosition: p, mouseButton: right ? .right : .left)?.post(tap: .cghidEventTap)
      CGEvent(
        mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp,
        mouseCursorPosition: p, mouseButton: right ? .right : .left)?.post(tap: .cghidEventTap)
    case "scroll":
      let delta = scroll.consume(dx: c["dx"] as? Double ?? 0, dy: c["dy"] as? Double ?? 0)
      guard delta.x != 0 || delta.y != 0 else { return }
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -delta.y,
        wheel2: -delta.x, wheel3: 0)?.post(tap: .cghidEventTap)
    case "text": try text(c["text"] as? String ?? "")
    case "key": try key(c["key"] as? String ?? "", modifiers: c["modifiers"] as? [String] ?? [])
    default: throw bridgeError("Unknown input command")
    }
  }
  func text(_ value: String) throws {
    try requirePermission()
    guard value.utf8.count <= 4096 else { throw bridgeError("Text too long") }
    var chunk: [UniChar] = []
    func emit() {
      guard !chunk.isEmpty else { return }
      for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
        event?.flags = []
        chunk.withUnsafeBufferPointer {
          event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress!)
        }
        event?.post(tap: .cghidEventTap)
      }
      chunk.removeAll(keepingCapacity: true)
    }
    // Bound event payloads and never split a UTF-16 surrogate pair.
    for scalar in value.unicodeScalars {
      let units = Array(String(scalar).utf16)
      if chunk.count + units.count > 20 { emit() }
      chunk.append(contentsOf: units)
    }
    emit()
  }

  func key(_ name: String, modifiers: [String] = []) throws {
    try requirePermission()
    let codes: [String: CGKeyCode] = [
      "backspace": 51, "return": 36, "escape": 53, "c": 8, "v": 9, "w": 13, "q": 12, "space": 49,
    ]
    guard let code = codes[name] else { throw bridgeError("Unknown key") }
    var flags: CGEventFlags = []
    for m in modifiers {
      switch m {
      case "cmd": flags.insert(.maskCommand)
      case "ctrl": flags.insert(.maskControl)
      case "alt": flags.insert(.maskAlternate)
      case "shift": flags.insert(.maskShift)
      default: throw bridgeError("Unknown modifier")
      }
    }
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      e?.flags = flags
      e?.post(tap: .cghidEventTap)
    }
  }
}
