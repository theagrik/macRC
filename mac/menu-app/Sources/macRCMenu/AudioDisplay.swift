import AppKit
import CoreAudio
import IOKit
import IOKit.graphics

@MainActor final class AudioDisplay {
  private func address(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
  }
  func defaultDevice(_ input: Bool) -> AudioDeviceID {
    var a = address(
      input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
    var device: AudioDeviceID = 0
    var n = UInt32(MemoryLayout.size(ofValue: device))
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &device)
    return device
  }
  func devices(_ input: Bool) -> [[String: Any]] {
    var a = address(kAudioHardwarePropertyDevices)
    var n: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n)
        == noErr
    else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &ids)
        == noErr
    else { return [] }
    return ids.compactMap { id in
      var streams = address(
        kAudioDevicePropertyStreams,
        input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0 else {
        return nil
      }
      var nameAddr = address(kAudioObjectPropertyName)
      var name: Unmanaged<CFString>?
      var length = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
      _ = AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &length, &name)
      return ["id": String(id), "name": name?.takeRetainedValue() as String? ?? "Audio device"]
    }
  }
  func select(_ id: String, input: Bool) throws {
    guard let device = AudioDeviceID(id),
      devices(input).contains(where: { $0["id"] as? String == id })
    else { throw bridgeError("Audio device is unavailable") }
    var d = device
    var a = address(
      input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
    guard
      AudioObjectSetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout.size(ofValue: d)),
        &d) == noErr
    else { throw bridgeError("Cannot switch audio device") }
  }
  func volume() -> Float32? {
    let id = defaultDevice(false)
    for channel in [UInt32(0), 1] {
      var a = address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, channel)
      var v: Float32 = 0
      var n: UInt32 = 4
      if AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr { return v }
    }
    return nil
  }
  func setVolume(_ value: Double) throws {
    guard value.isFinite, (0...1).contains(value) else { throw bridgeError("Invalid volume") }
    let id = defaultDevice(false)
    var v = Float32(value)
    var changed = false
    for channel in [UInt32(0), 1, 2] {
      var a = address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, channel)
      var settable: DarwinBoolean = false
      if AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue,
        AudioObjectSetPropertyData(id, &a, 0, nil, 4, &v) == noErr
      {
        changed = true
        if channel == 0 { break }
      }
    }
    guard changed else { throw bridgeError("This output has no software volume control") }
  }
  func muted() -> Bool? {
    var a = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
    var v: UInt32 = 0
    var n: UInt32 = 4
    guard AudioObjectGetPropertyData(defaultDevice(false), &a, 0, nil, &n, &v) == noErr else {
      return nil
    }
    return v != 0
  }
  func setMute(_ enabled: Bool) throws {
    var a = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
    var v: UInt32 = enabled ? 1 : 0
    guard AudioObjectSetPropertyData(defaultDevice(false), &a, 0, nil, 4, &v) == noErr else {
      throw bridgeError("Mute unsupported on this output")
    }
  }
  // DisplayServices supports built-in Apple Silicon panels. External monitors may not expose brightness.
  private let displayServices = dlopen(
    "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
  private let betterDisplay = BetterDisplayBrightness()
  func brightness() async -> Float? {
    let display = CGMainDisplayID()
    if let value = await betterDisplay.get(display: display) { return value }
    return nativeBrightness(display)
  }

  private func nativeBrightness(_ display: CGDirectDisplayID) -> Float? {
    typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    guard let h = displayServices, let sym = dlsym(h, "DisplayServicesGetBrightness") else {
      return nil
    }
    var v: Float = 0
    return unsafeBitCast(sym, to: Getter.self)(display, &v) == 0 && v.isFinite && (0...1).contains(v) ? v : nil
  }
  func setBrightness(_ value: Double) async throws {
    guard value.isFinite, (0...1).contains(value) else { throw bridgeError("Invalid brightness") }
    let display = CGMainDisplayID()
    if await betterDisplay.set(display: display, value: value) { return }
    typealias Setter = @convention(c) (UInt32, Float) -> Int32
    guard let h = displayServices,
      let sym = dlsym(h, "DisplayServicesSetBrightness"),
      unsafeBitCast(sym, to: Setter.self)(display, Float(value)) == 0
    else { throw bridgeError("Brightness control unavailable for this display") }
  }
  func state() async -> [String: Any] {
    await [
      "volume": volume().map { $0 as Any } ?? NSNull(),
      "muted": muted().map { $0 as Any } ?? NSNull(),
      "brightness": brightness().map { $0 as Any } ?? NSNull(), "input_devices": devices(true),
      "output_devices": devices(false), "input_device": String(defaultDevice(true)),
      "output_device": String(defaultDevice(false)),
    ]
  }
}
