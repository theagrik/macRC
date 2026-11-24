import AppKit

@MainActor final class MediaController {
  private var info: [String: Any] = ["title": "", "artist": "", "playing": false]
  private var ciderInfo: [String: Any]?
  private var musicInfo: AppleMusicNowPlaying.Track?
  private var refreshingFallback = false
  private var fallbackReadAt = ContinuousClock.now - .seconds(2)
  private let cider = CiderNowPlaying()
  private let handle = dlopen(
    "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
  private var hasNativeTitle: Bool { (info["title"] as? String)?.isEmpty == false }

  func state() -> [String: Any] {
    typealias Getter =
      @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    if let h = handle, let sym = dlsym(h, "MRMediaRemoteGetNowPlayingInfo") {
      unsafeBitCast(sym, to: Getter.self)(.main) { [weak self] dictionary in
        let d = dictionary as? [String: Any] ?? [:]
        self?.info = [
          "title": d["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? "",
          "artist": d["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? "",
          "playing": (d["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 0) > 0,
        ]
      }
    }
    if hasNativeTitle {
      musicInfo = nil
      ciderInfo = nil
      return info
    }
    let musicPID = UserDefaults.standard.bool(forKey: AppleMusicNowPlaying.preferenceKey)
      ? NSRunningApplication.runningApplications(withBundleIdentifier: AppleMusicNowPlaying.bundleID)
        .first?.processIdentifier
      : nil
    let useCider = UserDefaults.standard.bool(forKey: "ciderMetadataEnabled")
    if musicPID == nil { musicInfo = nil }
    if !useCider { ciderInfo = nil }

    if (musicPID != nil || useCider) && !refreshingFallback
      && fallbackReadAt.duration(to: .now) >= .seconds(2)
    {
      refreshingFallback = true
      Task { @MainActor in
        defer { refreshingFallback = false; fallbackReadAt = .now }
        // The native metadata getter above returns asynchronously.
        try? await Task.sleep(for: .milliseconds(150))
        guard !hasNativeTitle else { return }
        if let musicPID {
          let track = await Task.detached(priority: .utility) {
            try? AppleMusicNowPlaying.read(processID: musicPID)
          }.value
          musicInfo = track
        }
        if UserDefaults.standard.bool(forKey: "ciderMetadataEnabled") && musicInfo?.playing != true {
          ciderInfo = try? await cider.read()
        }
      }
    }

    if musicPID != nil, let musicInfo, musicInfo.playing { return musicInfo.state }
    if useCider, let ciderInfo, ciderInfo["playing"] as? Bool == true { return ciderInfo }
    if musicPID != nil, let musicInfo { return musicInfo.state }
    return useCider ? (ciderInfo ?? info) : info
  }

  func authorizeAppleMusic() async throws {
    guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: AppleMusicNowPlaying.bundleID)
      .first?.processIdentifier
    else { throw bridgeError("Open Music, then try again.") }
    let status = await Task.detached(priority: .userInitiated) {
      AppleMusicNowPlaying.permission(processID: pid, ask: true)
    }.value
    guard status == 0 else {
      throw bridgeError("Allow macRC to access Music under System Settings → Privacy & Security → Automation.")
    }
    UserDefaults.standard.set(true, forKey: AppleMusicNowPlaying.preferenceKey)
    fallbackReadAt = .now - .seconds(2)
  }
  func verifyCider() async throws -> String {
    let state = try await cider.read(allowKeychainPrompt: true)
    ciderInfo = state
    if state["playing"] as? Bool == true { return "Connected to Cider. Playback is active." }
    if (state["title"] as? String)?.isEmpty == false { return "Connected to Cider. Playback is paused." }
    return "Connected to Cider. No track is loaded."
  }
  func command(_ action: String) throws {
    let keys: [String: Int] = ["play_pause": 16, "next": 17, "previous": 18]
    guard let key = keys[action] else { throw bridgeError("Invalid media action") }
    guard AXIsProcessTrusted() else {
      throw bridgeError("Accessibility permission required for media keys")
    }
    for down in [true, false] {
      let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
      let event = NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, subtype: 8,
        data1: (key << 16) | (down ? 0xa00 : 0xb00), data2: -1)
      event?.cgEvent?.post(tap: .cghidEventTap)
    }
  }
}
