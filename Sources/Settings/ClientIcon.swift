import DiffsideCore
import AppKit
import SwiftUI

// Resolve only known local bundles. MCP icon URLs and paths supplied by the agent are never loaded.
struct ClientIcon: View {
  let client: MCPClient
  let size: CGFloat
  var application: URL? = nil

  @MainActor private static var icons = [MCPClient: NSImage]()

  private var image: NSImage? {
    // Claude Code and Desktop can share the installed Claude artwork.
    let product: MCPClient = client == .claudeCode ? .desktop : client
    if let cached = Self.icons[product] { return cached }
    guard
      let url = application
        ?? product.bundleID.flatMap({
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }), url.isFileURL, !url.pathComponents.contains(".Trash"),
      FileManager.default.fileExists(atPath: url.path)
    else { return nil }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    Self.icons[product] = icon
    return icon
  }

  private var tint: Color {
    switch client {
    case .claudeCode, .desktop: Color(red: 0.82, green: 0.37, blue: 0.23)
    case .copilot: .indigo
    case .gemini, .code, .insiders: .blue
    default: .teal
    }
  }

  private var glyph: String {
    switch client {
    case .codex, .code, .insiders: "chevron.left.forwardslash.chevron.right"
    case .gemini: "sparkles"
    case .copilot: "eyeglasses"
    default: "terminal"
    }
  }

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high)
      } else {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(tint.gradient)
          .overlay(
            Image(systemName: glyph).font(.system(size: size * 0.48, weight: .semibold))
              .foregroundStyle(.white)
          )
          .padding(size / 16)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
