import Foundation
import Security

let macRCGroup = "group.com.macrc.shared"
struct MacInterface: Codable, Identifiable {
  var id: String { name + ip }
  let name: String
  let ip: String
  let mac: String
  let broadcast: String
}
struct MacNetwork: Codable {
  let hostname: String
  let interfaces: [MacInterface]
}
struct ProcessItem: Codable, Identifiable {
  var id: Int { pid }
  let pid: Int
  let name: String
  let cpu_percent: Double
  let memory_mb: Double
  let user: String
}
struct AudioDevice: Codable, Identifiable {
  let id: String
  let name: String
}
struct MediaState: Codable {
  let title: String?
  let artist: String?
  let playing: Bool?
}
struct HardwareState: Codable {
  let status: String?
  let volume: Double?
  let muted: Bool?
  let brightness: Double?
  let input_devices: [AudioDevice]?
  let output_devices: [AudioDevice]?
  let input_device: String?
  let output_device: String?
  let media: MediaState?
  let accessibility: Bool?
  let unlock_available: Bool?
  let error: String?
}
struct SystemState: Codable {
  let battery_percent: Double?
  let charging: String?
  let thermal: String?
  let soc_temperature_celsius: Double?
  let cpu_percent: Double?
  let memory_used_gb: Double?
  let memory_total_gb: Double?
  let uptime_seconds: Double?
  let network: MacNetwork?
  let top_processes: [ProcessItem]?
  let top_memory_processes: [ProcessItem]?
}
struct QuotaWindow: Codable {
  let used_percent: Double
  let remaining_percent: Double
  let resets_at: Date?
  let reset_estimated: Bool?
}
struct QuotaGroup: Codable, Identifiable {
  var id: String { name }
  let name: String
  let five_hour: QuotaWindow?
  let weekly: QuotaWindow?
}
struct Quota: Codable, Identifiable {
  var id: String { provider }
  let provider: String
  let available: Bool
  let source: String
  let error: String?
  let updated_at: Date
  let five_hour: QuotaWindow?
  let weekly: QuotaWindow?
  let started_at: Date?
  let expires_at: Date?
  let estimated: Bool
  let triggering: Bool?
  let trigger_error: String?
  let groups: [QuotaGroup]?
}
struct MacState: Codable {
  let system: SystemState
  let hardware: HardwareState
  var quotas: [Quota]
}
struct ConnectionConfig: Codable {
  var primary = ""
  var reserve = ""
  var port = 8443
  var fingerprint = ""
  var network: MacNetwork?
  var identifier = UUID().uuidString
  static var defaults: UserDefaults { UserDefaults(suiteName: macRCGroup) ?? .standard }
  static func load() -> ConnectionConfig {
    guard let b = defaults.data(forKey: "connection"),
      let c = try? JSONDecoder().decode(Self.self, from: b)
    else { return Self() }
    return c
  }
  func save() {
    if let b = try? JSONEncoder().encode(self) { Self.defaults.set(b, forKey: "connection") }
  }
  var addresses: [String] {
    var a: [String] = []
    for host in [primary, reserve] + (network?.interfaces.map(\.ip) ?? []) where !host.isEmpty {
      if !a.contains(host) { a.append(host) }
    }
    return a
  }
}
enum Credentials {
  static var accessGroup: String? {
    Bundle.main.object(forInfoDictionaryKey: "MacRCKeychainGroup") as? String
  }
  static var query: [String: Any] {
    var q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.macrc.token",
      kSecAttrAccount as String: "host",
    ]
    if let g = accessGroup, !g.contains("$(") { q[kSecAttrAccessGroup as String] = g }
    return q
  }
  static func read() -> String {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var r: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else {
      return ""
    }
    return String(data: d, encoding: .utf8) ?? ""
  }
  static func save(_ token: String) throws {
    var q = query
    q[kSecValueData as String] = Data(token.utf8)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let s = SecItemUpdate(
      query as CFDictionary, [kSecValueData as String: Data(token.utf8)] as CFDictionary)
    if s == errSecItemNotFound {
      guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
        throw ClientError("Cannot save token in Keychain")
      }
    } else if s != errSecSuccess {
      throw ClientError("Cannot update token in Keychain")
    }
  }
  static func clear() { SecItemDelete(query as CFDictionary) }
}
struct ClientError: LocalizedError {
  let message: String
  init(_ value: String) { message = value }
  var errorDescription: String? { message }
}
func macDecoder() -> JSONDecoder {
  let d = JSONDecoder()
  d.dateDecodingStrategy = .custom { decoder in
    let s = try decoder.singleValueContainer().decode(String.self)
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = f.date(from: s) { return date }
    f.formatOptions = [.withInternetDateTime]
    if let date = f.date(from: s) { return date }
    throw ClientError("Invalid server timestamp")
  }
  return d
}
