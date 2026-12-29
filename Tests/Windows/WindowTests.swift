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

  @Test("The review toolbar separates modes, actions and discussions")
  func toolbarGroups() async throws {
    try await withReview { checks, window in
      let model = checks.m
      let toolbar = try #require(window.toolbar)
      let frame = window.frame
      defer { window.setFrame(frame, display: true) }
      window.setContentSize(NSSize(width: 940, height: 650))
      for (name, oneSided, showReview) in [
        ("text", false, false), ("added", true, true), ("restored", false, true),
      ] {
        let index = try #require(model.files.firstIndex { $0.oneSided == oneSided })
        model.select(index)
        try await checks.waitFor { model.selection == index && model.pending == nil }
        model.discussions.visible = showReview
        let pixels = try await checks.snap(name, window)
        let png = try #require(pixels.representation(using: .png, properties: [:]))
        Attachment.record(Array(png), named: "toolbar-\(name).png")
        try checkToolbar(toolbar, hasPicker: !oneSided)
      }
    }
  }

  private func checkToolbar(_ toolbar: NSToolbar, hasPicker: Bool) throws {
    let items = try #require(toolbar.visibleItems)
    #expect(items.last?.toolTip == String(localized: "Ревью  ⌥⌘R"))
    if #available(macOS 26, *) {
      let frames = items.compactMap(\.view).map { $0.convert($0.bounds, to: nil) }
      let actions = Array(frames.suffix(4))
      try #require(actions.count == 4)
      let buttonGap = actions[1].minX - actions[0].maxX
      #expect(actions[3].minX - actions[2].maxX > buttonGap)
      if hasPicker {
        let picker = try #require(frames.dropLast(4).last)
        #expect(actions[0].minX - picker.maxX > buttonGap)
      } else {
        #expect(toolbar.items.count { $0.itemIdentifier == .space } == 1)
      }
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

  @Test("Narrow comparison labels at original and reduced resolution")
  func previewEvidence() async throws {
    try await withReview(previews: true) { checks, window in
      let model = checks.m
      let size = window.frame
      defer { window.setFrame(size, display: true) }
      window.setContentSize(NSSize(width: 940, height: 650))
      model.imageMode = .difference
      try await checks.waitFor { !model.busy && model.files.count == 2 }
      for (name, reduced) in [("Original", false), ("Preview", true)] {
        let index = try #require(model.files.firstIndex { $0.path == "\(name).png" })
        model.select(index)
        try await checks.waitFor {
          model.selection == index && model.pending == nil && model.picture.pair?.reduced == reduced
            && model.picture.difference != nil && window.isKeyWindow
        }
        #expect(model.picture.difference?.changed == (reduced ? 0 : 1))
        model.picture.actualSize = true
        let pixels = try await checks.snap("labels-\(name)", window)
        try checkToolbar(#require(window.toolbar), hasPicker: true)
        let png = try #require(pixels.representation(using: .png, properties: [:]))
        let language = try #require(Bundle.main.preferredLocalizations.first)
        Attachment.record(Array(png), named: "labels-\(language)-\(name).png")
      }
    }
  }

  @Test("Command-T and Command-W use the real menu equivalents")
  func keyboard() async throws {
    try await withReview { _, window in
      try await checkShortcuts(window)
    }
  }

  private func withReview(
    welcome: Bool = false, previews: Bool = false,
    _ body: (WindowChecks, NSWindow) async throws -> Void
  ) async throws {
    let fixture = try await Task.detached {
      guard previews else { return try Fixtures("windows") }
      let sample = try Fixtures()
      do {
        for width in [640, 4096] {
          for (name, red) in [("before", UInt8(0)), ("after", UInt8(1))] {
            try Fixtures.pixelSample(width, red: red).write(
              to: sample.folder.appendingPathComponent("\(name)-\(width).png"))
          }
        }
        try sample.run("previews")
        return sample
      } catch {
        sample.remove()
        throw error
      }
    }.value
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
      if !welcome && !previews { _ = try await checks.workspace() }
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
