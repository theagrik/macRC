import AppKit
import Darwin
import SwiftUI
import OSLog

private let hostLog = Logger(subsystem: "com.macrc.host", category: "lifecycle")

@MainActor final class HostModel: ObservableObject {
  static let shared = HostModel()
  @Published var info: [String: Any] = [:]
  @Published var keys: [[String: Any]] = []
  @Published var message = "Starting host…"
  @Published var newToken = ""
  @Published var running = false
  let input = InputController()
  let audio = AudioDisplay()
  let media = MediaController()
  private let socTemperature = SoCTemperature()
  let pairing = PairingWindow()
  lazy var power = PowerLock(input: input)
  private var bridge: IPCServer?
  private var daemon: Process?
  private var bonjour: NetService?
  private var restartTask: Task<Void, Never>?
  private var restartCount = 0
  private var daemonStartedAt = ContinuousClock.now
  let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/macRC")
  var adminPath: String { directory.appendingPathComponent("admin.sock").path }
  func start() {
    guard daemon == nil, restartTask == nil else { return }
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let socketPath = ProcessInfo.processInfo.environment["MACRC_SOCKET"] ?? "/tmp/macrc.sock"
      let server = IPCServer(path: socketPath)
      try server.start { [weak self] body, reply in
        Task { @MainActor in
          guard let self else {
            reply(["ok": false, "error": "Host stopped"])
            return
          }
          do {
            let data = try await self.handle(body)
            reply(["ok": true, "data": data])
          } catch { reply(["ok": false, "error": error.localizedDescription]) }
        }
      }
      bridge = server
      let p = Process()
      let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/macrcd")
      let development = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("macrcd")
      let executable =
        FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled : development
      guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        throw bridgeError("Build the app with make -C mac; embedded daemon is missing")
      }
      p.executableURL = executable
      let port = UserDefaults.standard.integer(forKey: "port")
      p.arguments = [
        "--data-dir", directory.path, "--socket", socketPath, "--port",
        String(port == 0 ? 8443 : port), "--parent-pid",
        String(ProcessInfo.processInfo.processIdentifier),
      ]
      let quotaFolder = UserDefaults.standard.string(forKey: "agyWorkdir") ?? ""
      if !quotaFolder.isEmpty { p.arguments?.append(contentsOf: ["--agy-workdir", quotaFolder]) }
      var env = ProcessInfo.processInfo.environment
      env["PATH"] =
        FileManager.default.homeDirectoryForCurrentUser.path
        + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
      p.environment = env
      let logURL = directory.appendingPathComponent("daemon.log")
      if !FileManager.default.fileExists(atPath: logURL.path) {
        FileManager.default.createFile(
          atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
      }
      let log = try FileHandle(forWritingTo: logURL)
      try log.seekToEnd()
      p.standardOutput = log
      p.standardError = log
      p.terminationHandler = { [weak self] process in
        Task { @MainActor in
          guard let self, self.daemon === process else { return }
          let reason = process.terminationReason == .uncaughtSignal ? "signal" : "exit"
          let status = process.terminationStatus
          hostLog.error("Daemon ended with \(reason, privacy: .public) \(status)")
          self.daemon = nil
          self.stopServices()
          self.message = "Daemon stopped (\(reason) \(status)). See daemon.log."
          self.scheduleRestart()
        }
      }
      try p.run()
      daemon = p
      daemonStartedAt = .now
      hostLog.notice("Daemon started with PID \(p.processIdentifier)")
      running = true
      let service = NetService(
        domain: "local.", type: "_macrc._tcp.", name: Host.current().localizedName ?? "Mac",
        port: Int32(port == 0 ? 8443 : port))
      service.publish()
      bonjour = service
      Task {
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard daemon === p else { return }
        await refresh()
      }
    } catch {
      message = error.localizedDescription
      bridge?.stop()
      bridge = nil
    }
  }
  private func scheduleRestart() {
    if daemonStartedAt.duration(to: .now) >= .seconds(60) { restartCount = 0 }
    guard restartCount < 3 else { return }
    restartCount += 1
    let delay = 1 << (restartCount - 1)
    restartTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self else { return }
      self.restartTask = nil
      self.start()
    }
  }

  private func stopServices() {
    bonjour?.stop()
    bonjour = nil
    bridge?.stop()
    bridge = nil
    running = false
  }

  func stop() {
    restartTask?.cancel()
    restartTask = nil
    restartCount = 0
    let process = daemon
    daemon = nil
    if let process, process.isRunning {
      process.terminate()
      process.waitUntilExit()
    }
    stopServices()
  }
  func admin(_ body: [String: Any]) async throws -> [String: Any] {
    let path = adminPath
    return try await Task.detached { try UnixJSON.connect(path, body: body) }.value
  }
  func refresh() async {
    do {
      info = try await admin(["type": "info"])
      keys = try await admin(["type": "keys.list"])["keys"] as? [[String: Any]] ?? []
      message = "Available on your local network"
    } catch { message = error.localizedDescription }
  }
  func issue(_ label: String) async {
    newToken = ""
    do {
      newToken = try await admin(["type": "keys.create", "label": label])["token"] as? String ?? ""
      await refresh()
    } catch { message = error.localizedDescription }
  }
  func revoke(_ id: String) async {
    do {
      _ = try await admin(["type": "keys.revoke", "id": id])
      await refresh()
    } catch { message = error.localizedDescription }
  }
  func handle(_ c: [String: Any]) async throws -> [String: Any] {
    switch c["type"] as? String {
    case "pair":
      return [
        "approved": await pairing.request(
          name: c["name"] as? String ?? "Unknown device", code: c["code"] as? String ?? "------")
      ]
    case "state":
      var state = await audio.state()
      state["status"] = power.status
      state["media"] = media.state()
      state["accessibility"] = input.permitted
      state["unlock_available"] = power.unlockAvailable
      let levels = ["nominal", "fair", "serious", "critical"]
      state["thermal"] = levels[min(3, ProcessInfo.processInfo.thermalState.rawValue)]
      state["soc_temperature_celsius"] = socTemperature.averageCelsius()
      return state
    case "move", "click", "scroll", "text", "key": try input.handle(c)
    case "volume": try audio.setVolume(c["value"] as? Double ?? -1)
    case "brightness": try await audio.setBrightness(c["value"] as? Double ?? -1)
    case "mute": try audio.setMute(c["enabled"] as? Bool ?? false)
    case "audio_device":
      try audio.select(c["device"] as? String ?? "", input: c["direction"] as? String == "input")
    case "media": try media.command(c["action"] as? String ?? "")
    case "power": try await power.command(c["action"] as? String ?? "")
    case "clipboard_get": return ["text": try ClipboardManager.get()]
    case "clipboard_set": try ClipboardManager.set(c["text"] as? String ?? "")
    default: throw bridgeError("Unsupported bridge command")
    }
    return [:]
  }
}
@MainActor
final class HostLifecycle: NSObject, NSApplicationDelegate {
  func applicationWillFinishLaunching(_ notification: Notification) {
    // A peer can disconnect while a framework or the Unix bridge is writing.
    // Let the write report EPIPE instead of terminating the whole menu app.
    signal(SIGPIPE, SIG_IGN)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    hostLog.notice("Menu app launched")
    HostModel.shared.start()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationWillTerminate(_ notification: Notification) {
    hostLog.notice("Menu app terminating")
    HostModel.shared.stop()
  }
}

@main struct MacRCApp: App {
  @NSApplicationDelegateAdaptor(HostLifecycle.self) private var lifecycle
  @StateObject private var host = HostModel.shared
  @Environment(\.openWindow) private var openWindow
  var body: some Scene {
    MenuBarExtra("macRC", systemImage: "computermouse") {
      Text("macRC Host").font(.headline)
      Text(host.message).font(.caption)
      Button("Host & Pairing Settings") { openSettings() }
      Button("API Keys & Devices") {
        openWindow(id: "api-keys")
        NSApp.activate(ignoringOtherApps: true)
      }
      Divider()
      Button(host.input.permitted ? "Accessibility Enabled" : "Enable Accessibility…") {
        host.input.requestPermission()
      }
      Button("Refresh Host Info") { Task { await host.refresh() } }
      Divider()
      Button("Quit macRC") {
        hostLog.notice("Quit selected from menu")
        NSApp.terminate(nil)
      }
    }
    Window("macRC · Host Settings", id: "settings") {
      HostSettings(host: host).frame(minWidth: 590, minHeight: 620)
    }
    Window("macRC · API Keys & Devices", id: "api-keys") {
      Form {
        Section("API keys & authorized devices") { APIKeyControls(host: host) }
        Text(host.message).foregroundStyle(.secondary)
      }.formStyle(.grouped).padding().frame(minWidth: 540, minHeight: 380).task {
        await host.refresh()
      }.onDisappear { host.newToken = "" }
    }
  }
  private func openSettings() {
    openWindow(id: "settings")
    NSApp.activate(ignoringOtherApps: true)
  }
}
struct HostSettings: View {
  @ObservedObject var host: HostModel
  @AppStorage("port") private var port = 8443
  @AppStorage("agyWorkdir") private var agyWorkdir = ""
  @State private var password = ""
  @State private var ciderToken = ""
  @AppStorage("ciderMetadataEnabled") private var ciderEnabled = false
  @State private var checkingCiderConnection = false
  @State private var ciderConnectionMessage: String?
  @AppStorage(AppleMusicNowPlaying.preferenceKey) private var appleMusicEnabled = false
  @State private var requestingMusicAccess = false
  @State private var musicAccessError: String?
  var body: some View {
    Form {
      Section("Host") {
        Label(
          host.running ? "Host running" : "Host stopped",
          systemImage: host.running ? "checkmark.circle.fill" : "exclamationmark.circle")
        Text(host.message).foregroundStyle(.secondary)
        TextField("HTTPS port", value: $port, format: .number)
        Button("Apply port & restart host") {
          guard (1...65535).contains(port) else {
            host.message = "Port must be 1–65535"
            return
          }
          host.stop()
          host.start()
        }
        if let network = host.info["network"] as? [String: Any],
          let interfaces = network["interfaces"] as? [[String: Any]]
        {
          ForEach(Array(interfaces.enumerated()), id: \.offset) { _, i in
            Text(
              "\(i["name"] as? String ?? ""): \(i["ip"] as? String ?? "")   MAC \(i["mac"] as? String ?? "")"
            ).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          }
        }
        Text("Certificate SHA-256").font(.caption)
        Text(host.info["fingerprint"] as? String ?? "Loading…").font(
          .system(.caption, design: .monospaced)
        ).textSelection(.enabled)
      }
      LoginSettings()
      Section("Antigravity quotas") {
        TextField("Already trusted project folder", text: $agyWorkdir)
        Text("Choose a folder you have authorized in Antigravity. macRC only reads /usage and never approves trust prompts.").font(.caption)
        Button("Apply quota folder & restart host") { host.stop(); host.start() }
      }
      Section("Apple Music Now Playing · optional") {
        Text("Read the current track from Music when macOS provides no track title.")
          .font(.caption).foregroundStyle(.secondary)
        if appleMusicEnabled {
          Button("Disable Apple Music metadata") { appleMusicEnabled = false }
        } else {
          Button("Allow Apple Music metadata…") {
            requestingMusicAccess = true
            musicAccessError = nil
            Task {
              defer { requestingMusicAccess = false }
              do {
                try await host.media.authorizeAppleMusic()
                host.message = "Apple Music metadata enabled"
              } catch {
                musicAccessError = error.localizedDescription
              }
            }
          }.disabled(requestingMusicAccess)
        }
        if let musicAccessError {
          Text(musicAccessError).font(.caption).foregroundStyle(.secondary)
        }
      }
      Section("Cider Now Playing · optional") {
        Toggle("Use Cider when macOS has no track title", isOn: $ciderEnabled)
          .onChange(of: ciderEnabled) { if !$0 { ciderConnectionMessage = nil } }
          .disabled(checkingCiderConnection)
        Text("If macOS does not expose Now Playing, create a Cider external-application token with playback-read access. It stays in this Mac’s Keychain and is sent only to Cider on localhost.").font(.caption)
        SecureField("Cider API token", text: $ciderToken)
        HStack {
          Button("Save Cider token") {
            defer { ciderToken = "" }
            do {
              try CiderNowPlaying.saveToken(ciderToken)
              checkCiderConnection()
            } catch {
              ciderConnectionMessage = error.localizedDescription
            }
          }.disabled(checkingCiderConnection || ciderToken.isEmpty)
          Button("Check Cider connection") { checkCiderConnection() }
            .disabled(checkingCiderConnection || !ciderEnabled)
          Button("Remove Cider token") {
            do {
              try CiderNowPlaying.removeToken()
              ciderToken = ""
              ciderConnectionMessage = nil
            } catch {
              ciderConnectionMessage = error.localizedDescription
            }
          }.disabled(checkingCiderConnection)
        }
        if checkingCiderConnection {
          ProgressView("Checking Cider connection…")
        } else if let ciderConnectionMessage {
          Text(ciderConnectionMessage).font(.caption).foregroundStyle(.secondary)
        }
      }
      Section("Remote unlock · optional") {
        Text(
          "Password stays in this Mac's Keychain. Unlock requires Accessibility and this user's focused login password field. FileVault startup cannot be unlocked remotely."
        ).font(.caption).foregroundStyle(.secondary)
        SecureField("macOS login password", text: $password)
        HStack {
          Button("Save in Keychain") {
            do {
              try host.power.savePassword(password)
              password = ""
              host.message = "Saved in Keychain"
            } catch { host.message = error.localizedDescription }
          }
          Button("Remove password") {
            do {
              try host.power.deletePassword()
              host.message = "Password removed"
            } catch { host.message = error.localizedDescription }
          }
        }
      }
      Section("API keys & authorized devices") { APIKeyControls(host: host) }
      Button("Refresh") { Task { await host.refresh() } }
    }.formStyle(.grouped).padding().onDisappear { host.newToken = ""; ciderToken = "" }.task {
      host.start()
      await host.refresh()
    }
  }

  private func checkCiderConnection() {
    checkingCiderConnection = true
    Task {
      defer { checkingCiderConnection = false }
      do {
        ciderConnectionMessage = try await host.media.verifyCider()
      } catch {
        ciderConnectionMessage = error.localizedDescription
      }
    }
  }
}

struct APIKeyControls: View {
  @ObservedObject var host: HostModel
  @State private var label = ""
  var body: some View {
    Group {
      HStack {
        TextField("Key label", text: $label)
        Button("Issue key") {
          Task {
            await host.issue(label)
            label = ""
          }
        }.disabled(label.isEmpty)
      }
      if !host.newToken.isEmpty {
        Text("Copy this key now; it is shown only once.").font(.caption)
        Text(host.newToken).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        HStack {
          Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(host.newToken, forType: .string)
          }
          Button("Dismiss key") { host.newToken = "" }
        }
      }
      ForEach(Array(host.keys.enumerated()), id: \.offset) { _, key in
        HStack {
          Text(key["label"] as? String ?? "Device")
          Text(key["kind"] as? String ?? "").foregroundStyle(.secondary)
          Spacer()
          Button("Revoke", role: .destructive) {
            Task { await host.revoke(key["id"] as? String ?? "") }
          }
        }
      }
    }
  }
}
