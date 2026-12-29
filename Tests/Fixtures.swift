import AppKit
import Foundation
import Testing

// A unique worktree and database per test. Nothing depends on the test runner's working directory.
struct Fixtures {
  static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  let folder: URL

  init(_ scenario: String? = nil) throws {
    folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("Diffside-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      if let scenario { try run(scenario) }
    } catch {
      remove()
      throw error
    }
  }

  func remove() { try? FileManager.default.removeItem(at: folder) }

  func run(_ scenario: String) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/bash")
    task.arguments = [Self.tests.appendingPathComponent("fixtures.sh").path, scenario, folder.path]
    task.standardInput = FileHandle.nullDevice
    task.environment = [
      "GIT_PAGER": "cat",
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
    ]
    if let developer = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] {
      task.environment?["DEVELOPER_DIR"] = developer
    }
    try task.run()
    task.waitUntilExit()
    try #require(task.terminationStatus == 0, "Fixture failed: \(scenario)")
  }
}

private final class BundleToken {}

extension Fixtures {
  static func pixelSample(_ width: Int, red: UInt8) throws -> Data {
    let height = width / 2
    let bitmap = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    bitmap.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
    bitmap.setFillColor(red: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
    bitmap.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
    let image = try #require(bitmap.makeImage())
    return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
  }

  static var helper: URL {
    Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("diffside-test-mcp")
  }
}
