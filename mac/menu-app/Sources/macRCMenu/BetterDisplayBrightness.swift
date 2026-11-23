import AppKit

// BetterDisplay's documented CLI uses distributed notifications. Sending them
// directly keeps slider updates independent of subprocess startup.
@MainActor
final class BetterDisplayBrightness {
  private struct Request: Encodable {
    let uuid: String
    let commands: [String]
    let parameters: [String: String?]
  }

  private struct Response: Decodable {
    let uuid: String
    let result: Bool?
    let payload: String?
  }

  private static let requestName = Notification.Name("com.betterdisplay.BetterDisplay.request")
  private static let responseName = Notification.Name("com.betterdisplay.BetterDisplay.response")

  @MainActor private final class Pending {
    let continuation: CheckedContinuation<Response?, Never>
    var observer: NSObjectProtocol?
    init(_ continuation: CheckedContinuation<Response?, Never>) {
      self.continuation = continuation
    }
    func finish(_ response: Response?) {
      guard let observer else { return }
      self.observer = nil
      DistributedNotificationCenter.default().removeObserver(observer)
      continuation.resume(returning: response)
    }
  }

  private func exchange(
    _ operation: String, display: CGDirectDisplayID, value: String?
  ) async -> Response? {
    guard ["pro.betterdisplay.BetterDisplay", "com.betterdisplay.BetterDisplay"].contains(where: {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }) else { return nil }
    let uuid = UUID().uuidString
    let request = Request(uuid: uuid, commands: [operation],
      parameters: ["displayID": String(display), "brightness": value])
    guard let bytes = try? JSONEncoder().encode(request) else { return nil }
    return await withCheckedContinuation { continuation in
      let pending = Pending(continuation)
      let center = DistributedNotificationCenter.default()
      pending.observer = center.addObserver(forName: Self.responseName, object: nil, queue: .main) {
        notification in
        guard let string = notification.object as? String, string.utf8.count <= 4096,
          let response = try? JSONDecoder().decode(Response.self, from: Data(string.utf8)),
          response.uuid == uuid
        else { return }
        Task { @MainActor in pending.finish(response) }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) { pending.finish(nil) }
      center.postNotificationName(Self.requestName, object: String(decoding: bytes, as: UTF8.self),
        userInfo: nil, deliverImmediately: true)
    }
  }

  func get(display: CGDirectDisplayID) async -> Float? {
    guard let response = await exchange("get", display: display, value: nil),
      response.result != false, let payload = response.payload
    else { return nil }
    let raw = payload.trimmingCharacters(in: .whitespacesAndNewlines)
    let percentage = raw.hasSuffix("%")
    guard let number = Float(percentage ? String(raw.dropLast()) : raw) else { return nil }
    let value = percentage ? number / 100 : number
    return value.isFinite && (0...1).contains(value) ? value : nil
  }

  func set(display: CGDirectDisplayID, value: Double) async -> Bool {
    guard let response = await exchange("set", display: display, value: String(value)) else {
      return false
    }
    return response.result != false
  }
}
