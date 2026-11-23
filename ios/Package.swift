// swift-tools-version: 5.9
import PackageDescription

// Host-side verification of the shared networking code; no app/hardware is launched.
// The iOS app and widget targets are defined in project.yml.
let package = Package(
  name: "MacRCNetwork", platforms: [.macOS(.v13), .iOS(.v17)],
  products: [
    .library(name: "MacRCNetwork", targets: ["MacRCNetwork"]),
    .executable(name: "NetworkChecks", targets: ["NetworkChecks"]),
  ],
  targets: [
    .target(
      name: "MacRCNetwork", path: "macRC/Network",
      swiftSettings: [.unsafeFlags(["-enable-testing"])]),
    .executableTarget(
      name: "NetworkChecks", dependencies: ["MacRCNetwork"], path: "Checks",
      resources: [.copy("mac-cert.pem")]),
  ])
