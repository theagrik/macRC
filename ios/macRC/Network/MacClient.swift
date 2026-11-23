import Combine
import CryptoKit
import Foundation
import Security
import UserNotifications
import WidgetKit

final class PinDelegate: NSObject, URLSessionTaskDelegate {
  let pin: String
  init(_ pin: String) { self.pin = pin.lowercased().filter { $0.isHexDigit } }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first, pin.count == 64
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    let hash = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map {
      String(format: "%02x", $0)
    }.joined()
    guard hash == pin else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}
@MainActor final class MacClient: ObservableObject {
  @Published var config: ConnectionConfig
  @Published var state: MacState?
  @Published var online = false
  @Published var error = ""
  @Published var pairingCode = ""
  @Published var pairingCodeConfirmed = false
  @Published var activeHost = ""
  @Published var paired: Bool
  private let tokenProvider: () -> String
  private let requestConfiguration: URLSessionConfiguration?
  private var connectionGeneration = 0
  private var session: URLSession?
  private var socket: URLSessionWebSocketTask?
  private var receiveTask: Task<Void, Never>?
  private var heartbeat: Task<Void, Never>?
  private var reconnectTask: Task<Void, Never>?
  private var pingID = UUID()
  private var stopped = false
  private var widgetReloadAt = Date.distantPast
  private var sentAt: [String: Date] = [:]
  init(
    config: ConnectionConfig = .load(), tokenProvider: @escaping () -> String = Credentials.read,
    configuration: URLSessionConfiguration? = nil
  ) {
    self.config = config
    self.tokenProvider = tokenProvider
    self.paired = !tokenProvider().isEmpty
    self.requestConfiguration = configuration
  }
  private func makeSession() -> URLSession {
    let c = (requestConfiguration?.copy() as? URLSessionConfiguration) ?? .ephemeral
    c.timeoutIntervalForRequest = 1.5
    c.timeoutIntervalForResource = 30
    c.waitsForConnectivity = false
    return URLSession(
      configuration: c, delegate: PinDelegate(config.fingerprint), delegateQueue: nil)
  }
  func saveConfig() {
    stop()
    config.save()
    session = nil
    stopped = false
  }
  func url(_ host: String, _ path: String, ws: Bool = false) throws -> URL {
    var c = URLComponents()
    c.scheme = ws ? "wss" : "https"
    c.host = host
    c.port = config.port
    c.path = "/api/v1/" + path
    guard let url = c.url else {
      throw ClientError("Enter an IP address or hostname without a URL scheme")
    }
    return url
  }
  func request(
    _ path: String, method: String = "GET", body: [String: Any]? = nil, authenticate: Bool = true
  ) async throws -> (Data, Int) {
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    guard config.fingerprint.lowercased().filter({ $0.isHexDigit }).count == 64 else {
      throw ClientError("Enter the Mac's 64-character certificate fingerprint")
    }
    if session == nil { session = makeSession() }
    guard let transport = session else { throw CancellationError() }
    var last: Error = ClientError("Enter the Mac's primary IP")
    let requestID = UUID().uuidString
    let encodedBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
    let hosts =
      activeHost.isEmpty
      ? config.addresses : [activeHost] + config.addresses.filter { $0 != activeHost }
    for host in hosts {
      do {
        try Task.checkCancellation()
        guard !stopped, session === transport else { throw CancellationError() }
        var r = URLRequest(url: try url(host, path))
        r.httpMethod = method
        if method == "POST" { r.setValue(requestID, forHTTPHeaderField: "X-Request-ID") }
        let verifyingUnlock = path == "command" && body?["type"] as? String == "power"
          && body?["action"] as? String == "unlock"
        r.timeoutInterval = verifyingUnlock ? 6 : (path.contains("pair") ? 4 : 1.5)
        if authenticate {
          r.setValue("Bearer " + tokenProvider(), forHTTPHeaderField: "Authorization")
        }
        if let encodedBody {
          r.httpBody = encodedBody
          r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport.data(for: r)
        try Task.checkCancellation()
        guard !stopped, session === transport else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else {
          throw ClientError("Invalid server response")
        }
        if !(200...299).contains(http.statusCode) {
          let message =
            (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            ?? "HTTP \(http.statusCode)"
          if http.statusCode == 401 { paired = false }
          throw ClientError(message)
        }
        activeHost = host
        return (data, http.statusCode)
      } catch let failure as CancellationError { throw failure } catch let e as ClientError {
        throw e
      } catch {
        if Task.isCancelled || stopped || session !== transport { throw CancellationError() }
        last = error
      }
    }
    throw last
  }
  func pair(name: String, primary: String, reserve: String, port: Int) async {
    error = ""
    pairingCode = ""
    pairingCodeConfirmed = false
    defer { pairingCode = ""; pairingCodeConfirmed = false }
    var candidate = ConnectionConfig()
    candidate.primary = primary.trimmingCharacters(in: .whitespacesAndNewlines)
    candidate.reserve = reserve.trimmingCharacters(in: .whitespacesAndNewlines)
    candidate.port = port
    guard !candidate.primary.isEmpty, (1...65535).contains(port) else {
      error = "Enter a valid Mac address and port"
      return
    }
    do {
      let (token, fingerprint, network) = try await PairingHandshake(config: candidate)
        .finish(name: name, onCode: { pairingCode = $0 }, confirmed: { pairingCodeConfirmed })
      try Task.checkCancellation()
      try Credentials.save(token)
      candidate.fingerprint = fingerprint
      candidate.network = network
      stop()
      config = candidate
      config.save()
      paired = true
      resume()
    } catch is CancellationError {
      return
    } catch {
      self.error = error.localizedDescription
    }
  }
  func connect(preferReserve: Bool = false) {
    guard paired, !stopped else { return }
    connectionGeneration += 1
    let generation = connectionGeneration
    reconnectTask?.cancel()
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    receiveTask?.cancel()
    heartbeat?.cancel()
    receiveTask = Task {
      do {
        if preferReserve {
          let hosts = config.addresses
          activeHost = hosts.first(where: { $0 != activeHost }) ?? config.primary
        } else {
          activeHost = config.primary
        }
        let (data, _) = try await request("state")
        try Task.checkCancellation()
        guard !stopped, generation == connectionGeneration, let transport = session else { return }
        try acceptState(data)
        var r = URLRequest(url: try url(activeHost, "ws", ws: true))
        r.setValue("Bearer " + tokenProvider(), forHTTPHeaderField: "Authorization")
        let ws = transport.webSocketTask(with: r)
        socket = ws
        ws.resume()
        online = true
        error = ""
        startHeartbeat(ws)
        while !Task.isCancelled {
          let message = try await ws.receive()
          try Task.checkCancellation()
          guard generation == connectionGeneration, socket === ws else { return }
          let bytes: Data
          switch message {
          case .data(let b): bytes = b
          case .string(let s): bytes = Data(s.utf8)
          @unknown default: continue
          }
          guard let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
          else { continue }
          let type = envelope["type"] as? String
          if type == "state", let d = envelope["data"] {
            try acceptState(JSONSerialization.data(withJSONObject: d))
          } else if type == "quotas", let d = envelope["data"] {
            let q = try macDecoder().decode(
              [Quota].self, from: JSONSerialization.data(withJSONObject: d))
            state?.quotas = q
            schedule(q)
          } else if type == "error" {
            error = envelope["error"] as? String ?? "Command failed"
          }
        }
      } catch { if !Task.isCancelled && generation == connectionGeneration { offline(error) } }
    }
  }
  private func acceptState(_ data: Data) throws {
    let v = try macDecoder().decode(MacState.self, from: data)
    state = v
    online = true
    if let n = v.system.network {
      config.network = n
      config.save()
    }
    ConnectionConfig.defaults.set(data, forKey: "widgetState")
    ConnectionConfig.defaults.set(Date(), forKey: "widgetUpdatedAt")
    if Date().timeIntervalSince(widgetReloadAt) > 60 {
      widgetReloadAt = Date()
      WidgetCenter.shared.reloadAllTimelines()
    }
    schedule(v.quotas)
  }
  private func startHeartbeat(_ ws: URLSessionWebSocketTask) {
    heartbeat = Task {
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 15_000_000_000)
        if Task.isCancelled || socket !== ws { return }
        let id = UUID()
        pingID = id
        ws.sendPing { [weak self] error in
          Task { @MainActor in
            guard let self, self.socket === ws else { return }
            if let error { self.offline(error) } else if self.pingID == id { self.pingID = UUID() }
          }
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if Task.isCancelled || socket !== ws { return }
        if pingID == id {
          ws.cancel(with: .goingAway, reason: nil)
          offline(ClientError("Mac is sleeping or unreachable"))
          return
        }
      }
    }
  }
  private func offline(_ e: Error) {
    online = false
    error = e.localizedDescription
    socket?.cancel(with: .goingAway, reason: nil)
    heartbeat?.cancel()
    guard !stopped else { return }
    reconnectTask?.cancel()
    reconnectTask = Task {
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      if !Task.isCancelled { connect(preferReserve: true) }
    }
  }
  func stop() {
    stopped = true
    connectionGeneration += 1
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    receiveTask?.cancel()
    receiveTask = nil
    heartbeat?.cancel()
    heartbeat = nil
    reconnectTask?.cancel()
    reconnectTask = nil
    online = false
    session?.invalidateAndCancel()
    session = nil
    activeHost = ""
  }
  func resume() {
    stopped = false
    connect()
  }
  func forget() {
    stop()
    Credentials.clear()
    paired = false
    state = nil
  }
  func command(_ c: [String: Any], throttle: Bool = false) {
    let type = c["type"] as? String ?? ""
    if throttle {
      let interval = ["move", "scroll"].contains(type) ? 1.0 / 60 : 0.1
      if Date().timeIntervalSince(sentAt[type] ?? .distantPast) < interval { return }
      sentAt[type] = Date()
    }
    Task {
      do {
        if let socket, online {
          try await socket.send(.data(JSONSerialization.data(withJSONObject: c)))
        } else {
          _ = try await request("command", method: "POST", body: c)
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  func startWindow(_ provider: String) async throws {
    let before = Date().addingTimeInterval(-2)
    _ = try await request("quotas/\(provider)/start", method: "POST")
    for _ in 0..<60 {
      try await Task.sleep(nanoseconds: 1_000_000_000)
      let (data, _) = try await request("quotas")
      let quotas = try macDecoder().decode([Quota].self, from: data)
      state?.quotas = quotas
      if let q = quotas.first(where: { $0.provider == provider }) {
        if let failure = q.trigger_error, !failure.isEmpty { throw ClientError(failure) }
        if let started = q.started_at, started >= before, q.triggering != true {
          schedule(quotas)
          return
        }
      }
    }
    throw ClientError("Trigger is still pending. Open the dashboard to refresh its result.")
  }
  func action(_ path: String, body: [String: Any]? = nil) async {
    do {
      if path.hasPrefix("quotas/"), path.hasSuffix("/start") {
        let provider = String(path.dropFirst(7).dropLast(6))
        try await startWindow(provider)
      } else {
        _ = try await request(path, method: "POST", body: body)
      }
    } catch { self.error = error.localizedDescription }
  }
  func wakeAndDisplay() async throws {
    try WakeOnLAN.send(config)
    let deadline = Date().addingTimeInterval(15)
    repeat {
      do {
        _ = try await request("command", method: "POST", body: ["type": "power", "action": "wake"])
        return
      } catch let failure as ClientError { throw failure } catch {
        if Task.isCancelled { throw CancellationError() }
      }
      try await Task.sleep(nanoseconds: 750_000_000)
    } while Date() < deadline
    throw ClientError("Wake packet sent; the Mac is still unreachable")
  }
  func wake() {
    Task {
      do {
        try await wakeAndDisplay()
        if !stopped {
          error = "Wake request sent"
          resume()
        }
      } catch {
        if !stopped {
          self.error = error.localizedDescription
          resume()
        }
      }
    }
  }
  func enableNotifications() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }
  private func schedule(_ quotas: [Quota]) {
    for q in quotas {
      guard let expiry = q.expires_at, expiry > Date() else { continue }
      let identifier = "quota-" + q.provider
      let key = identifier + "-expiry"
      guard ConnectionConfig.defaults.object(forKey: key) as? Date != expiry else { continue }
      let content = UNMutableNotificationContent()
      content.title = "\(q.provider.capitalized) window reset"
      content.body =
        q.estimated
        ? "Your estimated five-hour countdown has ended. Refresh to check the provider."
        : "Your observed quota window is due to reset."
      content.sound = .default
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(
          identifier: identifier, content: content,
          trigger: UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, expiry.timeIntervalSinceNow), repeats: false))
      ) { error in if error == nil { ConnectionConfig.defaults.set(expiry, forKey: key) } }
    }
  }
}
