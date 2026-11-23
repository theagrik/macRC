import SwiftUI
import WidgetKit

struct MacEntry: TimelineEntry {
  let date: Date
  let state: MacState?
  let reachable: Bool
  let observed: Date?
}
struct MacProvider: TimelineProvider {
  func placeholder(in context: Context) -> MacEntry {
    MacEntry(date: .now, state: nil, reachable: false, observed: nil)
  }
  func getSnapshot(in context: Context, completion: @escaping (MacEntry) -> Void) {
    completion(cached())
  }
  private func cached() -> MacEntry {
    let defaults = ConnectionConfig.defaults
    let state = defaults.data(forKey: "widgetState").flatMap {
      try? macDecoder().decode(MacState.self, from: $0)
    }
    let observed = defaults.object(forKey: "widgetUpdatedAt") as? Date
    return MacEntry(
      date: .now, state: state,
      reachable: observed.map { Date().timeIntervalSince($0) < 60 } ?? false, observed: observed)
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<MacEntry>) -> Void) {
    Task { @MainActor in
      let client = MacClient()
      do {
        let (data, _) = try await client.request("state")
        let state = try macDecoder().decode(MacState.self, from: data)
        ConnectionConfig.defaults.set(data, forKey: "widgetState")
        ConnectionConfig.defaults.set(Date(), forKey: "widgetUpdatedAt")
        completion(
          Timeline(
            entries: [MacEntry(date: .now, state: state, reachable: true, observed: .now)],
            policy: .after(.now.addingTimeInterval(900))))
      } catch {
        let c = cached()
        completion(
          Timeline(
            entries: [MacEntry(date: .now, state: c.state, reachable: false, observed: c.observed)],
            policy: .after(.now.addingTimeInterval(900))))
      }
    }
  }
}
struct MacWidgetView: View {
  let entry: MacEntry
  @Environment(\.widgetFamily) private var family
  private var status: String {
    if !entry.reachable { return "Sleeping / Unreachable" }
    switch entry.state?.hardware.status {
    case "ready": return "Unlocked"
    case "locked": return "Locked"
    case "display_asleep": return "Display Asleep"
    default: return "Unknown"
    }
  }
  var body: some View {
    Group {
      if family == .accessoryCircular {
        Gauge(value: entry.state?.system.battery_percent ?? 0, in: 0...100) {
          Image(
            systemName: entry.reachable
              ? (entry.state?.hardware.status == "locked" ? "lock" : "macbook") : "moon")
        } currentValueLabel: {
          Text(entry.state?.system.battery_percent.map { "\(Int($0))" } ?? "—")
        }.gaugeStyle(.accessoryCircular)
      } else if family == .accessoryRectangular {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 4) {
            Text(status).lineLimit(1).minimumScaleFactor(0.65)
            Spacer(minLength: 0)
            Text(entry.state?.system.battery_percent.map { "\(Int($0))%" } ?? "—")
              .font(.caption2).fixedSize()
          }.font(.caption)
          HStack {
            ring("Codex", "codex")
            ring("AGY", "antigravity")
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Label(entry.state?.system.network?.hostname ?? "My Mac", systemImage: "macbook").font(
              .headline
            ).lineLimit(1)
            Spacer()
            Text(entry.state?.system.battery_percent.map { "\(Int($0))%" } ?? "—").font(.caption)
          }
          Text(status).font(.caption).foregroundStyle(entry.reachable ? Color.accentColor : .orange)
          if let observed = entry.observed {
            (Text(entry.reachable ? "Updated " : "Last seen ") + Text(observed, style: .relative))
              .font(.caption2).foregroundStyle(.secondary)
          }
          HStack {
            ring("Codex", "codex")
            Spacer()
            ring("Antigravity", "antigravity")
          }
          if family == .systemMedium {
            HStack {
              Button(intent: LockMacIntent()) { Image(systemName: "lock") }.accessibilityLabel("Lock Mac")
              Button(intent: SleepMacIntent()) { Image(systemName: "moon") }.accessibilityLabel("Sleep Mac")
              Button(intent: StartWindowIntent(provider: .codex)) { Text("Codex 5h") }
                .accessibilityLabel("Start Codex five-hour countdown")
              Button(intent: StartWindowIntent(provider: .antigravity)) { Text("AGY 5h") }
                .accessibilityLabel("Start Antigravity five-hour countdown")
            }.buttonStyle(.bordered).font(.caption)
          }
        }
      }
    }.containerBackground(.fill.tertiary, for: .widget)
  }
  private func ring(_ title: String, _ provider: String) -> some View {
    let value = entry.state?.quotas.first { $0.provider == provider }?.five_hour?.remaining_percent
    return VStack(spacing: 3) {
      ZStack {
        Circle().stroke(.secondary.opacity(0.2), lineWidth: 4)
        Circle().trim(from: 0, to: min(1, max(0, (value ?? 0) / 100)))
          .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
          .rotationEffect(.degrees(-90))
        Text(value.map { "\(Int($0))" } ?? "—").font(.caption.bold())
      }.frame(width: 36, height: 36)
      Text(provider == "antigravity" && family == .systemSmall ? "AGY" : title)
        .font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
    }.frame(maxWidth: .infinity)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(title)
      .accessibilityValue(value.map { "\(Int($0)) percent remaining" } ?? "Unavailable")
  }
}
struct MacStatusWidget: Widget {
  let kind = "macRCStatus"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: MacProvider()) { MacWidgetView(entry: $0) }
      .configurationDisplayName("Mac & AI Quotas").description(
        "Mac status, battery, and AI quota windows."
      ).supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
  }
}

struct MacActionButtons: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    Group {
      if family == .systemSmall {
        VStack(spacing: 12) {
          Text("macRC Actions").font(.headline)
          HStack {
            lock
            sleep
          }
          HStack {
            codex
            antigravity
          }
        }
      } else {
        Grid(horizontalSpacing: 12, verticalSpacing: 6) {
          GridRow { lock; sleep }
          GridRow { codex; antigravity }
        }.buttonStyle(.plain).font(.caption2)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.buttonStyle(.bordered).containerBackground(.fill.tertiary, for: .widget)
  }
  private var lock: some View {
    Button(intent: LockMacIntent()) { Image(systemName: "lock") }.accessibilityLabel("Lock Mac")
  }
  private var sleep: some View {
    Button(intent: SleepMacIntent()) { Image(systemName: "moon") }.accessibilityLabel("Sleep Mac")
  }
  private var codex: some View {
    Button(intent: StartWindowIntent(provider: .codex)) {
      Text("C5h").font(.caption2)
    }.accessibilityLabel("Start Codex five-hour countdown")
  }
  private var antigravity: some View {
    Button(intent: StartWindowIntent(provider: .antigravity)) {
      Text("A5h").font(.caption2)
    }.accessibilityLabel("Start Antigravity five-hour countdown")
  }
}
struct MacActionsWidget: Widget {
  let kind = "macRCActions"
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: MacProvider()) { _ in MacActionButtons() }
      .configurationDisplayName("Mac Actions").description(
        "Lock, sleep and start AI countdowns from the Home or Lock Screen."
      ).supportedFamilies([.systemSmall, .accessoryRectangular])
  }
}
@main struct MacRCWidgetBundle: WidgetBundle {
  var body: some Widget {
    MacStatusWidget()
    MacActionsWidget()
  }
}
