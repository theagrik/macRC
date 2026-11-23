import CoreHaptics
import SwiftUI
import UIKit

final class TrackpadHaptics {
  private var engine: CHHapticEngine?
  init() {
    if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
      engine = try? CHHapticEngine()
      try? engine?.start()
    }
  }
  func tick(heavy: Bool = false) {
    guard let engine else {
      UIImpactFeedbackGenerator(style: heavy ? .medium : .light).impactOccurred()
      return
    }
    try? engine.start()
    let event = CHHapticEvent(
      eventType: .hapticTransient,
      parameters: [
        .init(parameterID: .hapticIntensity, value: heavy ? 0.7 : 0.25),
        .init(parameterID: .hapticSharpness, value: 0.6),
      ], relativeTime: 0)
    if let pattern = try? CHHapticPattern(events: [event], parameters: []),
      let player = try? engine.makePlayer(with: pattern)
    {
      try? player.start(atTime: 0)
    }
  }
}
final class TouchSurface: UIView {
  var send: ([String: Any]) -> Void = { _ in }
  var sensitivity = 1.0
  var acceleration = 0.15
  private let haptics = TrackpadHaptics()
  private var last: CGPoint?
  private var startTime = Date()
  private var maxTouches = 0
  private var distance: CGFloat = 0
  private var hold: DispatchWorkItem?
  private var held = false
  private var scrollDistance: CGFloat = 0
  override init(frame: CGRect) {
    super.init(frame: frame)
    isMultipleTouchEnabled = true
    backgroundColor = .clear
    accessibilityLabel =
      "Remote trackpad. One finger moves; two fingers scroll. Tap for left click; hold or two-finger tap for right click."
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  private func centroid(_ touches: Set<UITouch>) -> CGPoint {
    let p = touches.map { $0.location(in: self) }
    return CGPoint(
      x: p.map(\.x).reduce(0, +) / CGFloat(max(1, p.count)),
      y: p.map(\.y).reduce(0, +) / CGFloat(max(1, p.count)))
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    let all = (event?.allTouches ?? touches).filter {
      $0.view === self && $0.phase != .ended && $0.phase != .cancelled
    }
    if last == nil {
      startTime = Date()
      distance = 0
      scrollDistance = 0
      maxTouches = 0
      held = false
    }
    maxTouches = max(maxTouches, all.count)
    last = centroid(all)
    hold?.cancel()
    if all.count == 1 {
      let item = DispatchWorkItem { [weak self] in
        guard let self, self.distance < 7 else { return }
        self.held = true
        self.send(["type": "click", "button": "right"])
        self.haptics.tick(heavy: true)
      }
      hold = item
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: item)
    }
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    let all = (event?.allTouches ?? touches).filter {
      $0.view === self && $0.phase != .ended && $0.phase != .cancelled
    }
    guard !all.isEmpty else { return }
    let p = centroid(all)
    defer { last = p }
    guard let previous = last else { return }
    let dx = p.x - previous.x
    let dy = p.y - previous.y
    distance += hypot(dx, dy)
    if distance > 7 { hold?.cancel() }
    maxTouches = max(maxTouches, all.count)
    if all.count >= 2 {
      send(["type": "scroll", "dx": Double(dx), "dy": Double(dy)])
      scrollDistance += hypot(dx, dy)
      if scrollDistance >= 36 {
        haptics.tick()
        scrollDistance.formTruncatingRemainder(dividingBy: 36)
      }
    } else if !held {
      send([
        "type": "move", "dx": Double(dx), "dy": Double(dy), "sensitivity": sensitivity,
        "acceleration": acceleration,
      ])
    }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    hold?.cancel()
    let remaining = (event?.allTouches ?? []).filter {
      $0.view === self && $0.phase != .ended && $0.phase != .cancelled
    }
    if !remaining.isEmpty {
      last = centroid(remaining)
      return
    }
    if distance < 7, !held, Date().timeIntervalSince(startTime) < 0.55 {
      let right = maxTouches >= 2
      send(["type": "click", "button": right ? "right" : "left"])
      haptics.tick(heavy: right)
    }
    last = nil
    maxTouches = 0
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    hold?.cancel()
    last = nil
    held = false
    maxTouches = 0
  }
}
struct TrackpadSurface: UIViewRepresentable {
  let sensitivity: Double
  let acceleration: Double
  let send: ([String: Any]) -> Void
  func makeUIView(context: Context) -> TouchSurface { TouchSurface() }
  func updateUIView(_ view: TouchSurface, context: Context) {
    view.send = send
    view.sensitivity = sensitivity
    view.acceleration = acceleration
  }
}
final class ForwardingField: UIView, UIKeyInput {
  var forward: ([String: Any]) -> Void = { _ in }
  var hasText: Bool { true }
  override var canBecomeFirstResponder: Bool { true }
  var autocorrectionType: UITextAutocorrectionType = .no
  var autocapitalizationType: UITextAutocapitalizationType = .none
  var keyboardType: UIKeyboardType = .default
  func insertText(_ text: String) {
    if text == "\n" {
      forward(["type": "key", "key": "return"])
    } else {
      forward(["type": "text", "text": text])
    }
  }
  func deleteBackward() { forward(["type": "key", "key": "backspace"]) }
}
struct RemoteKeyboard: UIViewRepresentable {
  let active: Bool
  let send: ([String: Any]) -> Void
  func makeUIView(context: Context) -> ForwardingField {
    let view = ForwardingField()
    view.forward = send
    return view
  }
  func updateUIView(_ view: ForwardingField, context: Context) {
    view.forward = send
    DispatchQueue.main.async {
      if active {
        if !view.isFirstResponder { view.becomeFirstResponder() }
      } else {
        view.resignFirstResponder()
      }
    }
  }
}
struct TrackpadView: View {
  @EnvironmentObject var client: MacClient
  @AppStorage("trackpadSensitivity") private var sensitivity = 1.0
  @AppStorage("trackpadAcceleration") private var acceleration = 0.15
  @State private var keyboard = false
  var body: some View {
    NavigationStack {
      VStack(spacing: 14) {
        HStack {
          Text(client.online ? "Connected" : "Mac unreachable").foregroundStyle(
            client.online ? Color.accentColor : .orange)
          Spacer()
          Button {
            keyboard.toggle()
          } label: {
            Label("Keyboard", systemImage: keyboard ? "keyboard.chevron.compact.down" : "keyboard")
          }
        }
        ZStack {
          RoundedRectangle(cornerRadius: 28).fill(Color(uiColor: .secondarySystemBackground))
          VStack(spacing: 14) {
            Image(systemName: "hand.draw").font(.system(size: 48))
            Text("One finger to move\nTwo fingers to scroll").multilineTextAlignment(.center)
            Text("Tap to click · Hold for right click").font(.caption)
          }.foregroundStyle(.secondary).allowsHitTesting(false)
          TrackpadSurface(sensitivity: sensitivity, acceleration: acceleration) { c in
            if client.online { client.command(c) }
          }.clipShape(RoundedRectangle(cornerRadius: 28))
        }.frame(minHeight: 220)
        HStack {
          Button("Left click") { client.command(["type": "click", "button": "left"]) }
          Spacer()
          Button("Right click") { client.command(["type": "click", "button": "right"]) }
        }.buttonStyle(.bordered)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            shortcut("Esc", "escape", [])
            shortcut("⌘ C", "c")
            shortcut("⌘ V", "v")
            shortcut("⌘ W", "w")
            shortcut("⌘ Q", "q")
            shortcut("⌘ Space", "space")
          }
        }.buttonStyle(.bordered)
        HStack {
          Text("Sensitivity").font(.caption)
          Slider(value: $sensitivity, in: 0.1...5)
          Text(String(format: "%.1f×", sensitivity)).font(.caption).monospacedDigit()
        }
        HStack {
          Text("Acceleration").font(.caption)
          Slider(value: $acceleration, in: 0...2)
        }
        HStack {
          Button("Push clipboard") {
            if let text = UIPasteboard.general.string {
              Task { await client.action("clipboard", body: ["text": text]) }
            }
          }
          Spacer()
          Button("Pull clipboard") {
            Task {
              do {
                let (b, _) = try await client.request("clipboard")
                let obj = try JSONSerialization.jsonObject(with: b) as? [String: Any]
                UIPasteboard.general.string = obj?["text"] as? String
              } catch { client.error = error.localizedDescription }
            }
          }
        }.font(.caption)
        RemoteKeyboard(active: keyboard, send: { client.command($0) }).frame(width: 1, height: 1)
        if !client.error.isEmpty { Text(client.error).font(.caption).foregroundStyle(.orange) }
      }.padding().navigationTitle("Trackpad").onDisappear { keyboard = false }
    }
  }
  private func shortcut(_ title: String, _ key: String, _ modifiers: [String] = ["cmd"])
    -> some View
  { Button(title) { client.command(["type": "key", "key": key, "modifiers": modifiers]) } }
}
