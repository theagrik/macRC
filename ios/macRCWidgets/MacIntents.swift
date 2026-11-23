import AppIntents
import Foundation

@MainActor enum IntentConnection {
  static func command(_ c: [String: Any]) async throws {
    let client = MacClient()
    _ = try await client.request("command", method: "POST", body: c)
  }
  static func power(_ action: String) async throws {
    try await command(["type": "power", "action": action])
  }
  static func trigger(_ provider: String) async throws {
    let client = MacClient()
    try await client.startWindow(provider)
  }
}
struct LockMacIntent: AppIntent {
  static var title: LocalizedStringResource = "Lock Mac"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @MainActor func perform() async throws -> some IntentResult {
    try await IntentConnection.power("lock")
    return .result()
  }
}
struct UnlockMacIntent: AppIntent {
  static var title: LocalizedStringResource = "Unlock Mac"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @MainActor func perform() async throws -> some IntentResult {
    try await IntentConnection.power("unlock")
    return .result()
  }
}
struct SleepMacIntent: AppIntent {
  static var title: LocalizedStringResource = "Sleep Mac"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @MainActor func perform() async throws -> some IntentResult {
    try await IntentConnection.power("sleep")
    return .result()
  }
}
struct WakeMacIntent: AppIntent {
  static var title: LocalizedStringResource = "Wake Mac"
  @MainActor func perform() async throws -> some IntentResult {
    try await MacClient().wakeAndDisplay()
    return .result()
  }
}
struct SetMacVolumeIntent: AppIntent {
  static var title: LocalizedStringResource = "Set Mac Volume"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "Volume percent", inclusiveRange: (0, 100)) var percent: Int
  @MainActor func perform() async throws -> some IntentResult {
    try await IntentConnection.command(["type": "volume", "value": Double(percent) / 100])
    return .result()
  }
}
enum QuotaProvider: String, AppEnum {
  case codex, antigravity
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "AI Provider")
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .codex: "Codex", .antigravity: "Antigravity",
  ]
}
struct StartWindowIntent: AppIntent {
  static var title: LocalizedStringResource = "Start AI 5h Countdown"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "Provider") var provider: QuotaProvider
  init() {}
  init(provider: QuotaProvider) { self.provider = provider }
  @MainActor func perform() async throws -> some IntentResult {
    try await IntentConnection.trigger(provider.rawValue)
    return .result()
  }
}
struct MacShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: LockMacIntent(), phrases: ["Lock my Mac with \(.applicationName)"],
      shortTitle: "Lock Mac", systemImageName: "lock")
    AppShortcut(
      intent: UnlockMacIntent(), phrases: ["Unlock my Mac with \(.applicationName)"],
      shortTitle: "Unlock Mac", systemImageName: "lock.open")
    AppShortcut(
      intent: SleepMacIntent(), phrases: ["Sleep my Mac with \(.applicationName)"],
      shortTitle: "Sleep Mac", systemImageName: "moon")
    AppShortcut(
      intent: WakeMacIntent(), phrases: ["Wake my Mac with \(.applicationName)"],
      shortTitle: "Wake Mac", systemImageName: "sun.max")
    AppShortcut(
      intent: SetMacVolumeIntent(), phrases: ["Set my Mac volume with \(.applicationName)"],
      shortTitle: "Mac Volume", systemImageName: "speaker.wave.2")
    AppShortcut(
      intent: StartWindowIntent(), phrases: ["Start my AI countdown with \(.applicationName)"],
      shortTitle: "Start AI Window", systemImageName: "timer")
  }
}
