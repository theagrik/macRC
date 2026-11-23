import Darwin
import Foundation

enum WakeOnLAN {
  static func send(_ config: ConnectionConfig) throws {
    let interfaces = config.network?.interfaces ?? []
    let macs = Set(interfaces.map(\.mac).filter { !$0.isEmpty })
    guard !macs.isEmpty else { throw ClientError("Pair once to learn this Mac's hardware address") }
    // Personal-team builds do not claim Apple's multicast entitlement. Send only
    // to saved unicast IPv4 addresses; broadcast WoL is deliberately unavailable.
    let broadcasts = Set(interfaces.map(\.broadcast) + ["255.255.255.255"])
    let destinations = Set(interfaces.map(\.ip) + [config.primary, config.reserve]).filter { ip in
      let parts = ip.split(separator: ".").compactMap { UInt8($0) }
      return parts.count == 4 && parts[0] > 0 && parts[0] < 224
        && parts[0] != 127 && parts[3] != 255 && !broadcasts.contains(ip)
    }
    guard !destinations.isEmpty else {
      throw ClientError("No saved unicast IPv4 address for Wake-on-LAN. Wake the Mac manually.")
    }
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard fd >= 0 else { throw ClientError("Cannot open wake socket") }
    defer { close(fd) }
    var sent = false
    for mac in macs {
      let bytes = mac.split(separator: ":").compactMap { UInt8($0, radix: 16) }
      guard bytes.count == 6 else { continue }
      var packet = [UInt8](repeating: 0xff, count: 6)
      for _ in 0..<16 { packet += bytes }
      for destination in destinations {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, destination, &a.sin_addr) == 1 else { continue }
        let result = withUnsafePointer(to: &a) { p in
          p.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
            packet.withUnsafeBytes {
              sendto(
                fd, $0.baseAddress, $0.count, 0, target, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
          }
        }
        if result == packet.count { sent = true }
      }
    }
    if !sent { throw ClientError("No wake packet could be sent") }
  }
}
