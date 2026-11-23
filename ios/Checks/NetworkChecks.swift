import CryptoKit
import Foundation
import Security

@testable import MacRCNetwork

private final class TrustSpace: URLProtectionSpace, @unchecked Sendable {
  let fixtureTrust: SecTrust
  init(_ trust: SecTrust) {
    fixtureTrust = trust
    super.init(
      host: "fixture", port: 8443, protocol: "https", realm: nil,
      authenticationMethod: NSURLAuthenticationMethodServerTrust)
  }
  required init?(coder: NSCoder) { fatalError("not used") }
  override var serverTrust: SecTrust? { fixtureTrust }
}
private final class Sender: NSObject, URLAuthenticationChallengeSender {
  func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
  func cancel(_ challenge: URLAuthenticationChallenge) {}
  func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
  func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
}
private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
  if !condition() { throw ClientError(message) }
}
@main struct NetworkChecks {
  @MainActor static func main() async throws {
    let pem = try String(
      contentsOf: Bundle.module.url(forResource: "mac-cert", withExtension: "pem")!)
    let bytes = Data(
      base64Encoded: pem.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
        .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "").filter { !$0.isWhitespace }
    )!
    let cert = SecCertificateCreateWithData(nil, bytes as CFData)!
    var trust: SecTrust?
    try require(
      SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
      "Cannot create fixture trust")
    let challenge = URLAuthenticationChallenge(
      protectionSpace: TrustSpace(trust!), proposedCredential: nil, previousFailureCount: 0,
      failureResponse: nil, error: nil, sender: Sender())
    let pin = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    var accepted = false
    PinDelegate(pin).urlSession(.shared, didReceive: challenge) { disposition, credential in
      accepted = disposition == .useCredential && credential != nil
    }
    try require(accepted, "Matching certificate rejected")
    var rejected = false
    PinDelegate(String(repeating: "0", count: 64)).urlSession(.shared, didReceive: challenge) {
      disposition, credential in
      rejected = disposition == .cancelAuthenticationChallenge && credential == nil
    }
    try require(rejected, "Mismatched certificate accepted")
    let data = Data(
      """
      {"system":{},"hardware":{"status":"locked"},"quotas":[{"provider":"codex","available":true,"source":"fixture","updated_at":"2026-11-11T01:00:00.123456789Z","five_hour":{"used_percent":25,"remaining_percent":75,"resets_at":"2026-11-11T06:00:00Z"},"weekly":null,"estimated":false},{"provider":"antigravity","available":false,"source":"","updated_at":"0001-01-01T00:00:00Z","five_hour":null,"weekly":null,"estimated":false,"triggering":false}]}
      """.utf8)
    let state = try macDecoder().decode(MacState.self, from: data)
    try require(
      state.hardware.status == "locked" && state.system.battery_percent == nil
        && state.system.soc_temperature_celsius == nil,
      "Unknown state fields were invented")
    try require(
      state.quotas[0].weekly == nil && state.quotas[0].five_hour?.remaining_percent == 75
        && state.quotas[0].five_hour?.resets_at != nil, "Quota window/timestamp decode failed")
    try require(
      state.quotas.count == 2 && !state.quotas[1].available,
      "Initial unavailable quota did not decode")
    print(
      "PASS: Swift certificate pin match/rejection, fractional RFC3339 dates, nullable metrics and quota windows"
    )
    let withTemperature = try macDecoder().decode(
      SystemState.self, from: Data(#"{"thermal":"nominal","soc_temperature_celsius":37.5}"#.utf8))
    try require(withTemperature.thermal == "nominal" && withTemperature.soc_temperature_celsius == 37.5,
      "SoC temperature decode failed")
    let grouped = Data("""
      {"provider":"antigravity","available":true,"source":"fixture","updated_at":"2026-11-11T00:00:00Z","five_hour":null,"weekly":null,"estimated":false,"groups":[{"name":"Gemini 4 Argon","five_hour":null,"weekly":{"used_percent":0.16,"remaining_percent":99.84,"resets_at":"2026-11-17T00:00:00Z","reset_estimated":true}}]}
      """.utf8)
    let quota = try macDecoder().decode(Quota.self, from: grouped)
    try require(quota.groups?.first?.five_hour == nil && quota.groups?.first?.weekly?.reset_estimated == true && quota.groups?.first?.weekly?.remaining_percent == 99.84, "Model group quota decode failed")
    print("PASS: separate model groups and approximate reset timestamps")
    try await TransportChecks.run()
  }
}
