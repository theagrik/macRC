import AppKit
import ServiceManagement
import SwiftUI

struct LoginSettings: View {
  @State private var status = SMAppService.mainApp.status
  @State private var error: String?

  var body: some View {
    Section("Startup") {
      Toggle("Launch macRC at login", isOn: Binding(
        get: { status == .enabled || status == .requiresApproval },
        set: setEnabled
      ))
      if status == .requiresApproval {
        Text("Allow macRC in System Settings to finish enabling launch at login.")
          .foregroundStyle(.secondary)
        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
      }
      if let error {
        Text(error).foregroundStyle(.secondary)
      }
    }
    .onAppear(perform: refresh)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      refresh()
    }
  }

  private func refresh() { status = SMAppService.mainApp.status }

  private func setEnabled(_ enabled: Bool) {
    error = nil
    do {
      if enabled { try SMAppService.mainApp.register() }
      else { try SMAppService.mainApp.unregister() }
    } catch {
      self.error = error.localizedDescription
    }
    refresh()
  }
}
