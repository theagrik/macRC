import Foundation

@testable import MacRCNetwork

// Installed only on test sessions; no request in this harness can reach a socket.
final class FixtureProtocol: URLProtocol {
  private static let lock = NSLock()
  private static var responder: ((FixtureProtocol) -> Void)?
  static func respond(_ handler: @escaping (FixtureProtocol) -> Void) {
    lock.lock()
    responder = handler
    lock.unlock()
  }
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    Self.lock.lock()
    let handler = Self.responder
    Self.lock.unlock()
    if let handler {
      handler(self)
    } else {
      client?.urlProtocol(self, didFailWithError: URLError(.unknown))
    }
  }
  override func stopLoading() {}
  func success(_ code: Int = 200, body: String = "{\"ok\":true}") {
    let response = HTTPURLResponse(
      url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  func timeout() { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)) }
}
private final class Requests {
  struct Entry {
    let host: String
    let id: String?
    let authorization: String?
    let body: Data
    let timeout: TimeInterval
  }
  private let lock = NSLock()
  private var entries: [Entry] = []
  func add(_ request: URLRequest) {
    var body = request.httpBody ?? Data()
    if body.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bytes = [UInt8](repeating: 0, count: 512)
      while body.count < 4096 {
        let n = stream.read(&bytes, maxLength: bytes.count)
        if n <= 0 { break }
        body.append(contentsOf: bytes[..<n])
      }
    }
    let entry = Entry(
      host: request.url?.host ?? "", id: request.value(forHTTPHeaderField: "X-Request-ID"),
      authorization: request.value(forHTTPHeaderField: "Authorization"), body: body,
      timeout: request.timeoutInterval)
    lock.lock()
    entries.append(entry)
    lock.unlock()
  }
  func all() -> [Entry] {
    lock.lock()
    defer { lock.unlock() }
    return entries
  }
}
private func verify(_ condition: @autoclosure () -> Bool, _ message: String) throws {
  if !condition() { throw ClientError(message) }
}
@MainActor enum TransportChecks {
  private static func client() -> MacClient {
    var config = ConnectionConfig()
    config.primary = "primary.test"
    config.reserve = "reserve.test"
    config.fingerprint = String(repeating: "0", count: 64)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FixtureProtocol.self]
    return MacClient(
      config: config, tokenProvider: { "fixture-token" }, configuration: configuration)
  }
  static func run() async throws {
    let retries = Requests()
    FixtureProtocol.respond { fixture in
      retries.add(fixture.request)
      if fixture.request.url?.host == "primary.test" {
        fixture.timeout()
      } else {
        fixture.success()
      }
    }
    let failover = client()
    defer { failover.stop() }
    let (_, code) = try await failover.request(
      "command", method: "POST", body: ["type": "text", "text": "fixture only"])
    let requests = retries.all()
    try verify(
      code == 200 && requests.map(\.host) == ["primary.test", "reserve.test"],
      "Primary timeout did not fail over")
    try verify(
      requests[0].id != nil && requests[0].id == requests[1].id,
      "Address retry changed the idempotency key")
    try verify(
      !requests[0].body.isEmpty && requests[0].body == requests[1].body,
      "Address retry changed the command body")
    try verify(
      requests.allSatisfy { $0.authorization == "Bearer fixture-token" },
      "Retry lost authentication")
    try verify(requests.allSatisfy { $0.timeout == 1.5 }, "Ordinary request lost fast failover")
    let unlockRequests = Requests()
    FixtureProtocol.respond { fixture in
      unlockRequests.add(fixture.request)
      fixture.success()
    }
    _ = try await failover.request("command", method: "POST", body: ["type": "power", "action": "unlock"])
    try verify(unlockRequests.all().first?.timeout == 6, "Unlock cannot wait for login verification")
    failover.stop()

    let denied = Requests()
    FixtureProtocol.respond { fixture in
      denied.add(fixture.request)
      fixture.success(401, body: "{\"error\":\"revoked fixture\"}")
    }
    let revoked = client()
    defer { revoked.stop() }
    do {
      _ = try await revoked.request("state")
      throw ClientError("Revoked token accepted")
    } catch let e as ClientError {
      try verify(e.message == "revoked fixture", "Wrong authorization error")
    }
    try verify(
      !revoked.paired && denied.all().count == 1, "Authorization failure retried another host")
    revoked.stop()

    let waiting = Requests()
    FixtureProtocol.respond { fixture in
      waiting.add(fixture.request) /* pending until cancellation */
    }
    let stopped = client()
    defer { stopped.stop() }
    let pending = Task { () -> Bool in
      do {
        _ = try await stopped.request("state")
        return false
      } catch is CancellationError { return true } catch { return false }
    }
    for _ in 0..<100 {
      if !waiting.all().isEmpty { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    try verify(waiting.all().count == 1, "Pending request did not begin")
    stopped.stop()
    let canceled = await pending.value
    try verify(
      canceled && waiting.all().count == 1,
      "Stopping a request retried the reserve instead of canceling")
    do {
      _ = try await stopped.request("state")
      throw ClientError("Stopped client sent a new request")
    } catch is CancellationError {}
    try verify(waiting.all().count == 1, "Stopped client created a new transport")
    // A restart can happen before the old cancellation callback resumes. The
    // old request must stay attached to its invalidated session, never the new one.
    let restartingRequests = Requests()
    FixtureProtocol.respond { fixture in restartingRequests.add(fixture.request) }
    let restarting = client()
    defer { restarting.stop() }
    let obsolete = Task { () -> Bool in
      do {
        _ = try await restarting.request("state")
        return false
      } catch is CancellationError { return true } catch { return false }
    }
    for _ in 0..<100 {
      if !restartingRequests.all().isEmpty { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    try verify(restartingRequests.all().count == 1, "Old session did not start")
    restarting.stop()
    restarting.paired = false
    restarting.resume()
    FixtureProtocol.respond { fixture in
      restartingRequests.add(fixture.request)
      fixture.success()
    }
    _ = try await restarting.request("state")
    let oldCanceled = await obsolete.value
    try verify(
      oldCanceled && restartingRequests.all().count == 2, "Old request survived session replacement"
    )
    restarting.stop()

    let callerRequests = Requests()
    FixtureProtocol.respond { fixture in callerRequests.add(fixture.request) }
    let caller = client()
    defer { caller.stop() }
    let canceledCaller = Task { () -> Bool in
      do {
        _ = try await caller.request("state")
        return false
      } catch is CancellationError { return true } catch { return false }
    }
    for _ in 0..<100 {
      if !callerRequests.all().isEmpty { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    try verify(callerRequests.all().count == 1, "Cancelable caller did not start")
    canceledCaller.cancel()
    let callerCanceled = await canceledCaller.value
    try verify(
      callerCanceled && callerRequests.all().count == 1, "Canceled caller retried another host")
    FixtureProtocol.respond { fixture in
      callerRequests.add(fixture.request)
      fixture.success()
    }
    _ = try await caller.request("state")
    try verify(callerRequests.all().count == 2, "Caller cancellation broke the shared transport")
    print(
      "PASS: Swift primary/reserve retries, stable mutation IDs/bodies, revocation and stop/restart/caller cancellation (no sockets or Keychain)"
    )
  }
}
