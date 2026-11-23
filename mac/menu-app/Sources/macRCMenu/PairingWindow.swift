import AppKit
import SwiftUI

@MainActor final class PairingWindow {
  private var panels: [UUID: NSPanel] = [:]
  func request(name: String, code: String) async -> Bool {
    await withCheckedContinuation { continuation in
      let id = UUID()
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 420, height: 285), styleMask: [.titled],
        backing: .buffered, defer: false)
      panel.title = "macRC · Device authorization"
      panel.level = .floating
      panel.isReleasedWhenClosed = false
      var completed = false
      let finish: (Bool) -> Void = { [weak self, weak panel] approved in
        guard !completed else { return }
        completed = true
        panel?.close()
        self?.panels.removeValue(forKey: id)
        continuation.resume(returning: approved)
      }
      panel.contentView = NSHostingView(
        rootView: VStack(spacing: 18) {
          Image(systemName: "iphone.and.arrow.forward").font(.system(size: 35)).foregroundStyle(
            .blue)
          Text("Authorize ‘\(name)’ to control this Mac?").font(.headline).multilineTextAlignment(
            .center)
          Text(code).font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(
            .enabled)
          Text("Approve only if this code matches your phone.").foregroundStyle(.secondary)
          HStack {
            Button("Decline") { finish(false) }
            Button("Approve") { finish(true) }.buttonStyle(.borderedProminent)
          }
        }.padding(24).frame(width: 420, height: 285))
      panels[id] = panel
      panel.center()
      panel.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 115) { finish(false) }
    }
  }
}
