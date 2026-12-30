import AppKit
import Testing
@testable import DiffsideHarness

@MainActor
struct WindowControls {
  let checks: WindowChecks
  let window: NSWindow

  // SwiftUI nodes expose individual AppKit accessibility methods without
  // necessarily conforming to the entire NSAccessibilityProtocol.
  private func find(_ matches: (AnyObject) -> Bool) -> AnyObject? {
    func visit(_ node: AnyObject) -> AnyObject? {
      if matches(node) { return node }
      for child in node.accessibilityChildren?() ?? [] {
        if let match = visit(child as AnyObject) { return match }
      }
      return nil
    }
    return visit(window)
  }

  private func element(_ id: String) -> AnyObject? {
    find { $0.accessibilityIdentifier?() == id }
  }

  func toggleUnstaged() async throws {
    let frame = try await checks.stableFrame {
      guard let marker = view(UnstagedToggleMarker.Marker.self) else { return nil }
      return marker.convert(marker.bounds, to: nil)
    }
    try await prepareWindow()
    try checks.click(NSPoint(x: frame.maxX - 18, y: frame.midY), in: window)
  }

  func waitFor(
    _ id: String, replacing previous: String? = nil, file: String = #fileID, line: Int = #line
  ) async throws {
    try await checks.waitFor(file: file, line: line) {
      element(id) != nil && previous.flatMap(element) == nil
    }
  }

  func checkWelcomeButtons() async throws {
    try await waitFor("welcome.tour")
    // Replay appears when the greeting has finished sliding into place.
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let replay = String(localized: "Повторить анимацию")
      try await checks.waitFor {
        find { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == replay } != nil
      }
    }
    #expect(element("welcome.tour")?.accessibilityLabel?() == String(localized: "Посмотреть возможности"))
    #expect(element("welcome.skip")?.accessibilityLabel?() == String(localized: "Открыть репозиторий…"))
  }

  func skipWelcome() async throws {
    try await waitFor("welcome.skip")
    try await key("\u{1b}", code: 53)
    try await waitFor("toolbar.newTab", replacing: "welcome.skip")
    try await checks.waitFor { !checks.m.showingWelcome }
  }

  private func view<T: NSView>(_ type: T.Type, matching: (T) -> Bool = { _ in true }) -> T? {
    func visit(_ view: NSView) -> T? {
      if let match = view as? T, !match.isHiddenOrHasHiddenAncestor,
        !match.visibleRect.isEmpty, matching(match) { return match }
      for child in view.subviews {
        if let match = visit(child) { return match }
      }
      return nil
    }
    return window.contentView.flatMap(visit)
  }

  var editor: NSTextView? {
    view(NSTextView.self) { $0.isEditable && !$0.isFieldEditor }
  }

  func focusEditor() async throws {
    let frame = try await checks.stableFrame {
      guard let text = editor else { return nil }
      return text.convert(text.visibleRect, to: nil)
    }
    let text = try #require(editor)
    try await click(in: frame)
    try await checks.waitFor { window.firstResponder === text }
  }

  func closeSelectedTab() async throws {
    let frame = try await checks.stableFrame {
      guard let marker = view(TabCloseMarker.Marker.self) else { return nil }
      return marker.convert(marker.bounds, to: nil)
    }
    try await click(in: frame)
  }

  func click(_ id: String, file: String = #fileID, line: Int = #line) async throws {
    let frame = try await checks.stableFrame(file: file, line: line) {
      guard let item = element(id), item.accessibilityRole?() == .button,
        item.isAccessibilityEnabled?() == true, let rect = item.accessibilityFrame?() else { return nil }
      return window.convertFromScreen(rect)
    }
    try await click(in: frame)
  }

  private func prepareWindow() async throws {
    if !NSApp.isActive || !window.isKeyWindow {
      try await activateTestHost()
      window.makeKeyAndOrderFront(nil)
    }
    try await checks.waitFor { window.isKeyWindow && NSApp.isActive }
  }

  private func click(in frame: CGRect) async throws {
    try await prepareWindow()
    try checks.click(NSPoint(x: frame.midX, y: frame.midY), in: window)
  }

  func key(_ character: String, code: UInt16) async throws {
    try await prepareWindow()
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: character,
      charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    if let editor, window.firstResponder === editor {
      editor.interpretKeyEvents([event])
    } else {
      NSApp.sendEvent(event)
    }
  }
}
