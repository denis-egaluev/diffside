import AppKit
import Testing
@testable import DiffsideHarness

// These checks share the host window and first responder. Each starts a new review.
@MainActor
@Suite(.serialized)
struct WindowTests {
  @Test("Welcome, tour playback, keyboard controls and replay")
  func welcome() async throws {
    try await withReview(welcome: true) { checks, _ in
      try await checks.onboarding()
    }
  }

  @Test("File navigation, filters, settings and editor layout")
  func editor() async throws {
    try await withReview { checks, window in
      try await checks.editor(window)
    }
  }

  @Test("Line selection, private drafts, MCP replies and resolution")
  func discussions() async throws {
    try await withReview { checks, window in
      try await checks.discussions(window)
    }
  }

  @Test("Tab restoration, image comparisons, pins and MCP routing")
  func tabs() async throws {
    let images = try await Task.detached { try Fixtures("images") }.value
    defer { images.remove() }
    try await withReview { checks, window in
      try await checks.tabTests(window, demo: images.folder.appendingPathComponent("Trails").path)
      #expect(ReviewTabs.shared.active.hasPicture)
    }
  }

  @Test("Copy the worktree path of the clicked tab without selecting it")
  func copyWorktreePath() async throws {
    let fixture = try await Task.detached { try Fixtures("worktrees") }.value
    defer { fixture.remove() }
    let main = fixture.folder.appendingPathComponent("repo").path
    let linked = fixture.folder.appendingPathComponent("linked worktree").path
    let pasteboard = NSPasteboard(name: .init("Diffside-" + UUID().uuidString))
    defer { pasteboard.releaseGlobally() }

    let tabs = ReviewTabs(defaults: nil)
    defer { tabs.items.forEach { $0.stop() } }
    let first = tabs.active
    first.open(main)
    try await WindowChecks(m: first).waitFor { !first.busy && first.current != nil }
    try #require(first.repo?.info.path == main)

    tabs.newTab(linked)
    let second = tabs.active
    try #require(first !== second)
    try await WindowChecks(m: second).waitFor { !second.busy && second.repo != nil }
    try #require(second.repo?.info.path == linked)

    first.copyWorktreePath(to: pasteboard)
    #expect(pasteboard.string(forType: .string) == main)
    #expect(tabs.active === second)
    second.copyWorktreePath(to: pasteboard)
    #expect(pasteboard.string(forType: .string) == linked)

    tabs.newTab()
    try #require(tabs.active.isBlank)
    tabs.active.copyWorktreePath(to: pasteboard)
    #expect(pasteboard.string(forType: .string) == linked)
  }

  @Test("Background Git refresh preserves the active review")
  func refresh() async throws {
    try await WindowChecks(m: Review()).refreshTests()
  }

  @Test("Command-T and Command-W use the real menu equivalents")
  func keyboard() async throws {
    try await withReview { _, window in
      try await checkShortcuts(window)
    }
  }

  private func withReview(
    welcome: Bool = false,
    _ body: (WindowChecks, NSWindow) async throws -> Void
  ) async throws {
    let fixture = try await Task.detached { try Fixtures("windows") }.value
    defer { fixture.remove() }
    let window = try #require(NSApp.windows.first { $0.identifier?.rawValue == "diffside" })
    window.collectionBehavior.insert(.moveToActiveSpace)
    window.makeKeyAndOrderFront(nil)
    try await activateTestHost()
    let tabs = ReviewTabs.shared
    let style = ThemeMonitor.shared.choices
    defer {
      tabs.items.forEach { $0.stop() }
      ThemeMonitor.shared.choices = style
    }
    tabs.resetForChecks(welcome: welcome)
    let checks = WindowChecks(m: tabs.active)
    checks.m.open(fixture.folder.appendingPathComponent("work").path)
    do {
      if !welcome { _ = try await checks.workspace() }
      try await body(checks, window)
    } catch {
      if let pixels = try? await checks.snap("failure", window, delay: 0),
        let png = pixels.representation(using: .png, properties: [:])
      {
        Attachment.record(Array(png), named: "failure.png")
      }
      throw error
    }
  }

  private func checkShortcuts(_ window: NSWindow) async throws {
    let tabs = ReviewTabs.shared
    // Exercise the real key equivalents with a known layout, independent of the current input source.
    func key(_ character: String, _ keyCode: UInt16) throws -> NSEvent {
      try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: keyCode))
    }

    try await activateTestHost()
    window.makeKeyAndOrderFront(nil)
    let original = tabs.active
    let menu = try #require(NSApp.mainMenu)
    // AppKit normally asks the delegate for the latest SwiftUI commands when opening a menu.
    for submenu in menu.items.compactMap(\.submenu) {
      submenu.delegate?.menuNeedsUpdate?(submenu)
    }
    let newTabEvent = try key("t", 17)
    try #require(menu.performKeyEquivalent(with: newTabEvent))
    try #require(tabs.items.count == 2 && tabs.active !== original)
    NSApp.sendEvent(try key("w", 13))
    #expect(tabs.items.count == 1 && tabs.active === original)
  }
}
