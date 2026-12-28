import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
  func checkTabBackground(_ pixels: NSBitmapImageRep, in window: NSWindow, first: Bool) throws {
    let scale = CGFloat(pixels.pixelsHigh) / window.frame.height
    let toolbarHeight = window.frame.height - window.contentLayoutRect.maxY
    func contrast(at y: CGFloat) throws -> CGFloat {
      func brightness(_ quarter: Int) throws -> CGFloat {
        guard
          let color = pixels.colorAt(x: quarter * pixels.pixelsWide / 4, y: Int(y * scale))?
            .usingColorSpace(.sRGB)
        else { throw Problem("Missing tab background pixel") }
        return color.brightnessComponent
      }
      return try brightness(1) - brightness(3)
    }
    let toolbar = try abs(contrast(at: 3))
    let strip = try contrast(at: toolbarHeight + 3) * (first ? 1 : -1)
    print("Toolbar height and contrast", toolbarHeight, toolbar, "tab contrast", strip)
    try check(strip > 0.01 && toolbar < strip / 2, "tab highlight stays below the toolbar")
  }

  func tabTests(_ w: NSWindow, demo: String) async throws {
    func fileTable(in view: NSView) -> NSTableView? {
      if let table = view as? NSTableView, table.tableColumns.first?.identifier.rawValue == "file" {
        return table
      }
      for child in view.subviews { if let table = fileTable(in: child) { return table } }
      return nil
    }
    func header(_ name: String) async throws {
      await pause(350)
      guard let view = w.contentView?.superview else { throw Problem("Missing window frame") }
      let rect = NSRect(
        x: 0, y: view.isFlipped ? 0 : view.bounds.height - 120, width: view.bounds.width,
        height: 120)
      guard let pixels = view.bitmapImageRepForCachingDisplay(in: rect) else { throw Problem(name) }
      w.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: rect, to: pixels)
      }
      let url = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
        name + ".png")
      if recording { try pixels.representation(using: .png, properties: [:])?.write(to: url) }
      if name == "toolbar-three" {
        let scale = CGFloat(pixels.pixelsWide) / rect.width
        let tab = (rect.width - 34) / 3
        let mid = w.frame.height - w.contentLayoutRect.maxY + 16
        func brightness(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
          guard
            let pixel = pixels.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
          else { throw Problem("Missing tab pixel") }
          return pixel.brightnessComponent
        }
        for edge in [tab, tab * 2, tab * 3] {
          let a = try brightness(edge - 0.5, mid)
          let b = try brightness(edge - 5, mid)
          let c = try brightness(edge - 5, mid - 5)
          try check(abs(b - c) < 0.01, "no horizontal separator through tab title")
          if edge == tab * 3 {
            try check(abs(a - b) > 0.015, "inactive tab has a trailing separator")
          } else {
            try check(abs(a - b) < 0.01, "selected tab has no adjacent separators")
          }
        }
      }
      let frames = (w.toolbar?.items ?? []).compactMap { item -> NSRect? in
        guard let v = item.view, v.window === w else { return nil }
        return v.convert(v.bounds, to: nil)
      }
      let center = w.frame.width / 2
      let left = frames.filter { $0.minX < 200 && $0.width > 20 }
      let centered = frames.contains { $0.width > 90 && abs($0.midX - center) < 6 }
      let active = ReviewTabs.shared.active
      let base = RefButton(m: active, which: .base, title: active.ref(active.base))
      let target = RefButton(m: active, which: .target, title: active.ref(active.target))
      try check(
        base.spokenTitle == (english ? "Base branch, " : "Базовая ветка, ") + active.ref(active.base)
          && target.spokenTitle == (english ? "Branch to compare, " : "Сравниваемая ветка, ") + active.ref(active.target),
        "accessible branch labels")
      print("Toolbar alignment", name, left.count, centered)
      try check(left.count >= 2 && centered, "left controls and centered branches")
    }
    let board = m.discussions
    let tabs = ReviewTabs.shared
    let originalWidth = m.library.sidebarWidth
    m.library.sidebarWidth = 458
    defer { m.library.sidebarWidth = originalWidth }
    try check(tabs.items.count == 1 && tabs.active === m, "single original workspace")
    board.reset()
    board.visible = false
    guard let long = m.files.firstIndex(where: { $0.added > 95 && !$0.binary }) else {
      throw Problem("The tab fixture needs a text file with more than 95 added lines.")
    }
    m.select(long)
    try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    await pause(250)
    if m.current?.oneSided == true {
      try check(m.patch.rows.allSatisfy { $0.count == 1 }, "single column on added files")
    }
    let oldEditor = m.navigator.canvas!.enclosingScrollView!
    oldEditor.contentView.scroll(to: NSPoint(x: 0, y: 420))
    oldEditor.reflectScrolledClipView(oldEditor.contentView)
    let origin = oldEditor.contentView.bounds.origin.y
    try check(origin > 0, "scrolled original editor")
    let originalPath = m.current?.path
    tabs.newTab(demo)
    let photo = tabs.active
    try await waitFor { !photo.busy && photo.hasPicture && photo.pending == nil }
    try check(
      !photo.showingWelcome && photo.current?.path == "TrailCard.png", "new tab shows a tracked PNG"
    )
    w.setContentSize(NSSize(width: 1360, height: 780))
    let monitor = ThemeMonitor.shared
    let previousStyle = monitor.choices
    defer { monitor.choices = previousStyle }
    monitor.setThemeSync(false)
    monitor.choices.mode = 2
    try await waitFor { w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    photo.imageMode = .sideBySide
    let secondTab = try await snap("images-side", w, delay: 820)
    try checkTabBackground(secondTab, in: w, first: false)
    try await header("toolbar-image")
    try await checkComparisonPicker(in: w, review: photo, count: 3)
    try check(fileTable(in: w.contentView!)?.numberOfRows == photo.rows.count, "image file list")
    photo.columns = .detailOnly
    try await header("toolbar-hidden")
    try check(fileTable(in: w.contentView!) == nil, "file list hidden")
    photo.columns = .all
    try await header("toolbar-reopened")
    let width = fileTable(in: w.contentView!)?.enclosingScrollView?.frame.width ?? 0
    try check(abs(width - 458) < 2, "sidebar width after showing files")
    photo.imageMode = .difference
    try await capture("images-diff", w, delay: 1200)
    if let map = photo.files.firstIndex(where: { $0.path == "TrailMap.png" }),
      let route = photo.files.firstIndex(where: { $0.path == "TrailRoute.swift" }),
      let card = photo.selection
    {
      try check(photo.picture.pair?.width == 1080 && photo.picture.difference != nil, "card diff")
      let cardView = photo.picture
      photo.select(map)
      try await waitFor {
        photo.pending == nil && photo.picture !== cardView && photo.picture.difference != nil
      }
      try check(photo.picture.pair?.width == 1440 && photo.picture.pair?.height == 504, "wide map")
      try await capture("map", w)
      try await imageReviewTests(photo, w)
      photo.select(route)
      try await waitFor {
        photo.pending == nil && photo.navigator.canvas?.drawnRevision == photo.revision
      }
      try check(
        !photo.hasPicture && photo.preview?.patch.contains("Смотровая") == true, "map to code")
      try await capture("route", w)
      photo.select(card)
      try await waitFor { photo.pending == nil && photo.picture.difference != nil }
      try check(photo.picture.pair?.width == 1080 && photo.imageMode == .difference, "back to card")
      try check(
        ImageThreads(photo).pins.isEmpty && ImageThreads(photo).whole.isEmpty,
        "comments stay on the original image")
    }
    let prepared = photo.picture
    photo.imageMode = .wipe
    photo.dividerPosition = 0.62
    try await capture("images-wipe", w, delay: 610)
    tabs.step(-1)
    try await waitFor {
      m.navigator.canvas?.enclosingScrollView?.window === w
        && m.navigator.canvas?.drawnRevision == m.revision
    }
    let firstTab = try await snap("tabs-first", w, delay: 420)
    try checkTabBackground(firstTab, in: w, first: true)
    try await header("toolbar-text")
    try check(fileTable(in: w.contentView!)?.numberOfRows == m.rows.count, "restored file list")
    let actual = m.navigator.canvas?.enclosingScrollView?.contentView.bounds.origin.y ?? -1
    print("Tab restoration", origin, actual)
    try check(
      tabs.active === m && m.current?.path == originalPath && abs(actual - origin) < 2
        && oldEditor === m.navigator.canvas?.enclosingScrollView,
      "restore editor after tab switch")
    monitor.choices.mode = 1
    try await waitFor { w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
    let lightTab = try await snap("tabs-light", w)
    try checkTabBackground(lightTab, in: w, first: true)
    monitor.choices = previousStyle
    m.newComment()
    board.text = "Текст сохраняется в первой вкладке"
    tabs.step(1)
    await pause(250)
    try check(
      tabs.active === photo && !photo.discussions.hasText && photo.imageMode == .wipe
        && photo.dividerPosition == 0.62 && prepared === photo.picture
        && photo.picture.difference != nil, "cached image state independent")
    tabs.activate(m)
    await pause(270)
    try check(
      board.hasText && board.composing != nil && board.visible, "unsent message kept in tab")
    tabs.activate(photo)
    let saved = try JSONDecoder().decode(
      TabSession.self, from: JSONEncoder().encode(tabs.session()))
    let remote = Review(library: m.library)
    var pending = saved.tabs[saved.selected]
    let original = photo.tabTitle
    photo.rename("Проверка карты")
    try check(
      photo.tabTitle == "Проверка карты" && photo.savedTab?.customTitle == photo.tabTitle,
      "custom label persisted")
    photo.rename("")
    try check(photo.tabTitle == original && photo.tabHelp.contains("←"), "restore automatic label")
    pending.scope = DiscussionScope(
      worktree: demo, branch: "main", base: "refs/heads/main",
      target: "refs/remotes/origin/feature/card", commit: "")
    remote.resume = pending
    try check(
      remote.tabTitle.hasSuffix("origin/feature/card")
        && !remote.tabTitle.contains("refs/remotes/"),
      "readable remote branch in a restored tab")
    let domain = "local.diffside.session-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    defaults.set(try JSONEncoder().encode(saved), forKey: "tabSession.v1")
    let relaunch = ReviewTabs(defaults: defaults)
    try check(relaunch.restore(saved), "restore saved tabs")
    try check(
      !relaunch.active.showingWelcome && relaunch.active === relaunch.items[saved.selected],
      "return directly to the selected tab without replaying the tour")
    try await waitFor { relaunch.active.hasPicture && !relaunch.active.busy }
    try check(
      relaunch.items.count == 2 && relaunch.items[0].repo == nil
        && relaunch.active.imageMode == .wipe, "lazy tabs and active picture")
    relaunch.prepareNextTab()
    try await waitFor { relaunch.items[0].preview != nil && relaunch.items[0].pending == nil }
    try check(
      relaunch.active.hasPicture && relaunch.items[0].discussions.inBackground,
      "restore recent work without taking focus")
    relaunch.step(-1)
    try await waitFor {
      !relaunch.active.busy && relaunch.active.pending == nil && relaunch.active.preview != nil
    }
    try check(
      relaunch.active.current?.path == originalPath && relaunch.active.readingPosition != nil,
      "file and bookmark survive relaunch")
    let request = try ReviewTarget.resolve(
      worktree: demo, base: nil, target: nil, mode: nil, commit: nil, path: "TrailCard.png",
      side: nil, line: nil, startLine: nil)
    let agentLaunch = ReviewTabs(defaults: nil)
    agentLaunch.show(request)
    try check(
      agentLaunch.active.showingWelcome && agentLaunch.active.welcomeExit == nil,
      "MCP launch preserves onboarding")
    try await waitFor { agentLaunch.active.hasPicture && !agentLaunch.active.busy }
    agentLaunch.active.stop()
    let returningAgent = ReviewTabs(defaults: defaults)
    returningAgent.show(request)
    try check(!returningAgent.active.showingWelcome, "MCP opens the diff directly on later launches")
    try await waitFor { returningAgent.active.hasPicture && !returningAgent.active.busy }
    returningAgent.active.stop()
    tabs.activate(m)
    tabs.show(request)
    try await waitFor {
      tabs.active === photo && !photo.busy && photo.pending == nil && photo.hasPicture
    }
    try check(
      tabs.items.count == 2 && board.hasText,
      "MCP opens the matching tab and protects the other editor")
    let alt = try ReviewTarget.resolve(
      worktree: demo, base: nil, target: nil, mode: "branch", commit: nil, path: "TrailCard.png",
      side: nil, line: nil, startLine: nil)
    tabs.show(alt)
    try await waitFor { !tabs.active.busy && tabs.active.pending == nil && tabs.active.hasPicture }
    try check(
      tabs.items.count == 3 && tabs.active !== photo && tabs.active.scope == .branch,
      "MCP isolates a different comparison")
    try check(
      tabs.active.current?.path == "TrailCard.png" && photo.current?.path == "TrailCard.png",
      "both tab previews are ready on the same file")
    try check(
      tabs.active.currentVersion == photo.currentVersion,
      "both tab previews represent the same file version")
    tabs.active.mark()
    try check(tabs.active.viewed, "marked in alternate comparison")
    tabs.activate(photo)
    try check(photo.viewed, "newly reviewed files are shared")
    try await header("toolbar-three")
    tabs.newTab()
    let scratch = tabs.active
    try check(m.retainedEditor == nil, "drop inactive editors beyond the cache limit")
    try await capture("tab-empty", w)
    tabs.close(scratch)
    tabs.activate(photo)
    for other in tabs.items where other !== photo && other !== m { tabs.close(other) }
    board.reset()
    try await waitFor { fileTable(in: w.contentView!)?.numberOfRows == photo.rows.count }
    tabs.activate(m)
    try await waitFor { fileTable(in: w.contentView!)?.numberOfRows == m.rows.count }
    tabs.close(m)
    try await waitFor { fileTable(in: w.contentView!)?.numberOfRows == photo.rows.count }
    try check(tabs.items.count == 1 && tabs.active === photo, "closing a tab")
    photo.columns = .detailOnly
    photo.imageMode = .sideBySide
    try await capture("card-side", w, delay: 820)
    photo.imageMode = .difference
    try await capture("card-diff", w, delay: 1050)
    photo.imageMode = .wipe
    photo.dividerPosition = 0.5
    try await capture("card-wipe", w, delay: 460)
    print(
      "Tab isolation, per-file scroll, unsent text, image modes, session restoration and MCP routing passed"
    )
  }
}
