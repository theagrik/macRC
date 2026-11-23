import Darwin
import Foundation

struct BridgeError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
func bridgeError(_ message: String) -> BridgeError { BridgeError(message: message) }

// Length-bounded newline JSON. All peers must belong to this login user.
final class UnixJSON {
  static func address(_ path: String) throws -> sockaddr_un {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
      throw bridgeError("Socket path too long")
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { dest in
      bytes.withUnsafeBytes { src in dest.copyBytes(from: src) }
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return addr
  }
  static func connect(_ path: String, body: [String: Any]) throws -> [String: Any] {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw bridgeError("Cannot open socket") }
    defer { close(fd) }
    var timeout = timeval(tv_sec: 4, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var addr = try address(path)
    let result = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else { throw bridgeError("Daemon is unavailable") }
    try send(fd, body)
    let response = try read(fd)
    guard response["ok"] as? Bool == true else {
      throw bridgeError(response["error"] as? String ?? "Operation failed")
    }
    return response["data"] as? [String: Any] ?? [:]
  }
  static func send(_ fd: Int32, _ body: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: body)
    data.append(10)
    var noSignal: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    try data.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
        guard n > 0 else { throw bridgeError("Socket write failed") }
        offset += n
      }
    }
  }
  static func read(_ fd: Int32) throws -> [String: Any] {
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: 4096)
    while data.count < 65536 {
      let n = Darwin.read(fd, &bytes, bytes.count)
      guard n > 0 else { throw bridgeError("Socket closed") }
      if let end = bytes[..<n].firstIndex(of: 10) {
        data.append(contentsOf: bytes[..<end])
        break
      }
      data.append(contentsOf: bytes[..<n])
    }
    guard data.count < 65536,
      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw bridgeError("Invalid IPC frame") }
    return obj
  }
}
final class IPCServer {
  private var fd: Int32 = -1
  let path: String
  init(path: String) { self.path = path }
  func start(handler: @escaping ([String: Any], @escaping ([String: Any]) -> Void) -> Void) throws {
    if FileManager.default.fileExists(atPath: path) {
      let probe = socket(AF_UNIX, SOCK_STREAM, 0)
      defer { close(probe) }
      var a = try UnixJSON.address(path)
      let live = withUnsafePointer(to: &a) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
        }
      }
      guard !live else { throw bridgeError("Another macRC bridge is running") }
      var st = stat()
      guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else {
        throw bridgeError("Socket path is occupied")
      }
      unlink(path)
    }
    fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw bridgeError("Socket failed") }
    var addr = try UnixJSON.address(path)
    let result = withUnsafePointer(to: &addr) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
      close(fd)
      fd = -1
      throw bridgeError("Cannot bind bridge socket")
    }
    let listener = fd
    DispatchQueue.global(qos: .userInteractive).async {
      while true {
        let client = accept(listener, nil, nil)
        if client < 0 { return }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
          close(client)
          continue
        }
        DispatchQueue.global(qos: .userInteractive).async {
          var timeout = timeval(tv_sec: 5, tv_usec: 0)
          setsockopt(
            client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
          do {
            let body = try UnixJSON.read(client)
            handler(body) { response in
              try? UnixJSON.send(client, response)
              close(client)
            }
          } catch {
            try? UnixJSON.send(client, ["ok": false, "error": error.localizedDescription])
            close(client)
          }
        }
      }
    }
  }
  func stop() {
    if fd >= 0 {
      shutdown(fd, SHUT_RDWR)
      close(fd)
      fd = -1
      unlink(path)
    }
  }
  deinit { stop() }
}
