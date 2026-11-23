import Foundation

@MainActor
final class SoCTemperature {
  private let reader = SoCTemperatureReader()
  private var latest: Double?
  private var sampledAt = ContinuousClock.now - .seconds(5)
  private var sampling = false

  func averageCelsius() -> Double? {
    let age = sampledAt.duration(to: .now)
    if !sampling && age >= .seconds(5) {
      sampling = true
      Task { [weak self, reader] in
        let sample = await reader.read()
        self?.latest = sample
        self?.sampledAt = .now
        self?.sampling = false
      }
    }
    return age < .seconds(15) ? latest : nil
  }
}

actor SoCTemperatureReader {
  #if arch(arm64)
  // Apple vendor HID temperature events are undocumented and can be absent.
  // Use dedicated SOC MTR probes when available, then numbered PMU die probes.
  private struct HID {
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Void
    typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    typealias CopyEvent = @convention(c) (CFTypeRef, Int32, Int32, Int64) -> Unmanaged<CFTypeRef>?
    typealias GetFloat = @convention(c) (CFTypeRef, UInt32) -> Double

    let client: CFTypeRef
    let copyServices: CopyServices
    let copyProperty: CopyProperty
    let copyEvent: CopyEvent
    let getFloat: GetFloat

    init?() {
      guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
        return nil
      }
      guard let create = dlsym(library, "IOHIDEventSystemClientCreate"),
        let setMatching = dlsym(library, "IOHIDEventSystemClientSetMatching"),
        let copyServices = dlsym(library, "IOHIDEventSystemClientCopyServices"),
        let copyProperty = dlsym(library, "IOHIDServiceClientCopyProperty"),
        let copyEvent = dlsym(library, "IOHIDServiceClientCopyEvent"),
        let getFloat = dlsym(library, "IOHIDEventGetFloatValue"),
        let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue()
      else {
        dlclose(library)
        return nil
      }
      // Keep IOKit loaded while its private function pointers are in use.
      self.client = client
      self.copyServices = unsafeBitCast(copyServices, to: CopyServices.self)
      self.copyProperty = unsafeBitCast(copyProperty, to: CopyProperty.self)
      self.copyEvent = unsafeBitCast(copyEvent, to: CopyEvent.self)
      self.getFloat = unsafeBitCast(getFloat, to: GetFloat.self)
      let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 0x0005] as CFDictionary
      unsafeBitCast(setMatching, to: SetMatching.self)(client, matching)
    }

    func discover() -> (soc: [CFTypeRef], die: [CFTypeRef]) {
      guard let services = copyServices(client)?.takeRetainedValue() else { return ([], []) }
      var soc: [CFTypeRef] = []
      var die: [CFTypeRef] = []
      for index in 0..<CFArrayGetCount(services) {
        guard let pointer = CFArrayGetValueAtIndex(services, index) else { continue }
        let service = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
        guard let product = copyProperty(service, "Product" as CFString)?.takeRetainedValue()
          as? String else { continue }
        let name = product.lowercased()
        if name.hasPrefix("soc mtr temp") {
          soc.append(service)
        } else if name.hasPrefix("pmu tdie"), Int(name.dropFirst("pmu tdie".count)) != nil {
          die.append(service)
        }
      }
      return (soc, die)
    }

    func celsius(_ sensor: CFTypeRef) -> Double? {
      let temperatureEvent: Int32 = 15
      guard let event = copyEvent(sensor, temperatureEvent, 0, 0)?.takeRetainedValue() else {
        return nil
      }
      let value = getFloat(event, UInt32(temperatureEvent) << 16)
      return value.isFinite && value > 0 && value < 125 ? value : nil
    }
  }

  private var hid: HID?
  private var sensors: (soc: [CFTypeRef], die: [CFTypeRef]) = ([], [])
  private var nextDiscovery = ContinuousClock.now
  #endif

  func read() -> Double? {
    #if arch(arm64)
    if .now >= nextDiscovery {
      if hid == nil { hid = HID() }
      sensors = hid?.discover() ?? ([], [])
      nextDiscovery = .now + .seconds(60)
    }
    guard let hid else { return nil }
    let socReadings = sensors.soc.compactMap(hid.celsius)
    let readings = socReadings.isEmpty ? sensors.die.compactMap(hid.celsius) : socReadings
    guard !readings.isEmpty else { return nil }
    return readings.reduce(0, +) / Double(readings.count)
    #else
    return nil
    #endif
  }
}
