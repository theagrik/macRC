import CryptoKit
import Foundation
import Security

// The probe captures the presented leaf and aborts TLS before sending HTTP.
private final class PairingProbe: NSObject, URLSessionDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var captured: String?
  var fingerprint: String? { lock.withLock { captured } }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    {
      let hash = SHA256.hash(data: SecCertificateCopyData(cert) as Data)
      lock.withLock { captured = hash.map { String(format: "%02x", $0) }.joined() }
    }
    completionHandler(.cancelAuthenticationChallenge, nil)
  }
}

@MainActor
struct PairingHandshake {
  let config: ConnectionConfig

  private func url(_ host: String, _ route: String) throws -> URL {
    var parts = URLComponents()
    parts.scheme = "https"
    parts.host = host
    parts.port = config.port
    parts.path = route
    guard let url = parts.url, url.host != nil else { throw ClientError("Invalid Mac address") }
    return url
  }

  func finish(name: String, onCode: (String) -> Void, confirmed: () -> Bool) async throws -> (String, String, MacNetwork?) {
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 1.5
    settings.timeoutIntervalForResource = 4
    let hosts = [config.primary, config.reserve].filter { !$0.isEmpty }
    var selected: (String, String)?
    for host in hosts {
      let probe = PairingProbe()
      let session = URLSession(configuration: settings, delegate: probe, delegateQueue: nil)
      _ = try? await session.data(from: url(host, "/health"))
      session.invalidateAndCancel()
      try Task.checkCancellation()
      if let fingerprint = probe.fingerprint {
        selected = (host, fingerprint)
        break
      }
    }
    guard let (host, fingerprint) = selected else {
      throw ClientError("Could not reach macRC. Check the Mac address and network.")
    }

    let session = URLSession(configuration: settings, delegate: PinDelegate(fingerprint), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    func exchange(_ route: String, _ body: [String: String]? = nil) async throws -> ([String: Any], Int) {
      var request = URLRequest(url: try url(host, "/api/v1/" + route), timeoutInterval: 4)
      if let body {
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      }
      let (bytes, response) = try await session.data(for: request)
      try Task.checkCancellation()
      guard let http = response as? HTTPURLResponse,
        let data = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
      else { throw ClientError("Invalid Mac pairing response") }
      guard (200...299).contains(http.statusCode) else {
        throw ClientError(data["error"] as? String ?? "Mac pairing failed")
      }
      return (data, http.statusCode)
    }

    var random = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
      throw ClientError("Could not generate a pairing nonce")
    }
    let nonce = random.map { String(format: "%02x", $0) }.joined()
    let commitment = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    let (start, _) = try await exchange("pair", [
      "name": name, "os": "ios", "identifier": config.identifier, "commitment": commitment,
    ])
    guard start["status"] as? String == "committed", let id = start["id"] as? String,
      id.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    else { throw ClientError("Update macRC on your Mac to use automatic pairing") }

    let digest = SHA256.hash(data: Data("macrc-pair-v1:\(fingerprint):\(id):\(nonce)".utf8))
    let number = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    onCode(String(format: "%06u", number % 1_000_000))
    _ = try await exchange("pair/\(id)/verify", ["nonce": nonce])
    for _ in 0..<115 {
      try await Task.sleep(nanoseconds: 1_000_000_000)
      guard confirmed() else { continue }
      let (data, status) = try await exchange("pair/\(id)")
      if status == 200, let token = data["token"] as? String, !token.isEmpty {
        let network = data["network"].flatMap { value -> MacNetwork? in
          guard let bytes = try? JSONSerialization.data(withJSONObject: value) else { return nil }
          return try? JSONDecoder().decode(MacNetwork.self, from: bytes)
        }
        return (token, fingerprint, network)
      }
    }
    throw ClientError("Pairing expired")
  }
}
