import LocalAuthentication
import Security

@MainActor
enum HostKeychain {
  static func copyWithoutPrompt(
    _ query: [String: Any], result: UnsafeMutablePointer<CFTypeRef?>?
  ) -> OSStatus {
    var query = query
    let context = LAContext()
    context.interactionNotAllowed = true
    query[kSecUseAuthenticationContext as String] = context

    // These items live in the file-based macOS Keychain. Suppress its legacy
    // dialogs too, then restore interaction for explicit Settings actions.
    var wasAllowed: DarwinBoolean = false
    guard SecKeychainGetUserInteractionAllowed(&wasAllowed) == errSecSuccess,
      SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
    else { return errSecInteractionNotAllowed }
    defer { SecKeychainSetUserInteractionAllowed(wasAllowed.boolValue) }
    return SecItemCopyMatching(query as CFDictionary, result)
  }
}
