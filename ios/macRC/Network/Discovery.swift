import Combine
import Foundation

@MainActor
final class Discovery: NSObject, ObservableObject, @preconcurrency NetServiceBrowserDelegate,
  @preconcurrency NetServiceDelegate
{
  struct Host: Identifiable {
    var id: String { address }
    let address: String
    let port: Int
  }
  @Published var hosts: [Host] = []
  private let browser = NetServiceBrowser()
  private var services: [NetService] = []
  func start() {
    browser.delegate = self
    browser.searchForServices(ofType: "_macrc._tcp.", inDomain: "local.")
  }
  func stop() {
    browser.stop()
    services.forEach { $0.stop() }
    services = []
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 3)
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    if let host = sender.hostName, !hosts.contains(where: { $0.address == host }) {
      hosts.append(Host(address: host, port: sender.port))
    }
  }
}
