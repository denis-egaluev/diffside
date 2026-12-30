// swift-tools-version: 6.2.3
import PackageDescription

let package = Package(
  name: "SwiftMCP",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(path: "../../Packages/DiffsideCore"),
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
  ],
  targets: [
    .executableTarget(
      name: "Baseline", dependencies: ["DiffsideCore"], path: "Baseline",
      swiftSettings: [.define("UI_TEST")]),
    .executableTarget(
      name: "Prototype",
      dependencies: ["DiffsideCore", .product(name: "MCP", package: "swift-sdk")],
      path: "Prototype", swiftSettings: [.define("UI_TEST"), .defaultIsolation(MainActor.self)]),
    .testTarget(
      name: "Checks", dependencies: ["DiffsideCore"], path: "Checks", exclude: ["fixtures.sh"]),
  ]
)
