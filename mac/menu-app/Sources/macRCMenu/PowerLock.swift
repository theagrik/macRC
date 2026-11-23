import AppKit
import IOKit.pwr_mgt
import Security

@MainActor final class PowerLock {
  private let input: InputController
  init(input: InputController) { self.input = input }
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.macrc.login",
      kSecAttrAccount as String: NSUserName(),
    ]
  }
  func savePassword(_ password: String) throws {
    guard !password.isEmpty else {
      try deletePassword()
      return
    }
    var q = query
    q[kSecValueData as String] = Data(password.utf8)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let update = SecItemUpdate(
      query as CFDictionary, [kSecValueData as String: Data(password.utf8)] as CFDictionary)
    if update == errSecItemNotFound {
      guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
        throw bridgeError("Cannot save password in Keychain")
      }
    } else if update != errSecSuccess {
      throw bridgeError("Cannot update Keychain")
    }
  }
  func deletePassword() throws {
    let s = SecItemDelete(query as CFDictionary)
    guard s == errSecSuccess || s == errSecItemNotFound else {
      throw bridgeError("Cannot delete Keychain password")
    }
  }
  private func password() throws -> String {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let resultCode = HostKeychain.copyWithoutPrompt(q, result: &result)
    guard resultCode != errSecItemNotFound else {
      throw bridgeError("Save your login password in macRC Host Settings first")
    }
    guard resultCode == errSecSuccess else {
      throw bridgeError("Unlock password is inaccessible to this build. Open macRC Host Settings and save it again (Keychain error \(resultCode)).")
    }
    guard
      let data = result as? Data, let value = String(data: data, encoding: .utf8)
    else { throw bridgeError("Save your login password in macRC settings first") }
    return value
  }
  var unlockAvailable: Bool {
    var q = query
    q[kSecReturnAttributes as String] = true
    return HostKeychain.copyWithoutPrompt(q, result: nil) == errSecSuccess
  }
  var status: String {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    if session["CGSSessionScreenIsLocked"] as? Bool == true { return "locked" }
    var iterator: io_iterator_t = 0
    if IOServiceGetMatchingServices(
      kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"), &iterator) == KERN_SUCCESS
    {
      defer { IOObjectRelease(iterator) }
      let service = IOIteratorNext(iterator)
      if service != 0 {
        defer { IOObjectRelease(service) }
        if let d = IORegistryEntryCreateCFProperty(
          service, "IOPowerManagement" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
          as? [String: Any], let state = d["CurrentPowerState"] as? Int, state < 4
        {
          return "display_asleep"
        }
      }
    }
    return "ready"
  }
  private func launch(_ path: String, _ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
  }
  func command(_ action: String) async throws {
    switch action {
    case "lock": try input.key("q", modifiers: ["ctrl", "cmd"])
    case "wake": try launch("/usr/bin/caffeinate", ["-u", "-t", "2"])
    case "unlock":
      try input.requirePermission()
      guard status == "locked" || status == "display_asleep" else {
        throw bridgeError("Mac is already unlocked")
      }
      let secret = try password()
      try launch("/usr/bin/caffeinate", ["-u", "-t", "2"])
      try await Task.sleep(nanoseconds: 900_000_000)
      // macOS must already be focused on this user's login password field.
      guard status == "locked" else {
        throw bridgeError("Lock screen is not ready; unlock locally")
      }
      try input.text(secret)
      try input.key("return")
      // Sending keys does not prove that macOS accepted the login. Do not retry
      // the password automatically: repeated attempts could lock the account.
      for _ in 0..<12 {
        try await Task.sleep(nanoseconds: 250_000_000)
        if status == "ready" { return }
      }
      throw bridgeError("Mac is still locked. Check the saved password and focus this user's password field on the Mac, then try once more. FileVault startup requires a local login.")
    case "sleep": try launch("/usr/bin/pmset", ["sleepnow"])
    case "reboot":
      try launch("/usr/bin/osascript", ["-e", "tell application \"System Events\" to restart"])
    case "shutdown":
      try launch("/usr/bin/osascript", ["-e", "tell application \"System Events\" to shut down"])
    default: throw bridgeError("Unknown power action")
    }
  }
}
