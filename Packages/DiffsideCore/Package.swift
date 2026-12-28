// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "DiffsideCore",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "DiffsideCore", targets: ["DiffsideCore"]),
    .library(name: "DiffsideReview", targets: ["DiffsideReview"]),
  ],
  targets: [
    .target(name: "DiffsideCore"),
    .target(name: "DiffsideReview"),
    .testTarget(name: "DiffsideReviewTests", dependencies: ["DiffsideReview"]),
  ]
)
