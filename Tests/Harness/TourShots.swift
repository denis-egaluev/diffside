import DiffsideCore
import AppKit
import SwiftUI

// Only compiled for the standalone capture build. Use the same editor, gutter, and review
// database as the UI tests. The repository and history here are entirely synthetic.
@MainActor
func runTourShots() async {
  let m = Review.shared
  let board = m.discussions
  func pause(_ ms: Int = 450) async throws { try await Task.sleep(for: .milliseconds(ms)) }
  func wait(_ test: () -> Bool) async throws {
    for _ in 0..<120 {
      if test() { return }
      try await pause(80)
    }
    throw Problem("Demo timed out: \(m.problem ?? m.name)")
  }
  do {
    guard let source = ProcessInfo.processInfo.environment["DIFFSIDE_SAMPLE"],
      source.hasSuffix("/PaperTrail") && source.contains("/.build/preview.")
    else { throw Problem("Missing sample") }
    let language = Bundle.main.preferredLocalizations.first
    guard language == ProcessInfo.processInfo.environment["DIFFSIDE_SAMPLE_LANGUAGE"] else {
      throw Problem("Unexpected launch language: \(language ?? "unknown")")
    }
    let english = language == "en"
    let repo = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
    let base = URL(fileURLWithPath: repo).deletingLastPathComponent()
    let output = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
    guard base.deletingLastPathComponent().path == output.path,
      base.lastPathComponent.hasPrefix("preview.")
    else { throw Problem("Expected a disposable preview directory") }
    let trails = base.appendingPathComponent("Trails").path
    NSApp.appearance = NSAppearance(named: .darkAqua)
    ThemeMonitor.shared.choices = StyleChoices(
      syncTheme: false, syncFont: false, mode: 2,
      dark: EditorTheme(name: "PaperTrail", dark: true), font: EditorFont("SFMono-Regular", 16))
    m.showingWelcome = false
    m.columns = .detailOnly
    try await wait { m.path == repo && !m.busy && m.files.count == 4 && NSApp.mainWindow != nil }
    guard let window = NSApp.mainWindow, let frame = window.contentView?.superview else {
      throw Problem("Missing window")
    }
    window.appearance = NSAppearance(named: .darkAqua)
    window.collectionBehavior.insert(.moveToActiveSpace)
    window.setContentSize(NSSize(width: 864, height: 360))
    window.center()
    window.makeKeyAndOrderFront(nil)
    func choose(_ path: String) async throws {
      guard let index = m.files.firstIndex(where: { $0.path == path }) else { throw Problem(path) }
      m.select(index)
      try await wait {
        m.selection == index && m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision
      }
    }
    var captured = Set<TourPage>()
    var frames = Set<String>()
    func save(_ page: TourPage, _ view: NSView, area: NSRect? = nil, step: String? = nil) throws {
      let name = String(describing: page) + (step.map { "-" + $0 } ?? "")
      let expected = page == .pictures || (page == .tabs && step == nil) ? trails : repo
      guard ReviewTabs.shared.active.path == expected else { throw Problem("Unexpected project") }
      view.layoutSubtreeIfNeeded()
      view.displayIfNeeded()
      let rect = area ?? view.bounds
      guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { throw Problem(name) }
      window.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: rect, to: rep)
      }
      let file = output.appendingPathComponent(name + ".png")
      try rep.representation(using: .png, properties: [:])!.write(to: file)
      if step == nil { captured.insert(page) }
      frames.insert(name)
      print(name, rect, rep.pixelsWide, rep.pixelsHigh)
    }
    try await choose("Sources/ReadingTime.swift")
    m.setSplit(true)
    try await wait {
      m.pending == nil && m.patch.rows.contains { $0.count == 2 }
        && m.navigator.canvas?.drawnRevision == m.revision
    }
    try await pause(500)
    try save(.compare, frame)
    m.setSplit(false)
    let toolbarHeight = window.frame.height - window.contentLayoutRect.maxY
    func workspace(_ page: TourPage, width: CGFloat, height: CGFloat, step: String? = nil) async throws {
      window.setContentSize(NSSize(width: width, height: height + toolbarHeight))
      try await pause(600)
      try save(
        page, frame,
        area: NSRect(x: 0, y: frame.isFlipped ? toolbarHeight : 0, width: width, height: height),
        step: step)
    }
    m.columns = .all
    m.library.sidebarWidth = 315
    m.prefs.tree = true
    m.rebuildList()
    try await choose("Sources/Article.swift")
    m.mark()
    let remaining = ["Sources/ArticleRow.swift", "Sources/ReadingTime.swift", "Tests/TimeTests.swift"]
    for (index, file) in remaining.enumerated() {
      try await choose(file)
      guard m.reviewed.count == index + 1 && !m.viewed else { throw Problem("Unexpected progress") }
      try await workspace(.progress, width: 840, height: 350, step: "step\(index + 1)")
      m.mark()
    }
    guard m.allReviewed else { throw Problem("Incomplete sample review") }
    try await workspace(.progress, width: 840, height: 350)
    m.columns = .detailOnly
    try await choose("Sources/ReadingTime.swift")
    window.setContentSize(NSSize(width: 660, height: 600))
    try await wait { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    try await pause()
    guard let canvas = m.navigator.canvas,
      let a = m.patch.rows.firstIndex(where: { $0.first?.new == 5 }),
      let b = m.patch.rows.firstIndex(where: { $0.first?.new == 6 })
    else { throw Problem("Missing sample lines") }
    let codeArea = canvas.convert(
      NSRect(x: 0, y: canvas.positions[a - 2], width: canvas.bounds.width, height: 288), to: frame)
    try save(.comment, frame, area: codeArea, step: "start")
    guard canvas.beginComment(at: NSPoint(x: 8, y: canvas.positions[a] + 4)) else {
      throw Problem("Cannot start range")
    }
    try save(.comment, frame, area: codeArea, step: "first")
    canvas.dragComment(to: NSPoint(x: 8, y: canvas.positions[b] + 4))
    try save(.comment, frame, area: codeArea, step: "range")
    canvas.endComment()
    board.text = english ? "Can we round the reading time up?" : "Давай округлять время чтения вверх."
    await board.save(asDraft: true)
    guard let draft = board.threads.first, !draft.published else { throw Problem("Missing draft") }
    try await pause()
    try save(.comment, frame, area: codeArea, step: "draft")
    await board.apply(.publish, to: draft)
    guard let review = board.review, let thread = review.threads.first,
      thread.published, thread.anchor.startLine == 5, thread.anchor.line == 6, let first = thread.messages.first
    else { throw Problem("Missing range") }
    try await pause()
    try save(.comment, frame, area: codeArea, step: "published")
    let store = try ReviewStore(url: board.location)
    _ = try store.agentReply(
      review: review.id, id: thread.id, after: first.id,
      body: english
        ? "Done. A 201-word article now shows a 2-minute read."
        : "Исправил расчёт. Теперь 201 слово — это две минуты.",
      agentName: "Atlas",
      clientName: "Codex")
    await board.sync()
    try await pause()
    try save(.comment, frame, area: codeArea)
    board.visible = false
    // Let the same background refresh as in a real review detect the agent's edit.
    let path = URL(fileURLWithPath: repo).appendingPathComponent(thread.anchor.path)
    let code = try String(contentsOf: path, encoding: .utf8)
    let fixed = code.replacingOccurrences(of: "words / 200", with: "(words + 199) / 200")
    guard fixed != code, m.matches(thread.anchor) else {
      throw Problem("Expected the sample calculation")
    }
    try fixed.write(to: path, atomically: true, encoding: .utf8)
    await m.checkForChanges()
    try await wait {
      !m.busy && m.pending == nil && m.current?.path == thread.anchor.path
        && !m.matches(thread.anchor) && m.problem == nil
    }
    guard let answered = board.threads.first(where: { $0.id == thread.id }),
      answered.messages.count == 2 else { throw Problem("Missing sample reply") }
    let comparison = RevisionSheet(m: m, thread: answered)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .dark)
    let sheet = NSWindow(contentViewController: NSHostingController(rootView: comparison))
    sheet.appearance = NSAppearance(named: .darkAqua)
    sheet.center()
    sheet.makeKeyAndOrderFront(nil)
    try await pause(700)
    guard let content = sheet.contentView else { throw Problem("Missing comparison view") }
    let top = content.isFlipped ? 0 : content.bounds.height - 330
    try save(.revision, content, area: NSRect(x: 0, y: top, width: 792, height: 330))
    sheet.orderOut(nil)
    window.makeKeyAndOrderFront(nil)
    await board.apply(.resolve(true), to: answered)
    guard board.error == nil, board.openCount == 0 else { throw Problem("Unresolved sample") }
    board.visible = false
    m.prefs.size = 11
    m.mark()
    m.rename(english ? "Reading Time" : "Время чтения")
    ReviewTabs.shared.newTab(trails)
    let photo = ReviewTabs.shared.active
    photo.columns = .detailOnly
    photo.imageMode = .wipe
    try await wait { photo.path == trails && !photo.busy && photo.files.count == 3 }
    guard let map = photo.files.firstIndex(where: { $0.path == "TrailMap.png" }),
      let route = photo.files.firstIndex(where: { $0.path == "TrailRoute.swift" })
    else { throw Problem("Missing trail example") }
    photo.rename(english ? "Lake Trail" : "Маршрут у озера")
    photo.select(map)
    try await wait {
      photo.selection == map && photo.pending == nil && photo.picture.pair?.both == true
    }
    guard let data = photo.preview else { throw Problem("Missing map") }
    photo.picture.actualSize = true
    let pictures = Pictures(m: photo, data: data, prepared: photo.picture)
      .frame(width: 906, height: 408).environment(\.colorScheme, .dark)
    let sample = NSWindow(contentViewController: NSHostingController(rootView: pictures))
    sample.appearance = NSAppearance(named: .darkAqua)
    sample.center()
    sample.makeKeyAndOrderFront(nil)
    try await pause()
    guard let image = sample.contentView else { throw Problem("Missing map view") }
    // Keep the handle outside the portion sampled from each half of the wipe.
    for (step, position) in [("before", 0.93), ("after", 0.07)] {
      photo.dividerPosition = position
      try await pause(250)
      try save(.pictures, image, step: step)
    }
    photo.dividerPosition = 0.30
    photo.newComment(
      at: ImagePoint(
        x: 553, y: 25, width: 1440, height: 504,
        areaWidth: 178, areaHeight: 153))
    photo.discussions.text = english
      ? "Can we move the Overlook label above the trail?"
      : "Может, перенесём подпись «Смотровая» выше линии маршрута?"
    await photo.discussions.save()
    photo.discussions.visible = false
    try await pause()
    try save(.pictures, image)
    sample.orderOut(nil)
    window.makeKeyAndOrderFront(nil)
    photo.select(route)
    try await wait {
      photo.selection == route && photo.pending == nil
        && photo.navigator.canvas?.drawnRevision == photo.revision
    }
    try await workspace(.tabs, width: 936, height: 390)
    guard captured == Set(TourPage.allCases) else { throw Problem("Incomplete tour") }
    m.columns = .detailOnly
    ReviewTabs.shared.activate(m)
    try await choose("Sources/ReadingTime.swift")
    try await wait { m.refreshStatus == nil }
    try await workspace(.tabs, width: 936, height: 390, step: "reading")
    let names = frames.sorted().map { $0 + "\n" }.joined()
    try names.write(
      to: output.appendingPathComponent("tour-pages.txt"), atomically: true, encoding: .utf8)
    print("Tour capture complete")
    exit(0)
  } catch {
    print("Capture error", error.localizedDescription)
    exit(1)
  }
}
