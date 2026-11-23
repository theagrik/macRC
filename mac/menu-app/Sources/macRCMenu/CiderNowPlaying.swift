import Foundation
import Security

// Optional read-only fallback for macOS versions that restrict MediaRemote.
// Uses Cider's documented, still-supported v1 playback endpoints.
final class CiderNowPlaying: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private static var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "com.macrc.cider", kSecAttrAccount as String: "local-playback"]
  }
  @MainActor static func saveToken(_ value: String) throws {
    guard !value.isEmpty, value.utf8.count <= 4096 else { throw bridgeError("Enter a valid Cider API token") }
    let attributes = [kSecValueData as String: Data(value.utf8)]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var item = query
      item[kSecValueData as String] = Data(value.utf8)
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw bridgeError("Cannot save Cider token in Keychain") }
    } else if status != errSecSuccess { throw bridgeError("Cannot update Cider token") }
    UserDefaults.standard.set(true, forKey: "ciderMetadataEnabled")
  }
  @MainActor static func removeToken() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw bridgeError("Cannot remove Cider token") }
    UserDefaults.standard.set(false, forKey: "ciderMetadataEnabled")
  }
  @MainActor private static func token() -> String? {
    guard UserDefaults.standard.bool(forKey: "ciderMetadataEnabled") else { return nil }
    var item = query
    item[kSecReturnData as String] = true
    item[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard HostKeychain.copyWithoutPrompt(item, result: &result) == errSecSuccess,
      let data = result as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

  static func parse(track: Data, playback: Data) throws -> [String: Any] {
    guard track.count <= 262144, playback.count <= 262144,
      let root = try JSONSerialization.jsonObject(with: track) as? [String: Any],
      let info = root["info"] as? [String: Any],
      let state = try JSONSerialization.jsonObject(with: playback) as? [String: Any],
      let playing = state["is_playing"] as? Bool else { throw bridgeError("Cider returned an unsupported playback response") }
    return ["title": String((info["name"] as? String ?? "").prefix(4096)),
            "artist": String((info["artistName"] as? String ?? "").prefix(4096)), "playing": playing]
  }
  func read() async throws -> [String: Any]? {
    guard let token = await Self.token() else { return nil }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 1.5
    configuration.timeoutIntervalForResource = 3
    configuration.connectionProxyDictionary = [:]
    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    @Sendable func get(_ path: String) async throws -> Data {
      var request = URLRequest(url: URL(string: "http://127.0.0.1:10767/api/v1/playback/" + path)!)
      request.setValue(token, forHTTPHeaderField: "apptoken")
      let (data, response) = try await session.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw bridgeError("Cider access unavailable; check its API token") }
      return data
    }
    async let track = get("now-playing")
    async let playback = get("is-playing")
    return try await Self.parse(track: track, playback: playback)
  }
}
