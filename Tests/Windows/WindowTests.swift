import AppKit
import Testing
@testable import DiffsideHarness

// These checks share the host window and first responder. Each starts a new review.
@MainActor
@Suite(.serialized)
struct WindowTests {
  @Test("Welcome, tour playback, keyboard controls and replay")
  func welcome() async throws {
    try await withReview(.welcomeWithRepository) { checks, _ in
      try await checks.onboarding()
    }
  }

  @Test("Navigate the welcome tour with its buttons and the left arrow")
  func tourControls() async throws {
    try await withReview(.firstLaunch) { checks, window in
      let controls = WindowControls(checks: checks, window: window)
      try await controls.checkWelcomeButtons()
      try await controls.click("welcome.tour")
      try await controls.waitFor("tour.title.compare")
      try await controls.click("tour.next")
      try await controls.waitFor("tour.title.progress", replacing: "tour.title.compare")
      try await controls.key("\u{f702}", code: 123)
      try await controls.waitFor("tour.title.compare", replacing: "tour.title.progress")
    }
  }

  @Test("Dismiss the welcome screen and open and close a tab without closing the window")
  func tabControls() async throws {
    try await withReview(.firstLaunch) { checks, window in
      let controls = WindowControls(checks: checks, window: window)
      try await controls.skipWelcome()
      try await controls.click("toolbar.newTab")
      try await controls.waitFor("tabs.add", replacing: "toolbar.newTab")
      try await controls.closeSelectedTab()
      try await controls.waitFor("toolbar.newTab", replacing: "tabs.add")
      #expect(window.isVisible && ReviewTabs.shared.active === checks.m)
    }
  }

  @Test("A private file comment survives opening another tab")
  func draftAcrossTabs() async throws {
    try await withReview(.welcomeWithRepository) { checks, window in
      let controls = WindowControls(checks: checks, window: window)
      try await controls.skipWelcome()
      try await checks.waitFor { checks.m.current != nil && checks.m.pending == nil }
      let file = try #require(checks.m.current?.path)
      try await controls.click("file.next")
      try await checks.waitFor { checks.m.current?.path != file && checks.m.pending == nil }
      let selected = try #require(checks.m.current?.path)
      try await controls.click("file.comment")
      try await controls.focusEditor()
      try await controls.key("7", code: 26)
      try await checks.waitFor { controls.editor?.string == "7" && checks.m.discussions.text == "7" }

      try await controls.click("toolbar.newTab")
      try await controls.waitFor("tabs.add")
      try await checks.waitFor { controls.editor == nil }
      try await controls.closeSelectedTab()
      try await controls.waitFor("toolbar.newTab", replacing: "tabs.add")
      try await checks.waitFor { controls.editor?.string == "7" }
      #expect(ReviewTabs.shared.active === checks.m && checks.m.current?.path == selected)
      try await controls.focusEditor()
      try await controls.key("\u{7f}", code: 51)
      try await checks.waitFor { controls.editor?.string == "" && checks.m.discussions.text.isEmpty }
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

  @Test("Changed Since Review keeps opened files, skips new files and advances on review")
  func changedSinceReview() async throws {
    try await withReview { checks, window in
      let m = checks.m
      let root = try #require(m.repo?.git.root)
      let paths = ["Sources/Review/Article.swift", "Sources/Review/Author.swift"]
      let original = try Data(contentsOf: root.appendingPathComponent(paths[0]))
      @MainActor func open(_ path: String) async throws {
        let i = try #require(m.files.firstIndex { $0.path == path })
        m.select(i)
        try await checks.waitFor { m.selection == i && m.pending == nil }
      }
      @MainActor func visible() -> [String] { m.visible.map { m.files[$0].path } }
      for path in paths + ["Tests/Reader.swift"] {
        try await open(path)
        m.mark()
      }
      let frame = window.frame
      let width = m.library.sidebarWidth
      defer {
        m.library.sidebarWidth = width
        window.setFrame(frame, display: true)
      }
      m.library.sidebarWidth = 245
      window.setContentSize(NSSize(width: 940, height: 625))
      let scroll = try #require(m.fileTable?.enclosingScrollView)
      try await checks.waitFor { scroll.bounds.width == 245 }
      let unfilteredHeight = scroll.bounds.height
      let compare = try #require(
        NSApp.mainMenu?.item(withTitle: String(localized: "Сравнение"))?.submenu)
      compare.delegate?.menuNeedsUpdate?(compare)
      let sources = try #require(
        compare.item(withTitle: String(localized: "Состав сравнения"))?.submenu)
      sources.delegate?.menuNeedsUpdate?(sources)
      #expect(sources.items.contains { $0.title == String(localized: "Только коммиты ветки") })
      let filters = try #require(
        compare.item(withTitle: String(localized: "Фильтры файлов"))?.submenu)
      filters.delegate?.menuNeedsUpdate?(filters)
      let changedTitle = String(localized: "Изменились после просмотра")
      let changed = try #require(filters.items.firstIndex {
        $0.title.trimmingCharacters(in: .whitespaces) == changedTitle + " · 0"
      })
      filters.performActionForItem(at: changed)
      try await checks.waitFor { m.reviewFilter == .changed }
      #expect(m.visible.isEmpty && m.hasFileFilters)
      for path in paths {
        let edit = String(decoding: original, as: UTF8.self).replacingOccurrences(of: "12", with: "15")
        try Data(edit.utf8).write(to: root.appendingPathComponent(path))
      }
      try Data("struct New {}\n".utf8).write(to: root.appendingPathComponent("New.swift"))
      await m.checkForChanges()
      #expect(visible() == paths)
      #expect(m.count(for: .all) == 6)
      #expect(m.count(for: .unreviewed) == 5)
      #expect(m.count(for: .changed) == 2)
      #expect(m.count(for: .neverReviewed) == 3)
      try await open(paths[0])
      #expect(visible() == paths)
      #expect(m.progressByFolder["Sources/Review/"]?.viewed == 0)
      let pixels = try await checks.snap("changed-since-review", window)
      #expect(scroll.bounds.height == unfilteredHeight, "A filter must not add a row above the file list")
      let png = try #require(pixels.representation(using: .png, properties: [:]))
      let language = try #require(Bundle.main.preferredLocalizations.first)
      Attachment.record(Array(png), named: "changed-since-review-\(language).png")
      m.filter = "author"
      #expect(visible() == [paths[1]])
      #expect(m.count(for: .unreviewed) == 1 && m.count(for: .neverReviewed) == 0)
      m.filter = ""
      m.chooseReviewFilter(.unreviewed)
      #expect(visible().count == 5 && Set(paths).isSubset(of: visible()))
      m.chooseReviewFilter(.neverReviewed)
      try await checks.waitFor { m.selection == m.visible.first && m.pending == nil }
      #expect(Set(visible()) == ["New.swift", "Sources/Views/Sidebar.swift", "Tests/Scroll.swift"])
      try await checks.capture("never-reviewed", window)
      m.chooseReviewFilter(.changed)
      try await checks.waitFor { m.current?.path == paths[0] && m.pending == nil }
      m.mark()
      try await checks.waitFor { m.current?.path == paths[1] && m.pending == nil }
      #expect(visible() == [paths[1]])
      #expect(m.progressByFolder["Sources/Review/"]?.viewed == 1)
      try original.write(to: root.appendingPathComponent(paths[1]))
      m.refresh()
      try await checks.waitFor { !m.busy && m.pending == nil }
      #expect(m.reviewFilter == .changed && m.visible.isEmpty && m.viewed)
      try await checks.capture("changed-since-review-empty", window)
      try original.write(to: root.appendingPathComponent(paths[0]))
      await m.checkForChanges()
      #expect(visible() == [paths[0]])
      m.resetFileFilters()
      #expect(!m.hasFileFilters && m.visible.count == m.files.count)
    }
  }

  @Test("A changed untracked replacement stays selected instead of the deletion at the same path")
  func reviewReplacement() async throws {
    try await withReview { checks, _ in
      let m = checks.m
      let git = try #require(m.repo?.git)
      let path = "Sources/Review/Article.swift"
      _ = try git.run(["rm", "--cached", "--", path])
      m.setScope(.local)
      try await checks.waitFor { !m.busy && m.pending == nil }
      let replacement = try #require(m.files.firstIndex { $0.path == path && $0.untracked })
      let deletion = try #require(m.files.firstIndex { $0.path == path && $0.status == "D" })
      m.select(replacement)
      try await checks.waitFor { m.selection == replacement && m.pending == nil }
      m.mark()
      let tab = try #require(m.savedTab)
      m.chooseReviewFilter(.changed)
      try Data("struct Edited {}\n".utf8).write(to: git.root.appendingPathComponent(path))
      await m.checkForChanges()
      #expect(m.visible == [replacement])
      #expect(m.selection == replacement)
      #expect(m.preview?.patch.contains("Edited") == true)
      m.mark()
      #expect(m.reviewed == [replacement] && !m.reviewed.contains(deletion))
      #expect(m.visible.isEmpty)
      let restored = Review()
      defer { restored.stop() }
      restored.open(git.root.path, restoring: tab)
      try await checks.waitFor { !restored.busy && restored.pending == nil }
      #expect(restored.current?.path == path && restored.current?.untracked == true)
      _ = try git.run(["add", "--", path])
      restored.refresh()
      try await checks.waitFor { !restored.busy && restored.pending == nil }
      #expect(restored.current?.path == path && restored.current?.untracked == false)
    }
  }

  @Test("Review queue and tab filter survive relaunch and stay local to the worktree")
  func reviewQueuePersistence() async throws {
    let fixture = try await Task.detached { try Fixtures("worktrees") }.value
    defer { fixture.remove() }
    let domain = "local.diffside.review-test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let repo = fixture.folder.appendingPathComponent("repo")
    let linked = fixture.folder.appendingPathComponent("linked worktree")
    let name = "Queue.swift"
    let file = repo.appendingPathComponent(name)
    let original = Data("let value = 42\n".utf8)
    try original.write(to: file)
    try original.write(to: linked.appendingPathComponent(name))
    let tabs = ReviewTabs(defaults: defaults)
    let first = tabs.active
    first.open(repo.path)
    let checks = WindowChecks(m: first)
    try await checks.waitFor { !first.busy && first.pending == nil }
    let i = try #require(first.files.firstIndex { $0.path == name })
    first.select(i)
    try await checks.waitFor { first.pending == nil }
    first.mark()
    first.reviewFilter = .changed
    #expect(first.viewed && first.visible.isEmpty)
    let session = try JSONEncoder().encode(tabs.session())
    first.stop()
    try Data("let value = 43\n".utf8).write(to: file)
    let relaunched = ReviewTabs(defaults: defaults)
    defer { relaunched.items.forEach { $0.stop() } }
    try #require(relaunched.restore(try JSONDecoder().decode(TabSession.self, from: session)))
    let restored = relaunched.active
    try await checks.waitFor { !restored.busy && restored.pending == nil }
    #expect(restored.reviewFilter == .changed && restored.current?.path == name)
    #expect(restored.visible.map { restored.files[$0].path } == [name])
    relaunched.newTab(linked.path)
    let other = relaunched.active
    try await checks.waitFor { !other.busy && other.pending == nil }
    #expect(other.reviewed.isEmpty && other.changedSinceReview.isEmpty)
    other.reviewFilter = .neverReviewed
    #expect(other.visible.map { other.files[$0].path }.contains(name))
    relaunched.activate(restored)
    #expect(restored.reviewFilter == .changed && restored.visible.count == 1)
  }

  @Test("Background Git refresh preserves the active review")
  func refresh() async throws {
    try await WindowChecks(m: Review()).refreshTests()
  }

  @Test("Narrow comparison labels at original and reduced resolution")
  func previewEvidence() async throws {
    try await withReview(.previews) { checks, window in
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

  private enum Start {
    case firstLaunch, welcomeWithRepository, workspace, previews
  }

  private func withReview(
    _ start: Start = .workspace,
    _ body: (WindowChecks, NSWindow) async throws -> Void
  ) async throws {
    let fixture = try await Task.detached { () throws -> Fixtures? in
      guard start != .firstLaunch else { return nil }
      guard start == .previews else { return try Fixtures("windows") }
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
    defer { fixture?.remove() }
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
    tabs.resetForChecks(welcome: start == .firstLaunch || start == .welcomeWithRepository)
    let checks = WindowChecks(m: tabs.active)
    if let fixture { checks.m.open(fixture.folder.appendingPathComponent("work").path) }
    do {
      if start == .workspace { _ = try await checks.workspace() }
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
