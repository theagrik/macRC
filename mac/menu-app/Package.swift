// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "macRCMenu", platforms: [.macOS(.v13)], products: [.executable(name: "macRCMenu", targets: ["macRCMenu"])], targets: [.executableTarget(name: "macRCMenu", linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("CoreAudio"), .linkedFramework("IOKit"), .linkedFramework("Security"), .linkedFramework("Carbon")])])
