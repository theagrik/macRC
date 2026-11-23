import AppKit

@MainActor enum ClipboardManager {
  static func get() throws -> String {
    let text = NSPasteboard.general.string(forType: .string) ?? ""
    guard text.utf8.count <= 32768 else { throw bridgeError("Mac clipboard exceeds 32 KiB") }
    return text
  }
  static func set(_ text: String) throws {
    guard text.utf8.count <= 32768 else { throw bridgeError("Clipboard text exceeds 32 KiB") }
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(text, forType: .string) else {
      throw bridgeError("Cannot write clipboard")
    }
  }
}
