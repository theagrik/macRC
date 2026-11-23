import Carbon
import Foundation

enum AppleMusicNowPlaying {
  static let bundleID = "com.apple.Music"
  static let preferenceKey = "appleMusicMetadataEnabled"

  struct Track: Sendable {
    let title: String
    let artist: String
    let playing: Bool

    var state: [String: Any] { ["title": title, "artist": artist, "playing": playing] }
  }

  static func permission(processID: pid_t, ask: Bool) -> OSStatus {
    let target = NSAppleEventDescriptor(processIdentifier: processID)
    guard let descriptor = target.aeDesc else { return OSStatus(errAEWrongDataType) }
    return AEDeterminePermissionToAutomateTarget(descriptor, kAECoreSuite, kAEGetData, ask)
  }

  static func read(processID: pid_t) throws -> Track? {
    let status = permission(processID: processID, ask: false)
    guard status == noErr else {
      throw bridgeError("Apple Music Automation permission unavailable (\(status))")
    }
    let target = NSAppleEventDescriptor(processIdentifier: processID)
    let playerState = try get(property(code("pPlS")), from: target)?.enumCodeValue
    guard playerState == code("kPSP") || playerState == code("kPSp") else { return nil }

    // Pin both property reads to the same track if Music advances between events.
    guard let track = try get(property(code("pTrk")), from: target),
      track.descriptorType == typeObjectSpecifier,
      let title = try get(property(code("pnam"), of: track), from: target)?.stringValue,
      !title.isEmpty
    else { return nil }
    let artist = try get(property(code("pArt"), of: track), from: target)?.stringValue ?? ""
    return Track(title: String(title.prefix(4096)), artist: String(artist.prefix(4096)),
      playing: playerState == code("kPSP"))
  }

  private static func code(_ value: String) -> UInt32 {
    value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
  }

  private static func property(
    _ id: UInt32, of container: NSAppleEventDescriptor = .null()
  ) throws -> NSAppleEventDescriptor {
    let specifier = NSAppleEventDescriptor.record()
    specifier.setDescriptor(.init(typeCode: cProperty), forKeyword: AEKeyword(keyAEDesiredClass))
    specifier.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
    specifier.setDescriptor(.init(typeCode: id), forKeyword: AEKeyword(keyAEKeyData))
    specifier.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
    guard let object = specifier.coerce(toDescriptorType: typeObjectSpecifier) else {
      throw bridgeError("Could not build an Apple Music property query")
    }
    return object
  }

  private static func get(
    _ specifier: NSAppleEventDescriptor, from target: NSAppleEventDescriptor
  ) throws -> NSAppleEventDescriptor? {
    let request = NSAppleEventDescriptor(
      eventClass: kAECoreSuite, eventID: kAEGetData, targetDescriptor: target,
      returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    request.setParam(specifier, forKeyword: keyDirectObject)
    let noPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
    let response = try request.sendEvent(options: [.waitForReply, .neverInteract, noPrompt], timeout: 0.5)
    if let error = response.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, error != noErr {
      if error == errAENoSuchObject { return nil }
      throw bridgeError("Apple Music metadata unavailable (\(error))")
    }
    return response.paramDescriptor(forKeyword: keyDirectObject)
  }
}
