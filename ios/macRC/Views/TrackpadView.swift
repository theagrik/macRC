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
  var enabled = true {
    didSet {
      if !enabled { cancelGesture() }
    }
  }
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
  private var didScroll = false
  private var momentum = ScrollMomentum()
  private var glideTask: Task<Void, Never>?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { cancelGesture() }
  }

  private func cancelGesture() {
    glideTask?.cancel()
    hold?.cancel()
    last = nil
    maxTouches = 0
    held = false
    didScroll = false
  }

  private func startGlide(_ initial: ScrollMomentum.Glide) {
    glideTask?.cancel()
    glideTask = Task { @MainActor [weak self] in
      var glide = initial
      var previous = ProcessInfo.processInfo.systemUptime
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        guard let self, self.enabled, self.window != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A suspended or blocked UI must not send a catch-up jump.
        guard now - previous < 0.08, let delta = glide.step(elapsed: now - previous) else { return }
        previous = now
        self.send(["type": "scroll", "dx": delta.x, "dy": delta.y])
      }
    }
  }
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
    guard enabled else { return }
    glideTask?.cancel()
    if let timestamp = event?.timestamp { momentum.reset(at: timestamp) }
    let all = (event?.allTouches ?? touches).filter {
      $0.view === self && $0.phase != .ended && $0.phase != .cancelled
    }
    if last == nil {
      startTime = Date()
      distance = 0
      scrollDistance = 0
      maxTouches = 0
      held = false
      didScroll = false
    }
    maxTouches = max(maxTouches, all.count)
    last = centroid(all)
    hold?.cancel()
    if all.count == 1 && !didScroll {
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
    guard enabled else { return }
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
      if let timestamp = event?.timestamp {
        momentum.record(dx: Double(dx), dy: Double(dy), at: timestamp)
      }
      didScroll = didScroll || distance >= 7
      send(["type": "scroll", "dx": Double(dx), "dy": Double(dy)])
      scrollDistance += hypot(dx, dy)
      if scrollDistance >= 36 {
        haptics.tick()
        scrollDistance.formTruncatingRemainder(dividingBy: 36)
      }
    } else if !held && !didScroll {
      send([
        "type": "move", "dx": Double(dx), "dy": Double(dy), "sensitivity": sensitivity,
        "acceleration": acceleration,
      ])
    }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    hold?.cancel()
    guard enabled else { return }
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
    } else if didScroll, let timestamp = event?.timestamp, let glide = momentum.glide(at: timestamp) {
      startGlide(glide)
    }
    last = nil
    maxTouches = 0
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    cancelGesture()
  }
}
struct TrackpadSurface: UIViewRepresentable {
  let enabled: Bool
  let sensitivity: Double
  let acceleration: Double
  let send: ([String: Any]) -> Void
  func makeUIView(context: Context) -> TouchSurface { TouchSurface() }
  func updateUIView(_ view: TouchSurface, context: Context) {
    view.enabled = enabled
    view.send = send
    view.sensitivity = sensitivity
    view.acceleration = acceleration
  }
  static func dismantleUIView(_ view: TouchSurface, coordinator: ()) { view.enabled = false }
}
final class ForwardingField: UIView, UIKeyInput {
  var forward: ([String: Any]) -> Void = { _ in }
  var keyboardRequested = false {
    didSet { updateResponder() }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateResponder()
  }

  private func updateResponder() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if self.keyboardRequested && self.window != nil {
        if !self.isFirstResponder { self.becomeFirstResponder() }
      } else if self.isFirstResponder {
        self.resignFirstResponder()
      }
    }
  }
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
    view.keyboardRequested = active
  }
  static func dismantleUIView(_ view: ForwardingField, coordinator: ()) {
    view.keyboardRequested = false
  }
}
struct TrackpadView: View {
  @EnvironmentObject var client: MacClient
  @AppStorage("trackpadSensitivity") private var sensitivity = 1.0
  @AppStorage("trackpadAcceleration") private var acceleration = 0.15
  @State private var keyboard = false
  @State private var visible = false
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
            Label(keyboard ? "Hide keyboard" : "Keyboard", systemImage: keyboard ? "keyboard.chevron.compact.down" : "keyboard")
          }.accessibilityIdentifier("trackpad.keyboard")
        }
        ZStack {
          RoundedRectangle(cornerRadius: 28).fill(Color(uiColor: .secondarySystemBackground))
          if !keyboard {
            VStack(spacing: 14) {
              Image(systemName: "hand.draw").font(.system(size: 48))
              Text("One finger to move\nTwo fingers to scroll").multilineTextAlignment(.center)
              Text("Tap to click · Hold for right click").font(.caption)
            }.foregroundStyle(.secondary).allowsHitTesting(false)
          }
          TrackpadSurface(enabled: visible && client.online, sensitivity: sensitivity, acceleration: acceleration) { c in
            if client.online { client.command(c) }
          }.clipShape(RoundedRectangle(cornerRadius: 28))
        }.frame(minHeight: keyboard ? 64 : 220)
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
        if !keyboard {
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
        }
        RemoteKeyboard(active: keyboard, send: { client.command($0) }).frame(width: 1, height: 1)
        if !client.error.isEmpty { Text(client.error).font(.caption).foregroundStyle(.orange) }
      }.padding().navigationTitle("Trackpad")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onDisappear { visible = false; keyboard = false }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
          keyboard = false
        }
    }
  }
  private func shortcut(_ title: String, _ key: String, _ modifiers: [String] = ["cmd"])
    -> some View
  { Button(title) { client.command(["type": "key", "key": key, "modifiers": modifiers]) } }
}
