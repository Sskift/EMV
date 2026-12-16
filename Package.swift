// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "EMV",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "EMV", targets: ["EMV"])],
  targets: [
    .target(name: "VoiceCore"),
    .executableTarget(name: "EMV", dependencies: ["VoiceCore"]),
    .executableTarget(name: "Checks", dependencies: ["VoiceCore"], path: "Tests/VoiceCoreTests"),
  ])
