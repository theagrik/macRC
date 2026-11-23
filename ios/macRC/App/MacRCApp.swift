import SwiftUI

@main struct MacRCApp: App {
  @StateObject private var client = MacClient()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if client.paired {
          TabView {
            DashboardView().tabItem { Label("Dashboard", systemImage: "macbook") }
            TrackpadView().tabItem { Label("Trackpad", systemImage: "hand.draw") }
            PairingView().tabItem { Label("Connection", systemImage: "network") }
          }
        } else {
          PairingView()
        }
      }.environmentObject(client).tint(Color.accentColor).onChange(of: phase) {
        value in
        if value == .active { client.resume() } else if value == .background { client.stop() }
      }.task { client.resume() }
    }
  }
}
