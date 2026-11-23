import SwiftUI
import UIKit

struct DashboardView: View {
  @EnvironmentObject var client: MacClient
  @State private var processes = false
  @State private var powerAction: String?
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          HStack {
            VStack(alignment: .leading, spacing: 5) {
              Text(client.state?.system.network?.hostname ?? "My Mac").font(.largeTitle.bold())
              Label(status, systemImage: client.online ? "circle.fill" : "moon.zzz.fill").font(
                .subheadline
              ).foregroundStyle(client.online ? Color.accentColor : .orange)
            }
            Spacer()
            Text("macRC").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
          }
          if !client.online {
            Button {
              client.wake()
            } label: {
              Label("Wake on LAN", systemImage: "power").font(.title3.bold()).frame(
                maxWidth: .infinity
              ).padding()
            }.buttonStyle(.borderedProminent)
          }
          if !client.error.isEmpty {
            Text(client.error).font(.caption).foregroundStyle(.orange).frame(
              maxWidth: .infinity, alignment: .leading)
          }
          Button {
            processes = true
          } label: {
            loadCard
          }.buttonStyle(.plain).accessibilityIdentifier("dashboard.processes")
          panel("POWER", icon: "power") {
            HStack {
              powerButton("Lock", "lock", "lock")
              powerButton("Unlock", "lock.open", "unlock")
              powerButton("Sleep", "moon", "sleep")
              Button {
                client.wake()
              } label: {
                Label("Wake", systemImage: "sun.max").labelStyle(.iconOnly).frame(
                  maxWidth: .infinity)
              }.accessibilityLabel("Wake Mac")
            }
            HStack {
              powerButton("Restart", "arrow.clockwise", "reboot")
              powerButton("Shut Down", "power", "shutdown")
            }
          }
          panel("NOW PLAYING", icon: "music.note") {
            HStack {
              Image(systemName: "waveform").font(.largeTitle).foregroundStyle(Color.accentColor)
              VStack(alignment: .leading) {
                Text(
                  client.state?.hardware.media?.title?.isEmpty == false
                    ? client.state!.hardware.media!.title! : "No active media"
                ).font(.headline)
                Text(client.state?.hardware.media?.artist ?? "").font(.caption).foregroundStyle(
                  .secondary)
              }
              Spacer()
            }
            HStack(spacing: 38) {
              mediaButton("backward.end.fill", "previous")
              mediaButton(
                client.state?.hardware.media?.playing == true ? "pause.fill" : "play.fill",
                "play_pause")
              mediaButton("forward.end.fill", "next")
            }.frame(maxWidth: .infinity)
          }
          panel("AUDIO & DISPLAY", icon: "slider.horizontal.3") {
            HStack {
              RemoteLevel(
                title: "Volume", icon: "speaker.wave.2", value: client.state?.hardware.volume,
                enabled: client.online
              ) { value, throttled in
                client.command(["type": "volume", "value": value], throttle: throttled)
              }
              Button {
                client.command([
                  "type": "mute", "enabled": !(client.state?.hardware.muted ?? false),
                ])
              } label: {
                Image(
                  systemName: client.state?.hardware.muted == true ? "speaker.slash" : "speaker")
              }.disabled(!client.online || client.state?.hardware.muted == nil)
            }
            RemoteLevel(
              title: "Brightness", icon: "sun.max", value: client.state?.hardware.brightness,
              enabled: client.online
            ) { value, throttled in
              client.command(["type": "brightness", "value": value], throttle: throttled)
            }
            devicePicker(
              "Output", devices: client.state?.hardware.output_devices ?? [],
              selected: client.state?.hardware.output_device ?? "", direction: "output")
            devicePicker(
              "Microphone", devices: client.state?.hardware.input_devices ?? [],
              selected: client.state?.hardware.input_device ?? "", direction: "input")
          }
          HStack {
            Text("AI QUOTA CENTER").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            Button("Refresh") { Task { await client.action("quotas/refresh") } }
          }
          ForEach(client.state?.quotas ?? []) { q in QuotaCard(quota: q) }
          Button("Enable quota reset notifications") { client.enableNotifications() }.font(.caption)
        }.padding(20)
      }.background(Color(uiColor: .systemGroupedBackground)).navigationBarHidden(true).fullScreenCover(
        isPresented: $processes
      ) { ProcessManagerView() }.confirmationDialog(
        "\(powerAction?.capitalized ?? "Power") this Mac?",
        isPresented: Binding(get: { powerAction != nil }, set: { if !$0 { powerAction = nil } })
      ) {
        if let action = powerAction {
          Button(
            action.capitalized,
            role: action == "reboot" || action == "shutdown" ? .destructive : nil
          ) {
            client.command(["type": "power", "action": action])
            powerAction = nil
          }
        }
      }
    }
  }
  private var status: String {
    guard client.online else { return "Sleeping / Unreachable" }
    switch client.state?.hardware.status {
    case "ready": return "Ready (Unlocked)"
    case "locked": return "Locked"
    case "display_asleep": return "Display Asleep"
    default: return "Bridge unavailable"
    }
  }
  private var loadCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("SYSTEM LOAD", systemImage: "chart.bar.xaxis").font(.caption.weight(.semibold))
        Spacer()
        Image(systemName: "chevron.right")
      }.foregroundStyle(.secondary)
      HStack {
        metric("CPU", client.state?.system.cpu_percent.map { String(format: "%.0f%%", $0) } ?? "—")
        Spacer()
        metric(
          "MEMORY",
          client.state?.system.memory_used_gb.map {
            String(format: "%.1f / %.0f GB", $0, client.state?.system.memory_total_gb ?? 0)
          } ?? "—")
        Spacer()
        metric(
          "BATTERY",
          client.state?.system.battery_percent.map { String(format: "%.0f%%", $0) } ?? "—")
      }
      Text(
        "\(client.state?.system.charging ?? "") · Thermal: \(client.state?.system.thermal ?? "unknown")"
      ).font(.caption).foregroundStyle(.secondary)
      if let temperature = client.state?.system.soc_temperature_celsius {
        Text(String(format: "SoC average: %.1f °C", temperature))
          .font(.caption).foregroundStyle(.secondary)
      }
      Text("TOP CPU").font(.caption2).foregroundStyle(.secondary)
      ForEach(client.state?.system.top_processes ?? []) { p in
        HStack {
          Text(p.name.components(separatedBy: "/").last ?? p.name).lineLimit(1)
          Spacer()
          Text(String(format: "%.1f%% · %.0f MB", p.cpu_percent, p.memory_mb)).monospacedDigit()
            .foregroundStyle(.secondary)
        }.font(.caption)
      }
      Text("TOP MEMORY").font(.caption2).foregroundStyle(.secondary)
      ForEach(client.state?.system.top_memory_processes ?? []) { p in
        HStack {
          Text(p.name.components(separatedBy: "/").last ?? p.name).lineLimit(1)
          Spacer()
          Text(String(format: "%.0f MB", p.memory_mb)).monospacedDigit().foregroundStyle(.secondary)
        }.font(.caption)
      }
    }.padding(18).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
  }
  private func metric(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(name).font(.caption2).foregroundStyle(.secondary)
      Text(value).font(.headline).monospacedDigit()
    }
  }
  private func panel<Content: View>(
    _ title: String, icon: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      content()
    }.padding(18).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
  }
  private func powerButton(_ title: String, _ icon: String, _ action: String) -> some View {
    Button {
      powerAction = action
    } label: {
      VStack(spacing: 7) {
        Image(systemName: icon).font(.title3)
        Text(title).font(.caption2)
      }.frame(maxWidth: .infinity).padding(.vertical, 6)
    }.disabled(
      !client.online || (action == "unlock" && client.state?.hardware.unlock_available != true))
  }
  private func mediaButton(_ icon: String, _ action: String) -> some View {
    Button {
      client.command(["type": "media", "action": action])
    } label: {
      Image(systemName: icon).font(.title2).padding(6)
    }.disabled(!client.online)
  }
  private func devicePicker(
    _ title: String, devices: [AudioDevice], selected: String, direction: String
  ) -> some View {
    Picker(
      title,
      selection: Binding(
        get: { selected },
        set: { client.command(["type": "audio_device", "direction": direction, "device": $0]) })
    ) {
      if devices.isEmpty { Text("Unavailable").tag("") }
      ForEach(devices) { d in Text(d.name).tag(d.id) }
    }.disabled(!client.online)
  }
}
struct QuotaCard: View {
  @EnvironmentObject var client: MacClient
  let quota: Quota
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(quota.provider == "codex" ? "Codex" : "Antigravity").font(.title3.bold())
        Spacer()
        Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
      }
      if let groups = quota.groups, !groups.isEmpty {
        ForEach(groups) { group in
          Text(group.name).font(.headline)
          window("5-hour limit", group.five_hour)
          window("Weekly limit", group.weekly)
        }
      } else {
        window("5-hour limit", quota.five_hour)
        window("Weekly limit", quota.weekly)
      }
      if let expiry = quota.expires_at {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          HStack {
            Text(quota.estimated ? "Estimated countdown" : "Window reset")
            Spacer()
            if expiry > Date() {
              Text(expiry, style: .timer).monospacedDigit()
            } else {
              Text("Refresh quotas")
            }
          }.font(.caption).foregroundStyle(Color.accentColor)
        }
      }
      if let error = quota.error { Text(error).font(.caption).foregroundStyle(.orange) }
      if let failure = quota.trigger_error { Text(failure).font(.caption).foregroundStyle(.orange) }
      Text(quota.source).font(.caption2).foregroundStyle(.secondary)
      if quota.updated_at.timeIntervalSince1970 > 0 {
        Text("Observed \(quota.updated_at.formatted(date: .abbreviated, time: .shortened))").font(
          .caption2
        ).foregroundStyle(.secondary)
      }
      Button(quota.triggering == true ? "Starting…" : "Start 5h Window", systemImage: "timer") {
        Task { await client.action("quotas/\(quota.provider)/start") }
      }.buttonStyle(.bordered).disabled(!client.online || quota.triggering == true)
        .accessibilityIdentifier("quota.start.\(quota.provider)")
    }.padding(18).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
  }
  private func window(_ title: String, _ w: QuotaWindow?) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title)
        Spacer()
        Text(w.map { String(format: "%.0f%% remaining", $0.remaining_percent) } ?? "Unavailable")
      }.font(.caption)
      if let w {
        ProgressView(value: w.remaining_percent, total: 100).tint(Color.accentColor)
        if let reset = w.resets_at {
          Text("Renews \(w.reset_estimated == true ? "about " : "")\(reset.formatted(date: .abbreviated, time: .shortened))").font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

struct RemoteLevel: View {
  let title: String
  let icon: String
  let value: Double?
  let enabled: Bool
  let changed: (Double, Bool) -> Void
  @State private var draft = 0.0
  @State private var editing = false
  var body: some View {
    HStack {
      Image(systemName: icon)
      Slider(
        value: Binding(
          get: { draft },
          set: {
            draft = $0
            changed($0, true)
          }), in: 0...1,
        onEditingChanged: { active in
          editing = active
          if !active { changed(draft, false) }
        }
      ).accessibilityLabel(title).disabled(!enabled || value == nil)
        .onAppear { draft = value ?? 0 }
        .onChange(of: value) { newValue in if !editing { draft = newValue ?? 0 } }
    }
  }
}
