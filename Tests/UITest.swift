import DiffsideCore
import AppKit

// Command-line drivers are opt-in. The Xcode test bundles start their own scenarios.
@MainActor
func runTestDriver() async {
  #if TOUR_SHOTS
    await runTourShots()
  #elseif SCALE_TEST
    await runScale()
  #elseif BENCHMARK
    await runBenchmark()
  #elseif WINDOW_CHECKS
    do {
      try await runWindowChecks()
      exit(0)
    } catch {
      print("Native UI test error:", error.localizedDescription)
      exit(1)
    }
  #endif
}

// A hosted test launched by xcodebuild can begin in the background. Ask Launch Services
// to activate this exact test bundle before exercising first-responder and key-window behavior.
@MainActor
func activateTestHost() async throws {
  guard !NSApp.isActive else { return }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = true
  configuration.createsNewApplicationInstance = false
  let host = try await NSWorkspace.shared.openApplication(
    at: Bundle.main.bundleURL, configuration: configuration)
  guard host.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
    throw Problem("Another copy of the test host is running.")
  }
}

@MainActor
func runWindowChecks(demo: String? = nil) async throws {
  let m = Review.shared
  let english = Bundle.main.preferredLocalizations.first == "en"
  func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
  func waitFor(line: Int = #line, _ predicate: () -> Bool) async throws {
    for _ in 0..<85 {
      if predicate() { return }
      await pause(100)
    }
    print(
      "timeout", CommandLine.arguments, NSApp.windows.map { $0.title }, m.path, m.name, m.scope,
      m.busy, m.selection as Any, m.files.count, m.patch.rows.count, m.current?.path as Any,
      m.preview?.note as Any, m.revision)
    if let window = NSApp.mainWindow { _ = try? await snap("fail", window) }
    throw Problem("Timeout at line \(line) \(m.problem ?? "")\(m.alert ?? "")")
  }
  func check(_ test: Bool, _ what: String) throws { if !test { throw Problem("Failed: " + what) } }
  @discardableResult
  func snap(_ name: String, _ w: NSWindow, delay: Int = 400, card: NSView? = nil) async throws
    -> NSBitmapImageRep
  {
    await pause(delay)
    guard let view = card ?? w.contentView?.superview else { throw Problem("No view") }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rect = view.bounds
    guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else {
      throw Problem("No bitmap")
    }
    w.effectiveAppearance.performAsCurrentDrawingAppearance {
      view.cacheDisplay(in: rect, to: rep)
    }
    let file = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
      "\(name).png")
    try rep.representation(using: .png, properties: [:])!.write(to: file)
    print(
      name, "size", rect, "text rows", m.patch.rows.count, "positions",
      m.navigator.canvas?.positions.prefix(6) ?? [])
    return rep
  }
  func checkComparisonPicker(in w: NSWindow, review: Review, count: Int) async throws {
    func find(_ view: NSView) -> NSSegmentedControl? {
      if let control = view as? NSSegmentedControl, control.segmentCount == count { return control }
      for child in view.subviews {
        if let match = find(child) { return match }
      }
      return nil
    }
    func picker() -> NSSegmentedControl? {
      for item in w.toolbar?.items ?? [] {
        if let v = item.view, let control = find(v) { return control }
      }
      return nil
    }
    guard let control = picker() else { throw Problem("Missing comparison picker") }
    let frame = control.convert(control.bounds, to: nil)
    let original = control.selectedSegment
    let modes = PictureMode.allCases
    func current() -> Int {
      if count == 2 { return review.prefs.split ? 1 : 0 }
      return modes.firstIndex(of: review.imageMode) ?? -1
    }
    try check(control.trackingMode == .selectOne && original == current(), "single selected mode")
    for step in 1...count {
      let index = (original + step) % count
      let point = CGPoint(
        x: frame.minX + frame.width * (CGFloat(index) + 0.5) / CGFloat(count), y: frame.midY)
      func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
      w.sendEvent(mouse(.leftMouseDown))
      try await waitFor { current() == index }
      for _ in 0..<18 {
        try check(
          picker() === control && control.selectedSegment == index && current() == index
            && control.convert(control.bounds, to: nil) == frame,
          "stable comparison selection and frame after mouse up")
        await pause(12)
      }
    }
    try await waitFor { review.pending == nil }
    print("Comparison control held its selection and position across", count, "clicks")
  }

  func checkTourPlayback() throws {
    let now = Date(timeIntervalSinceReferenceDate: 100)
    var player = TourPlayback()
    player.update(active: true, duration: 5, now: now)
    player.update(active: false, duration: 5, now: now + 1)
    try check(player.start == nil && player.position(at: now + 10, duration: 5) == 1, "inactive tour")
    player.update(active: true, duration: 5, now: now + 10)
    player.toggle(duration: 5, now: now + 11)
    player.update(active: true, duration: 5, now: now + 20)
    try check(player.paused && player.start == nil && player.elapsed == 2, "manual pause survives activation")
    player.toggle(duration: 5, now: now + 21)
    player.update(active: false, duration: 5, now: now + 25)
    try check(player.start == nil && player.elapsed == 5, "one pass, no looping")
    player.toggle(duration: 5, now: now + 26)
    try check(player.start != nil && player.elapsed == 0, "replay")
    try check(
      TourPage.allCases == [.compare, .progress, .comment, .revision, .pictures, .tabs],
      "feature tour order")
    let language = english ? "en" : "ru"
    try check(TourPage.compare.title == (english ? "Compare Branches" : "Сравнение веток"),
              "tour copy matches app language")
    let media = TourMedia()
    let expected: Set<TourPage> = [.progress, .comment, .revision, .pictures, .tabs]
    for page in TourPage.allCases {
      let resource = Bundle.main.url(forResource: "\(page)", withExtension: "png", subdirectory: "Tour")
      try check(resource?.pathComponents.contains("\(language).lproj") == true,
                "localized poster for \(page) in \(language)")
      let slide = media.load(page, motion: true)
      try check((slide.demo != nil) == expected.contains(page), "complete tour assets for \(page)")
      let still = media.load(page, motion: false)
      try check(still.demo == nil && still.image?.isValid == true, "static tour with reduced motion")
    }
  }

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
  func refreshTests() async throws {
    let fm = FileManager.default
    let folder = Bundle.main.bundleURL.deletingLastPathComponent()
      .appendingPathComponent("auto-\(UUID().uuidString)")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let git = try Git(folder)
    _ = try git.run(["init", "-q", "-b", "main"])
    _ = try git.run(["config", "--local", "user.name", "Анна Петрова"])
    _ = try git.run(["config", "--local", "user.email", "anna@example.invalid"])
    let file = folder.appendingPathComponent("Trail.swift")
    func write(_ value: String) throws { try Data(value.utf8).write(to: file) }
    try write("let minutes = 42\n")
    let sample = Review()
    sample.showingWelcome = false
    sample.open(folder.path)
    try await waitFor { !sample.busy && sample.preview != nil && sample.pending == nil }
    let first = sample.revision
    guard let profile = sample.discussions.reviewer else { throw Problem("Missing Git profile") }
    try check(profile.identity.initials == "АП", "reviewer loaded from the opened repository")
    let second = Review(library: sample.library)
    second.open(folder.path)
    try await waitFor { !second.busy && second.discussions.reviewer != nil }
    try check(second.discussions.reviewer?.photo === profile.photo, "shared profile across tabs")
    _ = try git.run(["config", "--local", "user.name", "Alex"])
    _ = try git.run(["config", "--local", "user.email", "alex@example.invalid"])
    await sample.checkForChanges()
    try check(
      sample.discussions.reviewer?.identity.name == "Alex"
        && sample.discussions.reviewer?.photo !== profile.photo
        && second.discussions.reviewer?.identity.name == "Анна Петрова",
      "independent tab identity and config-only update")
    second.stop()
    try check(
      sample.checkedAt != nil && sample.refreshHelp.contains(english ? "Last checked" : "Последняя проверка"),
      "last successful check exposed")
    try check(first == sample.revision && !sample.busy, "no reload on unchanged checkout")
    sample.mark()
    sample.newComment()
    sample.discussions.text = "Не потеряй"
    try check(sample.refreshStatus?.contains(english ? "paused" : "паузе") == true, "visible pause")
    try write("let minutes = 120\n")
    await sample.checkForChanges()
    try check(
      sample.discussions.text == "Не потеряй" && sample.revision == first, "pause while writing")
    sample.discussions.reset()
    sample.library.refreshSeconds = 0
    await sample.checkForChanges()
    try check(sample.revision == first, "manual refresh mode")
    sample.library.refreshSeconds = 5
    await sample.checkForChanges()
    try check(
      sample.revision > first && sample.preview?.patch.contains("120") == true && !sample.viewed,
      "live edit updates open file and invalidates mark")
    try check(
      sample.refreshStatus?.contains(english ? "Files changed since last check" : "Изменено файлов с прошлой проверки") == true, "background update status")
    func manualRefresh() async throws {
      sample.refresh()
      try await waitFor { !sample.busy && sample.preview != nil && sample.pending == nil }
    }
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    func save(_ minutes: Int) throws {
      try write("let minutes = \(minutes)\n")
      try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: file.path)
    }
    try save(42)
    await sample.checkForChanges()
    try check(sample.viewed, "background refresh recognizes restored contents")
    try await manualRefresh()
    try check(sample.viewed, "manual refresh agrees on reviewed contents")
    sample.unseen = true
    try save(43)
    await sample.checkForChanges()
    try check(
      !sample.viewed && sample.visible == [0] && sample.preview?.patch.contains("43") == true,
      "same-size edit with restored mtime updates the preview and unhides the file")
    try await manualRefresh()
    try check(!sample.viewed, "manual refresh agrees after a same-size edit")
    try save(42)
    try await manualRefresh()
    try check(sample.viewed && sample.visible.isEmpty, "reverting restores the mark and filter")
    sample.unseen = false
    try Data(count: 8_000_001).write(to: file)
    await sample.checkForChanges()
    sample.mark()
    try check(!sample.viewed && sample.alert != nil, "unverified file stays unreviewed")
    sample.alert = nil
    try write("let minutes = 120\n")
    await sample.checkForChanges()
    let current = sample.revision
    try Data("let title = 0".utf8).write(to: folder.appendingPathComponent("Another.swift"))
    await sample.checkForChanges()
    try check(
      sample.current?.path == "Trail.swift" && sample.files.count == 2
        && current == sample.revision,
      "insertion earlier in the navigator keeps the editor")
    sample.library.advanceAfterMark = true
    sample.mark()
    try await waitFor { sample.current?.path == "Another.swift" && sample.pending == nil }
    _ = try git.run(["add", "."])
    _ = try git.run([
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "commit", "-qm", "base",
    ])
    await sample.checkForChanges()
    try await waitFor { !sample.busy && sample.files.isEmpty }
    _ = try git.run(["switch", "-qc", "feature"])
    try write("let minutes = 180\n")
    await sample.checkForChanges()
    try await waitFor {
      !sample.busy && sample.pending == nil && sample.repo?.info.branch == "feature"
    }
    try check(sample.preview?.patch.contains("180") == true, "branch switch")
    _ = try git.run([
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "commit", "-qam", "feature",
    ])
    await sample.checkForChanges()
    try check(sample.diff?.count == 1 && sample.refreshIssue == nil, "new commit noticed")
    sample.setSplit(true)
    try await waitFor { sample.pending == nil }
    try check(sample.patch.rows.first?.count == 2, "ordinary comparison has two columns")
    try FileManager.default.removeItem(at: file)
    await sample.checkForChanges()
    try check(
      sample.oneSided && sample.patch.rows.first?.count == 1 && sample.prefs.split,
      "one column for deleted file")
    try write("let minutes = 192\n")
    await sample.checkForChanges()
    try check(!sample.oneSided && sample.patch.rows.first?.count == 2, "restore split layout")
    sample.stop()
    print(
      "Background Git refresh, no-op, disabled mode, auto-advance, pending text, branch and commit passed"
    )
  }

  func reviewContinuity(_ anchor: ReviewAnchor, scope: DiscussionScope) async throws {
    let board = Discussions()
    let db = try ReviewStore(url: board.location)
    for i in 1...20 {
      let result = try db.create(
        in: scope, anchor: anchor, body: "Комментарий \(i)", published: true)
      if i <= 2 {
        _ = try db.agentReply(
          review: result.reviewID, id: result.thread.id,
          after: result.thread.messages[0].id, body: "Готово \(i)")
      }
    }
    board.attach(scope)
    board.filter = .new
    try check(
      board.openCount == 20 && board.filteredThreads.count == 2, "two unread replies out of twenty")
    let first = board.filteredThreads[0]
    board.show(first)
    board.text = "Несохранённый ответ"
    try check(await board.flushDraft(), "checkpoint in-progress reply")
    let other = Discussions(testLocation: board.location)
    other.attach(scope)
    other.start(anchor)
    other.text = "Частное замечание"
    try check(await other.flushDraft(), "checkpoint second tab")
    let relaunched = Discussions(testLocation: board.location)
    relaunched.owner = board.owner
    relaunched.attach(scope)
    try check(
      relaunched.active?.id == first.id && relaunched.text == board.text
        && relaunched.unread.count == 1, "restore reply, receipts and correct tab")
    let reopened = Discussions(testLocation: board.location)
    reopened.owner = other.owner
    reopened.attach(scope)
    try check(
      reopened.composing == anchor && reopened.text == other.text, "restore independent editor")
    let visible = try db.published(board.review!.id, includeResolved: true)
    try check(
      visible.threads.count == 20
        && !visible.threads.flatMap(\.messages).contains {
          $0.body == other.text || $0.body == board.text
        }, "editor drafts stay local")
    await relaunched.parkDraft()
    try check(relaunched.otherDrafts.count == 2 && !relaunched.hasText, "explicit draft reply")
    relaunched.filter = .new
    relaunched.show(relaunched.filteredThreads[0])
    try check(relaunched.unread.isEmpty, "no duplicate unread")
    let last = Discussions(testLocation: board.location)
    last.attach(scope)
    last.filter = .waiting
    try check(last.unread.isEmpty && last.filteredThreads.count == 18, "receipts survive reopen")
    try check(
      last.unreadPaths.isEmpty && board.unreadPaths.contains(anchor.path),
      "file badge follows receipts")
    board.sync()
    try check(board.unreadPaths.isEmpty, "receipt syncs between tabs")
    let before = anchor.excerpt ?? ""
    let moved = RevisionComparison.code(anchor, content: "extra\n" + before + "\n")
    try check(moved.match?.lowerBound == 2, "unique shifted match")
    try check(
      RevisionComparison.code(anchor, content: before + "\n" + before).match == nil,
      "ambiguous match")
    try check(RevisionComparison.code(anchor, content: "changed").match == nil, "replaced function")
    print("Draft restoration, read receipts, filters and conservative relocation passed")
  }

  func imageReviewTests(_ photo: Review, _ w: NSWindow) async throws {
    let board = photo.discussions
    let point = ImagePoint(x: 644, y: 132, width: 1440, height: 504)
    let outside = ImagePoint(x: 1440, y: 0, width: 1440, height: 504)
    photo.newComment(at: outside)
    try check(board.composing == nil, "reject points outside the new image")
    photo.newComment()
    try check(board.panelAnchor?.imageScope == (english ? "Entire Image" : "Всё изображение"), "image file comment")
    board.text = "Проверьте длину маршрута с учётом новой остановки."
    photo.beginImageComment()
    try check(!photo.picture.placing && board.hasText, "protect unfinished comment")
    await board.save()
    guard let general = ImageThreads(photo).whole.first else {
      throw Problem("Missing image comment")
    }
    let decoded = try JSONDecoder().decode(
      ReviewAnchor.self, from: JSONEncoder().encode(general.anchor))
    try check(decoded.imagePoint == nil && decoded.imageScope != nil, "legacy image comment")
    photo.openThread(general)
    board.text = "Ответ в процессе"
    photo.beginImageComment()
    try check(
      !photo.picture.placing && board.panelThread?.id == general.id && board.hasText,
      "keep an unfinished image reply")
    board.text = ""
    photo.beginImageComment()
    try check(
      photo.picture.placing && board.panelThread == nil && board.panelAnchor == nil,
      "leave the previous discussion before picking a point")
    board.visible = false
    photo.imageMode = .sideBySide
    try await snap("image-placement", w)
    photo.imageMode = .wipe
    photo.dividerPosition = 0.79
    photo.newComment(at: point)
    try check(
      board.panelAnchor?.side == .new && board.panelAnchor?.line == nil
        && ImageThreads(photo).pending == point && photo.dividerPosition < 0.44
        && !photo.picture.placing, "show point in the new part of the wipe")
    board.text = "У смотровой значок перекрывает маршрут. Можно сдвинуть его выше?"
    await board.save(asDraft: true)
    guard let draft = ImageThreads(photo).pins.first, let review = board.review else {
      throw Problem("Missing point draft")
    }
    let client = ReviewClient(
      executable: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(ReviewTarget.helperName)"),
      database: board.location, clientInfo: ["name": "codex_cli_rs", "version": "1"])
    let query = ["worktree": photo.path, "branch": review.scope.branch]
    let published = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    try check(
      published?.count == 1 && published?.first?["thread_id"] as? String == general.id,
      "private point not shared")
    await board.apply(.publish, to: draft)
    let items = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    let anchor =
      items?.first { $0["thread_id"] as? String == draft.id }?["anchor"] as? [String: Any]
    try check(
      anchor?["side"] as? String == "new" && anchor?["line"] == nil
        && anchor?["imagePoint"] as? [String: Int] == [
          "x": 644, "y": 132, "width": 1440, "height": 504,
        ],
      "MCP reports original image pixels")
    _ = try client.call(
      "reply",
      [
        "review_id": review.id, "thread_id": draft.id,
        "after_message_id": draft.messages[0].id, "agent_name": "Atlas",
        "body": "Да, подниму значок к подписи и проверю на обоих размерах карты.",
      ])
    board.sync()
    guard let pin = ImageThreads(photo).pins.first, pin.messages.count == 2,
      pin.anchor.imagePoint == point
    else { throw Problem("MCP reply lost the image point") }
    let create: [String: Any] = [
      "worktree": photo.path, "path": "TrailMap.png",
      "image_x": 1286, "image_y": 147, "body": "Финиш остался на месте?", "agent_name": "Atlas",
    ]
    for bad: [String: Any] in [
      ["side": "old"], ["image_x": 1440], ["image_y": -1], ["line": 2],
      ["area_width": 8], ["area_width": 220, "area_height": 100],
      ["area_width": 0, "area_height": 20],
      ["path": "TrailRoute.swift"],
    ] {
      _ = try client.call(
        "create_thread", create.merging(bad) { _, value in value }, expectError: true)
    }
    _ = try client.call("create_thread", create.filter { $0.key != "image_y" }, expectError: true)
    _ = try client.call("create_thread", create)
    board.sync()
    try check(ImageThreads(photo).pins.count == 2, "agent point shown on the same image")
    photo.dividerPosition = 0.87
    photo.openThread(pin)
    try check(photo.dividerPosition < 0.44 && board.panelThread?.id == pin.id, "reveal covered pin")
    w.setContentSize(NSSize(width: 1490, height: 780))
    try await snap("image-review", w)
    photo.imageMode = .difference
    try await snap("image-review-difference", w)
    photo.imageMode = .sideBySide
    board.visible = false
    try await snap("image-review-side", w)
    board.visible = true
    await board.apply(.resolve(true), to: pin)
    try check(ImageThreads(photo).pins.count == 1, "resolved marker hidden")
    guard let closed = board.threads.first(where: { $0.resolved }) else {
      throw Problem("No resolved marker")
    }
    photo.openThread(closed)
    try check(ImageThreads(photo).pins.count == 2, "inspect resolved point")
    await board.apply(.resolve(false), to: closed)
    photo.openThread(general)
    try check(
      board.panelThread?.id == general.id && ImageThreads(photo).pins.count == 2,
      "navigate to whole image discussion")
    guard let new = photo.picture.pair?.new else { throw Problem("Missing image") }
    let layout = ImagePinLayout.arrange(
      [point, point, point], on: new,
      size: CGSize(width: 720, height: 252), from: 0
    ).compactMap { $0 }
    try check(
      layout.count == 3 && layout[0].badge != layout[1].badge
        && layout[1].badge != layout[2].badge && layout[2].badge != layout[0].badge,
      "separate nearby badges")
    let rectangle = ImagePoint(
      x: 33, y: 29, width: 1440, height: 504, areaWidth: 393, areaHeight: 84)
    photo.beginImageComment()
    photo.newComment(at: rectangle)
    board.text = "Проверьте время в плашке после добавления остановки."
    await board.save()
    let near = create.merging(["image_x": 649, "image_y": 130, "body": "Оставить значок бинокля?"])
    { _, value in value }
    _ = try client.call("create_thread", near)
    board.sync()
    guard
      let areaThread = ImageThreads(photo).pins.first(where: { $0.anchor.imagePoint == rectangle })
    else {
      throw Problem("Area missing after reload")
    }
    let listed = try client.call("list_threads", query)["threads"] as? [[String: Any]]
    let region =
      listed?.first(where: { $0["thread_id"] as? String == areaThread.id })?["anchor"]
      as? [String: Any]
    try check((region?["imagePoint"] as? [String: Int])?["areaWidth"] == 393, "MCP reads region")
    try check(board.snapshot(for: areaThread.id) != nil, "original area image retained")
    try check(
      listed?.allSatisfy { $0["snapshot"] == nil } == true,
      "local images never included in MCP payloads")
    photo.columns = .detailOnly
    photo.imageMode = .wipe
    photo.openThread(areaThread)
    try await snap("image-region", w)
    photo.imageMode = .sideBySide
    try await snap("image-region-side", w)
    for n in 1...4 {
      let extra = near.merging(["body": "Повторная проверка №" + String(n)]) { _, value in value }
      _ = try client.call("create_thread", extra)
    }
    board.sync()
    try check(ImageThreads(photo).pins.count == 8, "eight overlapping pins retained in the menu")
    for marker in ImageThreads(photo).pins {
      photo.openThread(marker)
      try check(board.panelThread?.id == marker.id, "each crowded marker can still open")
    }
    photo.openThread(areaThread)
    let initialDivider = photo.dividerPosition
    photo.picture.hidePins = true
    photo.picture.actualSize = true
    try await snap("image-unmarked", w)
    try check(
      photo.dividerPosition == initialDivider && ImageThreads(photo).pins.count == 8,
      "hiding keeps image markers and wipe")
    photo.startKeyboardRegion()
    photo.picture.move(124, resizing: true, step: 10)
    photo.picture.move(125, resizing: true, step: 10)
    photo.picture.move(123, resizing: false, step: 10)
    let cursor = photo.picture.cursor
    try check(
      cursor?.x == 710 && cursor?.areaWidth == 11 && cursor?.areaHeight == 11, "keyboard rectangle")
    try await snap("image-keyboard", w)
    photo.picture.placing = false
    photo.picture.actualSize = false
    let specified = create.merging(["area_width": 42, "area_height": 61]) { _, value in value }
    _ = try client.call("create_thread", specified)
    board.sync()
    try check(
      board.threads.contains { $0.anchor.imagePoint?.areaHeight == 61 }, "MCP creates region")
    photo.openThread(pin)
    await board.apply(.deleteMessage(pin.messages[1].id), to: pin)
    try check(board.error != nil && board.panelThread?.messages.count == 2, "stale delete rejected")
    guard let refreshed = board.panelThread else { throw Problem("Missing refreshed thread") }
    await board.apply(.deleteMessage(refreshed.messages[1].id), to: refreshed)
    try check(board.panelThread?.messages.count == 1, "delete a reply")
    guard let final = board.panelThread else { throw Problem("Missing selected pin") }
    await board.apply(.deleteThread, to: final)
    try check(
      board.panelThread == nil && !ImageThreads(photo).pins.contains { $0.id == pin.id },
      "delete a thread and its badge")
    photo.columns = .all
    board.reset()
    board.visible = false
    photo.imageMode = .difference
    w.setContentSize(NSSize(width: 1360, height: 780))
    print(
      "Image review passed: whole file, points, drafts, MCP creation and replies, resolve and wipe")
  }

  func tabTests(_ w: NSWindow, demo: String) async throws {
    try await refreshTests()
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
      try pixels.representation(using: .png, properties: [:])!.write(to: url)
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
    try await snap("images-diff", w, delay: 1200)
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
      try await snap("map", w)
      try await imageReviewTests(photo, w)
      photo.select(route)
      try await waitFor {
        photo.pending == nil && photo.navigator.canvas?.drawnRevision == photo.revision
      }
      try check(
        !photo.hasPicture && photo.preview?.patch.contains("Смотровая") == true, "map to code")
      try await snap("route", w)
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
    try await snap("images-wipe", w, delay: 610)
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
    try await snap("tab-empty", w)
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
    try await snap("card-side", w, delay: 820)
    photo.imageMode = .difference
    try await snap("card-diff", w, delay: 1050)
    photo.imageMode = .wipe
    photo.dividerPosition = 0.5
    try await snap("card-wipe", w, delay: 460)
    print(
      "Tab isolation, per-file scroll, unsent text, image modes, session restoration and MCP routing passed"
    )
  }
  do {
    func frame(_ time: Double) -> WelcomeFrame {
      WelcomeFrame(time: time, size: CGSize(width: 1050, height: 640))
    }
    let firstFrame = frame(0)
    let emerging = frame(0.4)
    let center = emerging.illumination(distance: 0, lane: 0, seed: 0)
    try check(
      firstFrame.illumination(distance: 0, lane: 0, seed: 0) == 0 && firstFrame.unfurl == 0
        && center > 0 && center < 1 && emerging.illumination(distance: 1, lane: 1, seed: 0) == 0,
      "waves appear gradually from the center")
    try check(
      frame(0.75).unfurl < 0.4 && frame(1.25).unfurl < 0.8 && frame(2).unfurl == 1
        && frame(0.75).illumination(distance: 1, lane: 0, seed: 0) == 0,
      "outer crests are still forming during the first second")
    for tick in 0...210 {
      let f = frame(Double(tick) / 60)
      let ribbon = WelcomeWave(f)
      for strand in [-1.0, 1.0] {
        for column in -24...24 {
          let x = Double(column) / 24
          let top = ribbon.sample(x, lane: 1, strand: strand)
          let bottom = ribbon.sample(x, lane: -1, strand: strand)
          try check(
            top.y - bottom.y > ribbon.growth * 0.68 && top.y < 2 && bottom.y > -2,
            "wave rows retain their order and width")
        }
      }
    }
    let ascii = frame(WelcomeFrame.revealStart)
    let middle = frame((WelcomeFrame.revealStart + WelcomeFrame.solid) / 2)
    let icon = frame(WelcomeFrame.solid)
    let end = frame(WelcomeFrame.duration)
    try check(
      ascii.reveal == 0 && icon.reveal == 1 && icon.shadow == 0 && icon.echoes == 0
        && WelcomeFrame.greetingStart > WelcomeFrame.solid,
      "no shadow, trailing waves or greeting until the icon is whole")
    try check(
      WelcomeFrame.solid - WelcomeFrame.revealStart > 1 && abs(middle.sweep - 0.5) < 0.01
        && middle.side >= ascii.side && middle.center == ascii.center
        && frame(middle.time + 0.20).side > 0.98 * ascii.side,
      "diagonal fill remains legible at full size")
    try check(
      frame(5.5).side < end.side && end.shadow == 1 && end.echoes == 1
        && end.side == frame(8).side && end.center == frame(8).center,
      "icon rebounds, then motion settles")
    try check(m.showingWelcome, "first launch welcomes")
    let temporaryDomain = "local.diffside.appearance-test." + UUID().uuidString
    let sampleDefaults = UserDefaults(suiteName: temporaryDomain)!
    sampleDefaults.set(
      ["0.000000, 0.000000, 458.000000, 700.000000, NO, NO"],
      forKey: "NSSplitView Subview Frames diffside, SidebarNavigationSplitView")
    let firstLaunch = ReviewLibrary(defaults: sampleDefaults)
    try check(firstLaunch.sidebarWidth == 458, "migrate sidebar width")
    firstLaunch.sidebarWidth = 393
    firstLaunch.saveSidebarWidth()
    try check(ReviewLibrary(defaults: sampleDefaults).sidebarWidth == 393, "persist sidebar width")
    firstLaunch.refreshSeconds = 30
    firstLaunch.restoreTabs = false
    firstLaunch.advanceAfterMark = true
    let restoredPreferences = ReviewLibrary(defaults: sampleDefaults)
    try check(
      restoredPreferences.refreshSeconds == 30 && !restoredPreferences.restoreTabs
        && restoredPreferences.advanceAfterMark, "general settings persist")
    let onboarding = ReviewTabs(defaults: sampleDefaults)
    let initialTab = onboarding.active
    try check(initialTab.showingWelcome && initialTab.tourPage == nil, "first launch welcomes")
    try check(
      !ReviewTabs(defaults: sampleDefaults).active.showingWelcome,
      "closing the first window without finishing does not replay the welcome")
    initialTab.advanceWelcome()
    onboarding.newTab()
    let anotherTab = onboarding.active
    try check(anotherTab.showingWelcome && anotherTab.tourPage == .compare, "shared first tour")
    anotherTab.leaveWelcome(.skip)
    anotherTab.finishWelcome()
    onboarding.activate(initialTab)
    onboarding.newTab()
    try check(
      !initialTab.showingWelcome && !onboarding.active.showingWelcome, "no replay on tab change")
    let nextLaunch = ReviewTabs(defaults: sampleDefaults)
    let firstShowing = nextLaunch.active.showingWelcome
    nextLaunch.newTab()
    try check(
      !firstShowing && !nextLaunch.active.showingWelcome,
      "no repeat after skipping, even if tab restoration is off")
    sampleDefaults.removeObject(forKey: "welcomeShown")
    sampleDefaults.set("{}", forKey: "settings")
    try check(!ReviewTabs(defaults: sampleDefaults).active.showingWelcome, "upgrade with preferences")
    sampleDefaults.removePersistentDomain(forName: temporaryDomain)
    func workspaceWindow() -> NSWindow? {
      NSApp.windows.first { $0.identifier?.rawValue == "diffside" && $0.isVisible }
    }
    try await waitFor { workspaceWindow() != nil }
    guard let launch = workspaceWindow() else { throw Problem("Welcome window missing") }
    launch.collectionBehavior.insert(.moveToActiveSpace)
    launch.setContentSize(NSSize(width: 1050, height: 640))
    launch.center()
    let origin = ProcessInfo.processInfo.systemUptime
    for (name, time) in [
      ("emerging", 0.54), ("opening", 1.02), ("wave", 1.81), ("merge", 2.68),
      ("ascii", 3.65), ("fill", 4.45), ("icon", 5.47), ("greeting", 6.78),
    ] {
      let delay = max(0, Int((origin + time - ProcessInfo.processInfo.systemUptime) * 1000))
      try await snap(name, launch, delay: delay)
    }
    try check(m.showingWelcome && m.repo != nil, "preload while welcoming")
    try checkTourPlayback()
    let skipped = Review()
    skipped.leaveWelcome(.skip)
    skipped.advanceWelcome()
    try check(skipped.welcomeExit == .skip && skipped.tourPage == nil, "skip during launch")
    let fresh = Review()
    fresh.showWelcomePage(.tabs)
    fresh.advanceWelcome()
    try check(fresh.welcomeExit == .chooseFolder, "open a repository on first launch")
    m.advanceWelcome()
    try check(m.tourPage == .compare && m.welcomeExit == nil, "greeting to tour")
    try await snap("tour-first", launch, delay: 610)
    m.showWelcomePage(m.tourPage?.previous)
    try await snap("tour-back", launch, delay: 500)
    try check(m.tourPage == nil && m.showingWelcome, "back to greeting")
    launch.setContentSize(NSSize(width: 910, height: 540))
    m.advanceWelcome()
    try await snap("tour-compact", launch, delay: 600)
    for page in TourPage.allCases.dropFirst() {
      m.showWelcomePage(page)
      try await snap("tour-compact-\(page)", launch, delay: 550)
    }
    m.showWelcomePage(.compare)
    launch.setContentSize(NSSize(width: 1190, height: 750))
    launch.center()
    try check(
      Set(TourPage.allCases.map(\.imageDescription)).count == TourPage.allCases.count,
      "each screenshot has its own description")
    // Only sample the illustration, independent of titlebar focus and key highlights.
    func content(_ rep: NSBitmapImageRep) throws -> Data {
      guard let image = rep.cgImage, let sample = image.cropping(to: CGRect(
        x: image.width / 8, y: image.height / 8, width: image.width * 3 / 4,
        height: image.height / 3)), let data = sample.dataProvider?.data else {
        throw Problem("Missing tour image")
      }
      return data as Data
    }
    for page in TourPage.allCases {
      guard let image = page.screenshot else { throw Problem("Missing screenshot for \(page)") }
      try check(
        image.isValid && image.size.width > 500 && image.size.height > 240, "bundled screenshot")
      try check(m.tourPage == page && m.welcomeExit == nil, "correct feature order")
      let initial = try await snap("tour-\(page)", launch, delay: 550)
      if page == .progress {
        try await snap("tour-halfway", launch, delay: 830)
        try await snap("tour-all-reviewed", launch, delay: 3350)
      } else if page == .comment {
        try await snap("tour-drag", launch, delay: 360)
        try await snap("tour-draft", launch, delay: 910)
        try await snap("tour-question", launch, delay: 1220)
        let reply = try await snap("tour-answer", launch, delay: 1280)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          try check(try content(initial) != content(reply), "agent demo plays after progress")
        }
      } else if page == .revision {
        try await snap("tour-original", launch, delay: 590)
        try await snap("tour-corrected", launch, delay: 1870)
      } else if page == .pictures {
        try await snap("tour-selection", launch, delay: 3140)
      } else if page == .tabs {
        try await snap("tour-playing", launch, delay: 1610)
        try await snap("tour-finished", launch, delay: 3100)
      }
      if page.next != nil { m.advanceWelcome() }
    }
    m.showWelcomePage(.comment)
    try check(m.tourPage == .comment, "page indicator jump")
    m.showWelcomePage(.tabs)
    await pause(450)
    m.advanceWelcome()
    m.leaveWelcome(.skip)
    try check(m.welcomeExit == .proceed && m.showingWelcome, "ignore duplicate welcome actions")
    try await waitFor { m.navigator.canvas?.enclosingScrollView != nil }
    try await snap("entering", launch, delay: 145)
    let editor = m.navigator.canvas?.enclosingScrollView
    let sizeDuringEntry = editor?.frame.size
    try await waitFor { !m.showingWelcome }
    try check(m.welcomeExit == nil && launch.attachedSheet == nil, "enter workspace")
    await pause(120)
    try check(
      editor != nil && editor === m.navigator.canvas?.enclosingScrollView
        && sizeDuringEntry == editor?.frame.size,
      "editor remains in place when the welcome overlay is removed")
    try check(m.tourPage == nil, "clear tour on exit")
    let savedOrigin = editor?.contentView.bounds.origin
    m.showingTourHelp = true
    try await waitFor { launch.attachedSheet != nil }
    if let sheet = launch.attachedSheet {
      try await snap("tour-help", sheet, delay: 510)
      func press(_ character: String, key: UInt16) {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
          context: nil, characters: character, charactersIgnoringModifiers: character,
          isARepeat: false, keyCode: key)!
        NSApp.sendEvent(event)
      }
      press("\u{f703}", key: 124)
      await pause(660)
      press(" ", key: 49)
      let paused = try await snap("tour-paused", sheet, delay: 180)
      let held = try await snap("tour-held", sheet, delay: 680)
      press(" ", key: 49)
      let continued = try await snap("tour-continued", sheet, delay: 1150)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let first = try content(paused)
        try check(first == (try content(held)) && first != (try content(continued)),
                  "Space pauses and resumes the demo in Help")
      }
    }
    m.showingTourHelp = false
    try await waitFor { launch.attachedSheet == nil }
    try check(
      editor === m.navigator.canvas?.enclosingScrollView
        && savedOrigin == editor?.contentView.bounds.origin,
      "replay preserves the editor and scroll position")
    print("Tour pages, bundle, back, skip, folder, exit and Help passed")
    if ProcessInfo.processInfo.environment["DIFFSIDE_TOUR_CHECK"] == "1" { return }
    print("Startup", m.name, m.files.count)
    try await waitFor { m.navigator.canvas != nil && !m.busy }
    guard let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
      throw Problem("Window")
    }
    w.setContentSize(NSSize(width: 1360, height: 840))
    w.center()
    try check(w.identifier?.rawValue == "diffside", "workspace keyboard shortcuts")
    try await snap("native", w)
    if !m.oneSided && !m.hasPicture {
      try await checkComparisonPicker(in: w, review: m, count: 2)
    }
    print(m.files.count, m.totals, m.ref(m.base), m.ref(m.target))
    try check(!m.files.isEmpty && !m.patch.hunks.isEmpty, "changes")
    try check(!m.allReviewed, "unreviewed comparison")
    if let demo = demo ?? ProcessInfo.processInfo.environment["DIFFSIDE_DEMO_REPO"],
      ProcessInfo.processInfo.environment["DIFFSIDE_TAB_CHECK"] == "1"
    {
      try await tabTests(w, demo: demo)
      print("Tab UI checks passed")
      return
    }
    func sidebar(in view: NSView) -> NSTableView? {
      if let table = view as? NSTableView, table.tableColumns.first?.identifier.rawValue == "file" {
        return table
      }
      for child in view.subviews { if let table = sidebar(in: child) { return table } }
      return nil
    }
    guard let table = sidebar(in: w.contentView!), let first = m.visible.first,
      let row = m.rows.firstIndex(where: { $0.index == first })
    else { throw Problem("File table missing") }
    try check(
      table.numberOfRows == m.rows.count && table.selectedRow == row,
      "initial native table selection")
    try check(table.tableColumns[0].width > 160, "sidebar width")
    let editing = (w.firstResponder as? NSTextView)?.isEditable ?? false
    try check(!editing, "first responder is search field")
    m.searchFiles()
    try await waitFor { (w.firstResponder as? NSTextView)?.isEditable == true }
    print("List focused on launch, file search command moved focus into the field")
    w.makeFirstResponder(nil)
    if let repo = m.repo, let diff = m.diff, let start = m.selection, m.visible.count >= 3 {
      let next = m.visible[1]
      let last = m.visible[2]
      let canvas = m.navigator.canvas
      let previous = m.revision
      guard let target = m.rows.firstIndex(where: { $0.index == next }) else {
        throw Problem("Missing row")
      }
      table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
      try check(
        m.revision > previous && m.selection == next && m.preview != nil && m.pending == nil,
        "prepared file shown immediately")
      try await waitFor { m.navigator.canvas?.drawnRevision == m.revision }
      try check(canvas === m.navigator.canvas, "editor retained")
      m.advance(-1)
      try await waitFor { m.selection == start && m.navigator.canvas?.drawnRevision == m.revision }
      try check(table.selectedRow == row, "key navigation follows selected file")
      let before = m.preview?.patch
      m.context(10)
      m.advance(1)
      m.advance(1)
      try check(m.highlighted == last && m.pending == last, "rapid navigation")
      try check(
        m.selection == start && m.preview?.patch == before && before != nil,
        "cold switch retains file and header")
      m.mark()
      try check(m.reviewed.isEmpty, "no marking a pending file")
      try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
      let expected = try await Task.detached {
        try repo.preview(diff.files[last], in: diff, context: 10, ignore: false)
      }.value
      try check(
        m.selection == last && m.preview?.patch == expected.patch,
        "latest selection and context win")
      m.select(start)
      m.context(3)
      try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
      try check(m.selection == start && m.preview?.patch == before, "restored original context")
      if let folder = m.rows.first(where: { $0.folder != nil }) {
        m.context(10)
        m.select(next)
        try check(m.pending == next, "cold selection in progress")
        m.chooseRow(folder)
        await pause(250)
        try check(
          m.selectedFolder == folder.path && m.pending == nil && m.selection == start
            && m.preview?.patch == before, "folder cancels late file result")
        m.context(3)
        try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
        try check(
          m.selectedFolder == folder.path && m.selection == start,
          "folder retained across context switch")
        m.chooseRow(m.rows[row])
      }
      print(
        "Warm navigation, editor reuse, cold switch, context invalidation and rapid navigation passed"
      )
    }
    let n = m.revision
    m.mark()
    try check(m.viewed, "viewed")
    if let current = m.current, let index = m.selection {
      let folders = m.rows.filter { $0.folder != nil && current.path.hasPrefix($0.path) }
      if let parent = folders.last {
        let count = m.files.filter { $0.path.hasPrefix(parent.path) }.count
        let view = m.navigator.canvas
        try check(m.navigateFolder(expand: false), "collapse parent")
        try await waitFor {
          table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
        }
        try check(!m.expanded(parent.path) && !m.visible.contains(index), "hidden file")
        try check(
          m.progressByFolder[parent.path]?.viewed == 1
            && m.progressByFolder[parent.path]?.total == count, "parent count")
        try await snap("collapsed", w)
        m.mark()
        try check(m.progressByFolder[parent.path]?.viewed == 0, "unmark while folded")
        m.mark()
        try check(
          folders.allSatisfy { m.progressByFolder[$0.path]?.viewed == 1 }, "ancestor progress")
        if folders.count > 1 {
          try check(m.navigateFolder(expand: false), "collapse ancestor")
          try check(!m.expanded(folders[folders.count - 2].path), "nearest visible ancestor")
          try check(
            m.navigateFolder(expand: true) && !m.expanded(parent.path), "restore nested fold")
        }
        if m.selectedFolder != parent.path {
          try check(
            m.navigateFolder(expand: true) && m.selectedFolder == parent.path,
            "enter first child folder")
        }
        try check(
          m.navigateFolder(expand: true) && m.visible.contains(index), "expand current folder")
        try await waitFor { table.selectedRow == m.selectedFolderRow }
        try check(m.selectedFolder == parent.path && m.highlighted == nil, "folder stays selected")
        try check(m.toggleSelectedFolder() && !m.expanded(parent.path), "Return closes folder")
        try check(m.toggleSelectedFolder() && m.expanded(parent.path), "Return opens folder")
        try await waitFor {
          table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
        }
        if let other = m.rows.firstIndex(where: {
          $0.folder != nil && !current.path.hasPrefix($0.path)
        }) {
          let path = m.rows[other].path
          table.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
          try check(
            m.selectedFolder == path && m.expanded(path),
            "unrelated folder can be selected without folding")
          try check(
            m.selection == index && m.current?.path == current.path && m.navigator.canvas === view,
            "folder leaves editor untouched")
          try check(
            m.navigateFolder(expand: false) && !m.expanded(path), "collapse selected folder")
          try check(m.navigateFolder(expand: true) && m.expanded(path), "reopen selected folder")
          try await waitFor {
            table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
          }
          try await snap("selected-folder", w)
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await waitFor { table.selectedRow == row && m.selectedFolder == nil }
        try check(m.navigator.canvas === view && m.revision == n, "retained preview")
        m.unseen = true
        try check(
          m.progressByFolder[parent.path]?.viewed == 1
            && m.progressByFolder[parent.path]?.total == count, "unfiltered denominator")
        m.unseen = false
        m.filter = (current.path as NSString).lastPathComponent
        try check(
          m.navigateFolder(expand: false) && !m.visible.contains(index), "fold search result")
        m.filter = ""
        try check(m.visible.contains(index), "normal tree unaffected by search")
        m.prefs.tree = false
        m.rebuildList()
        try check(!m.navigateFolder(expand: false), "flat list ignores arrows")
        m.prefs.tree = true
        m.rebuildList()
        try await waitFor { table.selectedRow == row }
        print("Nested folder counts, collapse, expansion, review, filters and list mode passed")
      }
    }
    m.setSplit(true)
    try await waitFor { m.revision > n }
    try await snap("split", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "split alignment")
    func matchingPixels(_ pixels: NSBitmapImageRep, width: CGFloat, item: FileRow, active: Bool) -> Int {
      let folder = item.folder != nil
      let scale = CGFloat(pixels.pixelsWide) / width
      let start = CGFloat(item.level * 14 + 19)
      // Sample only the symbol. Text, disclosure and the accent-colored row are separate.
      let end = min(Int((start + 15) * scale), pixels.pixelsWide)
      var count = 0
      for x in Int(start * scale)..<end {
        for y in 0..<pixels.pixelsHigh {
          guard let color = pixels.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { continue }
          let (r, g, b) = (color.redComponent, color.greenComponent, color.blueComponent)
          let white = min(r, g, b) > 0.94
          let cyan = r < 0.5 && g > 0.8 && b > 0.94
          let orange = r > 0.8 && g > 0.4 && g < 0.65 && b < 0.45
          if active ? white : (folder ? cyan : orange) { count += 1 }
        }
      }
      return count
    }

    func checkIcon(_ index: Int, active: Bool, line: Int = #line) async throws {
      let item = m.rows[index]
      guard item.folder != nil || item.path.hasSuffix(".swift") else {
        throw Problem("Expected a Swift file or folder for the sidebar color check")
      }
      // AppKit can update the row before SwiftUI has drawn its symbol. Check the
      // focus and the pixels together, including after a test host activation.
      var matches = 0
      var consecutive = 0
      var restored = false
      for _ in 0..<50 {
        if active && (!NSApp.isActive || !w.isKeyWindow) && !restored {
          restored = true
          try await activateTestHost()
          w.makeKeyAndOrderFront(nil)
        }
        let focused = w.isKeyWindow && w.firstResponder === table
        if NSApp.isActive, focused == active, table.selectedRow == index,
          table.rowView(atRow: index, makeIfNecessary: false)?.isEmphasized == active,
          let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false),
          cell.bounds.width > 0, let pixels = cell.bitmapImageRepForCachingDisplay(in: cell.bounds)
        {
          cell.layoutSubtreeIfNeeded()
          cell.displayIfNeeded()
          cell.cacheDisplay(in: cell.bounds, to: pixels)
          let count = matchingPixels(pixels, width: cell.bounds.width, item: item, active: active)
          matches = count
          consecutive = count > 3 ? consecutive + 1 : 0
          if consecutive == 2 {
            print("Sidebar icon", item.path, "active", active, "matching pixels", count)
            return
          }
        } else {
          consecutive = 0
        }
        await pause(40)
      }
      _ = try? await snap("sidebar-icon-failure", w, delay: 0)
      throw Problem(
        "Sidebar icon at line \(line): \(item.path), expected active=\(active), matches=\(matches), "
          + "app=\(NSApp.isActive), key=\(w.isKeyWindow), table=\(w.firstResponder === table), "
          + "row=\(table.selectedRow), expected=\(index)")
    }

    try await activateTestHost()
    w.makeKeyAndOrderFront(nil)
    try await waitFor { NSApp.isActive && w.isKeyWindow }
    try check(w.makeFirstResponder(table), "focus the file tree")
    try await checkIcon(row, active: true)
    w.makeFirstResponder(nil)
    try await checkIcon(row, active: false)
    w.makeFirstResponder(table)
    try await checkIcon(row, active: true)
    let folderRow = m.rows.firstIndex { $0.folder != nil }
    let monitor = ThemeMonitor.shared
    if let menu = NSApp.mainMenu?.items.first?.submenu,
      let idx = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
    {
      menu.performActionForItem(at: idx)
      try await waitFor {
        NSApp.keyWindow != nil && NSApp.keyWindow !== w
      }
      if let panel = NSApp.keyWindow {
        try await checkIcon(row, active: false)
        if let folderRow {
          table.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
          try await checkIcon(folderRow, active: false)
        }
        let items = panel.toolbar?.items ?? []
        print("Settings tabs", items.map(\.label))
        try check(
          items.map(\.label) == (english ? ["General", "Appearance", "Integrations"] : ["Основные", "Оформление", "Интеграции"]), "settings sections")
        // macOS restores the last active pane, including across launches.
        func choosePane(_ tab: NSToolbarItem) async throws {
          guard let action = tab.action, NSApp.sendAction(action, to: tab.target, from: tab)
          else { throw Problem("Settings pane unavailable") }
          try await waitFor {
            panel.toolbar?.selectedItemIdentifier == tab.itemIdentifier || panel.title == tab.label
          }
          try check(
            panel.titleVisibility == .hidden || panel.title == (english ? "Diffside Settings" : "Настройки Diffside"),
            "stable settings title")
        }
        try await choosePane(items[0])
        try await snap("overview", panel)
        try await choosePane(items[2])
        try await snap("integrations", panel, delay: 920)
        try await choosePane(items[1])
        try await waitFor { !monitor.catalog.isEmpty }
        try await snap("preferences", panel)
        monitor.setThemeSync(false)
        monitor.setFontSync(false, scheme: .dark)
        monitor.choices.mode = 0
        await pause(500)
        try await snap("manual", panel)
        try check(
          monitor.catalog.contains(where: { $0.dark })
            && monitor.catalog.contains(where: { !$0.dark }), "theme choices")
        monitor.choices = StyleChoices()
        panel.close()
        try await activateTestHost()
        w.makeKeyAndOrderFront(nil)
        try await waitFor { NSApp.isActive && w.isKeyWindow && w.firstResponder === table }
        if let folderRow {
          try await checkIcon(folderRow, active: true)
          w.makeFirstResponder(nil)
          try await checkIcon(folderRow, active: false)
          w.makeFirstResponder(table)
          try await checkIcon(folderRow, active: true)
          table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          try await checkIcon(row, active: true)
        }
      }
    } else {
      throw Problem("Settings command unavailable")
    }
    try await checkAppearance(m, w)
    await monitor.refresh()
    monitor.setThemeSync(false)
    monitor.choices.mode = 1
    let n2 = m.revision
    m.advance(1)
    try await waitFor { m.revision > n2 && m.navigator.canvas != nil }
    try await waitFor { w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
    w.setContentSize(NSSize(width: 1100, height: 680))
    w.center()
    try await snap("light", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "compact layout")
    w.setContentSize(NSSize(width: 930, height: 590))
    try await snap("compact", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "minimum window alignment")
    w.setContentSize(NSSize(width: 1100, height: 680))
    m.find()
    m.navigator.query = "let"
    try await snap("find", w)
    m.closeFind()
    m.showBranch = .target
    await pause(400)
    m.showBranch = nil
    let n3 = m.revision
    m.advance(-1)
    try await waitFor { m.revision > n3 }
    let n4 = m.revision
    m.refresh()
    try await waitFor { m.revision > n4 && !m.busy }
    try check(m.viewed, "persistent viewed flag")
    try check(m.includesLocal && m.includesCommits && !m.hasFileFilters, "no active filters")
    m.unseen = true
    try check(m.hasFileFilters && !m.hasSourceFilter, "hide reviewed filter")
    let next = m.visible.first
    if let next { m.select(next) }
    try await waitFor { m.pending == nil }
    let path = m.current?.path
    let query = path.map { ($0 as NSString).lastPathComponent } ?? ""
    m.filter = query
    let n5 = m.revision
    m.setLocal(false)
    try await waitFor { m.revision > n5 }
    try check(m.includesCommits && !m.includesLocal && m.diff?.working == false, "commits only")
    try check(m.unseen && m.filter == query && m.hasSourceFilter, "filters compose with search")
    if let path, m.files.contains(where: { $0.path == path }) {
      try check(m.current?.path == path, "changing source retains matching file")
    }
    m.setCommits(false)
    try check(m.scope == .branch && !m.busy, "at least one source stays enabled")
    m.resetFileFilters()
    try await waitFor { !m.busy && m.pending == nil }
    try check(
      !m.hasFileFilters && m.scope == .all && m.filter == query && m.current?.path == path,
      "filter reset preserves search and file")
    m.filter = ""
    m.setLocal(false)
    try await waitFor { !m.busy && m.pending == nil }
    let n6 = m.revision
    if let commit = m.diff?.commits.first?.ref {
      m.chooseRef(commit, for: .commit)
      try await waitFor { m.revision > n6 }
      try check(m.diff?.end == commit && !m.hasFileFilters, "commit picker")
      m.unseen = true
      m.resetFileFilters()
      try check(m.commit == commit && !m.hasFileFilters && !m.busy, "reset keeps selected commit")
    }
    m.setLocal(true)
    try await waitFor { !m.busy }
    try check(
      m.commit.isEmpty && m.includesLocal && m.includesCommits && m.diff?.working == true,
      "both sources again")
    if let commit = m.diff?.commits.first?.ref {
      m.chooseRef(commit, for: .commit)
      try await waitFor { !m.busy }
      try check(
        !m.includesLocal && m.includesCommits && m.diff?.working == false,
        "single commit excludes local changes")
      m.chooseRef("", for: .commit)
      try await waitFor { !m.busy }
      try check(m.includesLocal && m.includesCommits, "restore sources after one commit")
    }
    let prior = m.current?.path
    m.setCommits(false)
    try await waitFor { !m.busy }
    try check(m.includesLocal && !m.includesCommits && m.diff?.working == true, "local only")
    m.setLocal(false)
    try check(!m.busy && m.scope == .local, "local cannot be the last source turned off")
    print("Source combinations, single commit and empty selection guard passed")
    try await snap("local", w)
    let empty = m.files.isEmpty
    if empty { try check(!m.allReviewed, "empty comparison is not complete") }
    m.resetFileFilters()
    try await waitFor { !m.busy && m.pending == nil }
    try check(m.scope == .all && !m.hasFileFilters, "restore both sources")
    if empty { try check(m.current?.path == prior, "empty local result keeps last file") }
    print("Combined file filters, reset, search and selection passed")
    for i in m.files.indices where !m.reviewed.contains(i) {
      try check(!m.allReviewed, "remaining files keep the progress bar")
      m.select(i)
      try await waitFor { m.selection == i && m.pending == nil }
      m.mark()
    }
    try check(m.allReviewed, "last mark completes the comparison")
    try await snap("completed", w)
    m.unseen = true
    try check(m.rows.isEmpty && m.allReviewed, "hidden reviewed files still count")
    m.mark()
    try check(!m.allReviewed && m.visible.count == 1, "removing a mark restores progress")
    try await snap("reopened", w)
    print("Review completion, filtering and reopening passed")
    monitor.choices = StyleChoices()
    m.unseen = false
    w.setContentSize(NSSize(width: 1410, height: 820))
    m.select(first)
    m.setSplit(false)
    try await waitFor {
      m.pending == nil && m.selection == first && m.navigator.canvas?.drawnRevision == m.revision
    }
    let board = m.discussions
    guard let unified = m.navigator.canvas,
      let removed = m.patch.rows.firstIndex(where: { $0.first?.kind == .deletion }),
      unified.positions.indices.contains(removed)
    else { throw Problem("Expected a text replacement for the review fixture") }
    guard let firstNew = m.patch.rows.firstIndex(where: { $0.first?.kind == .addition }),
      let nextNew = m.patch.rows.indices.first(where: {
        $0 > firstNew && m.patch.rows[$0].first?.new != nil
      }),
      let firstNumber = m.patch.rows[firstNew].first?.new,
      let lastNumber = m.patch.rows[nextNew].first?.new
    else { throw Problem("Expected contiguous changed and context lines.") }
    func spot(_ index: Int) -> NSPoint { NSPoint(x: 8, y: unified.positions[index] + 3) }
    unified.hoverForTest(LineKey(old: false, number: firstNumber))
    try await snap("review-hover", w)
    try check(unified.beginComment(at: spot(nextNew)), "start reverse range")
    unified.dragComment(to: spot(firstNew))
    unified.endComment()
    try check(
      board.composing?.startLine == firstNumber && board.composing?.line == lastNumber,
      "reverse drag")
    board.reset()
    try check(unified.comment(at: spot(nextNew)), "start range")
    board.text = "Сохрани этот текст"
    try check(unified.beginComment(at: spot(firstNew), extending: true), "extend via Shift")
    unified.endComment()
    try check(
      board.composing?.startLine == firstNumber && board.composing?.line == lastNumber
        && board.text == "Сохрани этот текст", "Shift preserves input")
    board.reset()
    print("Line ranges, reverse drag, hover and Shift passed")
    try check(!unified.comment(at: NSPoint(x: 8, y: 4)), "hunk is not a code line")
    try check(
      unified.comment(at: NSPoint(x: 8, y: unified.positions[removed] + 2)), "gutter opens composer"
    )
    try check(
      board.composing?.side == .old && board.composing?.line == m.patch.rows[removed][0].old,
      "deleted line anchor")
    board.text = "Проверь, как этот вызов работает без второго аргумента."
    try await snap("review-compose", w)
    try check(
      board.inline && !board.visible && (unified.discussions.frame("new")?.height ?? 0) > 90,
      "editor under deleted line")
    await board.save(asDraft: true)
    try check(board.drafts == 1 && board.error == nil, "save pending review")
    m.setSplit(true)
    try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    guard let splitCanvas = m.navigator.canvas,
      let inserted = m.patch.rows.firstIndex(where: { $0.last?.kind == .addition })
    else { throw Problem("Expected a split addition.") }
    var point: NSPoint {
      NSPoint(x: floor(splitCanvas.bounds.width / 2) + 8, y: splitCanvas.positions[inserted] + 2)
    }
    try check(
      splitCanvas.comment(at: point) && board.composing?.side == .new, "right column anchor")
    board.text = "Добавь проверку для пустого значения."
    await board.save()
    guard let review = board.review, let thread = review.threads.first,
      let message = thread.messages.first
    else { throw Problem("Missing saved review") }
    try check(
      review.threads.count == 2 && board.drafts == 1 && thread.published,
      "one private draft plus a live comment")
    let client = ReviewClient(
      executable: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(ReviewTarget.helperName)"),
      database: board.location, clientInfo: ["name": "codex_cli_rs", "version": "1"])
    let secondClient = ReviewClient(
      executable: client.executable, database: board.location,
      clientInfo: ["name": "claude-code", "version": "1"])
    let threadQuery = ["worktree": m.path, "branch": review.scope.branch]
    let published = try client.call("list_threads", threadQuery)
    try check(
      (published["threads"] as? [Any])?.count == 1,
      "MCP finds the new comment without seeing a private draft")
    try await snap("review-drafts", w)
    guard let draft = board.threads.first(where: { !$0.published }) else {
      throw Problem("No draft")
    }
    await board.apply(.publish, to: draft)
    try check(board.drafts == 0 && board.openCount == 2, "publish an individual draft")
    let both = try client.call("list_threads", threadQuery)
    try check((both["threads"] as? [Any])?.count == 2, "both visible")
    let answer = try client.call(
      "reply",
      [
        "review_id": review.id, "thread_id": thread.id,
        "after_message_id": message.id, "agent_name": "Atlas",
        "body": "Добавил проверку и тест для пустой строки.",
      ])
    _ = try secondClient.call(
      "reply",
      [
        "review_id": review.id, "thread_id": thread.id,
        "after_message_id": answer["id"]!, "agent_name": "Reviewer",
        "body": "Проверил оба случая. Тесты для пустой строки и nil проходят.",
      ])
    board.sync()
    try check(board.unread.contains(thread.id), "agent reply observed")
    try await reviewContinuity(thread.anchor, scope: review.scope)
    try check(
      MCPActivity.last(.codex, database: board.location)?.version == MCPActivity.serverVersion,
      "reports successful Codex tool call")
    try await snap("review-thread", w)
    guard let active = board.threads.first(where: { $0.id == thread.id }),
      let expanded = splitCanvas.discussions.frame(thread.id)
    else { throw Problem("Missing inline thread.") }
    try check(
      active.messages.map(\.displayName) == [english ? "You" : "Вы", "Atlas", "Reviewer"]
        && active.messages.compactMap(\.clientLabel) == ["Codex", "Claude Code"],
      "both MCP client names and aliases reach the inline thread")
    guard let card = splitCanvas.subviews.first(where: { $0.frame == expanded }) else {
      throw Problem("Missing displayed discussion card.")
    }
    try await snap("agents", w, delay: 0, card: card)
    try check(
      active.messages.count == 3 && expanded.height > 100
        && expanded.minY >= splitCanvas.positions[inserted] + 12,
      "agent reply directly below source line")
    try check(
      splitCanvas.alignmentError < 1 && expanded.maxY <= splitCanvas.positions[inserted + 1] + 1,
      "inline spacing and alignment")
    try check(splitCanvas.comment(at: point), "click at current gutter position")
    try check(board.isCollapsed(active), "fold at gutter")
    try check(board.unread.isEmpty, "fold marks the agent reply as read")
    board.toggle(draft)
    try await snap("review-collapsed", w)
    try check(
      (splitCanvas.discussions.frame(thread.id)?.height ?? 0) < expanded.height,
      "folding reduces height")
    try check(splitCanvas.comment(at: point) && !board.isCollapsed(active), "expand at gutter")
    board.show(active, inPlace: true)
    board.text = "Спасибо, проверю."
    board.foldAll(true)
    try check(
      board.inline && !board.isCollapsed(active) && board.text == "Спасибо, проверю.",
      "fold all preserves active editor")
    board.foldAll(false)
    try await snap("review-answer", w)
    try check(
      board.inline && board.active?.id == active.id
        && (splitCanvas.discussions.frame(thread.id)?.height ?? 0) > expanded.height,
      "inline reply box")
    await board.apply(.reply(board.text), to: active)
    guard let follow = board.threads.first(where: { $0.id == thread.id }) else {
      throw Problem("Lost updated discussion")
    }
    try check(follow.messages.count == 4 && follow.needsReply, "followup for agent")
    await board.apply(.resolve(true), to: follow)
    try await snap("review-resolved", w)
    try check(
      board.openCount == 1 && board.isCollapsed(follow)
        && board.markers(version: m.currentVersion).count == 2,
      "resolve inline retains compact marker")
    let all = try client.call("list_threads", threadQuery)
    try check(
      (all["threads"] as? [[String: Any]])?.contains(where: {
        $0["status"] as? String == "resolved"
      }) == true, "agent sees resolved thread")
    m.setSplit(false)
    try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    try check(
      m.navigator.canvas?.discussions.frame(thread.id) != nil && board.isCollapsed(follow),
      "preserve folding across layouts")
    try check(board.markers(version: "replaced file").isEmpty, "no markers on unrelated revisions")
    m.newComment()
    try check(board.composing?.side == .file && board.composing?.line == nil, "file comment")
    board.text = "Несохранённое сообщение"
    m.openThread(thread)
    try check(
      board.composing?.side == .file && board.text == "Несохранённое сообщение"
        && board.error != nil, "preserve in-progress comment")
    board.reset()
    m.refresh()
    try await waitFor { !m.busy && m.pending == nil }
    try check(board.openCount == 1 && board.review?.id == review.id, "review survives reload")
    if let closed = board.threads.first(where: { $0.resolved }) {
      await board.apply(.resolve(false), to: closed)
    }
    try check(board.openCount == 2, "reopen thread")
    board.visible = false
    m.setSplit(true)
    try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    guard let rangeCanvas = m.navigator.canvas,
      let a = m.patch.rows.firstIndex(where: { $0.last?.new == firstNumber }),
      let b = m.patch.rows.firstIndex(where: { $0.last?.new == lastNumber })
    else {
      throw Problem("Split range missing.")
    }
    let right = floor(rangeCanvas.bounds.width / 2) + 8
    try check(
      rangeCanvas.beginComment(at: NSPoint(x: right, y: rangeCanvas.positions[a] + 3)),
      "right side drag")
    rangeCanvas.dragComment(to: NSPoint(x: 8, y: rangeCanvas.positions[b] + 3))
    rangeCanvas.endComment()
    try check(
      board.composing?.side == .new && board.composing?.startLine == firstNumber
        && board.composing?.line == lastNumber, "side locked during drag")
    board.text = "Проверь этот диапазон."
    await board.save()
    try await snap("review-range", w)
    if let rangeThread = board.threads.first(where: { $0.anchor.startLine == firstNumber }) {
      board.toggle(rangeThread)
      try await snap("review-range-folded", w)
      try check(
        board.isCollapsed(rangeThread)
          && rangeCanvas.discussions.highlights[LineKey(old: false, number: firstNumber)] != nil
          && rangeCanvas.discussions.highlights[LineKey(old: false, number: lastNumber)] != nil,
        "collapsed thread keeps range highlighted")
      await board.apply(.resolve(true), to: rangeThread)
      try await snap("review-range-resolved", w)
      let mark = rangeCanvas.discussions.highlights[LineKey(old: false, number: firstNumber)]
      try check(mark?.open == false && mark?.first == true, "resolved range has a muted bracket")
      guard let resolved = board.threads.first(where: { $0.id == rangeThread.id }) else {
        throw Problem("Missing resolved range")
      }
      await board.apply(.resolve(false), to: resolved)
      board.showClosed = false
    }
    let ranged = try client.call("list_threads", threadQuery)
    let rangeJSON = (ranged["threads"] as? [[String: Any]])?.last?["anchor"] as? [String: Any]
    try check(
      rangeJSON?["startLine"] as? Int == firstNumber && rangeJSON?["line"] as? Int == lastNumber
        && rangeCanvas.alignmentError < 1, "range sent to MCP and aligned")
    print("Split ranges, persistence, line alignment and MCP passed")
    _ = try client.call(
      "reply",
      [
        "review_id": review.id, "thread_id": draft.id, "after_message_id": draft.messages[0].id,
        "body": "Без аргумента используется значение по умолчанию.",
      ])
    board.sync()
    guard let automatic = board.threads.first(where: { $0.id == draft.id }),
      automatic.messages.last?.displayName == "Codex", automatic.messages.last?.clientLabel == nil
    else { throw Problem("Missing automatic client name") }
    board.visible = true
    try await snap("agent-list", w)
    m.nextReply()
    try check(
      board.focusedThread == automatic.id && board.panelThread == nil && board.unread.isEmpty,
      "jump to inline and keep inspector list")
    try await snap("agent-auto", w)
    if let multi = board.threads.first(where: { $0.id == thread.id }) {
      m.openThread(multi)
      try await snap("agent-detail", w)
    }
    print(
      "Automatic client names and per-message agent names passed for inline threads and inspector")
    print(
      "Draft and submitted threads, old/new gutters, agent reply, resolve and stale markers passed")
    if let demo = demo ?? ProcessInfo.processInfo.environment["DIFFSIDE_DEMO_REPO"] {
      try await tabTests(w, demo: demo)
    }
    print("Native UI checks passed")
  }
}

// The writer uses an isolated disposable defaults domain. The production reader sees
// exactly the same cross-process update path it would see when Xcode publishes changes.
@MainActor private func checkAppearance(_ m: Review, _ window: NSWindow) async throws {
  let domain = "local.diffside.appearance-test." + UUID().uuidString
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let settingsFile = root.appendingPathComponent("test.plist")
  let themeFile = root.appendingPathComponent("Appearance Fixture.xcworkspacecolortheme")
  let style = ThemeMonitor.shared
  let note = m.revision
  let selected = m.selection
  let settings = UserDefaults(suiteName: domain)!
  defer {
    style.choices = StyleChoices()
    style.use(ThemeReader(source: .installed()))
    settings.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
  func require(_ success: Bool, _ what: String) throws {
    if !success { throw Problem("Appearance failed: " + what) }
  }
  func until(_ what: String, _ success: () -> Bool) async throws {
    for _ in 0..<72 {
      if success() {
        try await Task.sleep(for: .milliseconds(180))
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Problem(
      "Timeout: " + what + "; got " + style.settings.dark.codeFont.name + " / "
        + String(style.settings.mode))
  }
  func writeTheme(_ lightness: Double) throws {
    let color: Fields = [
      "chroma": ["exact": 0.0], "hue": ["radians": 0.0], "lightness": ["exact": lightness],
    ]
    let saved: Fields = [
      "recipe": ["background": ["customColor": color], "colorScheme": "dark", "palette": Fields()]
    ]
    try JSONSerialization.data(withJSONObject: saved).write(to: themeFile, options: .atomic)
  }
  func publish(_ mode: Int, _ name: String, _ size: Double) throws {
    let theme: Fields = [
      "dark": ["savedRecipe": ["_0": XcodeThemes.recipeID("Appearance Fixture").uuidString]],
      "light": ["default": Fields()],
    ]
    let face: Fields = ["size": size, "variant": ["identifier": name]]
    let other: Fields = ["size": 11, "variant": ["identifier": "SFMono-Light"]]
    let contents: Fields = [
      "content": ["custom": ["dark": mode == 2 ? face : other, "light": mode == 1 ? face : other]]
    ]
    let fonts: [Any] = [
      ["code": Fields()], ["displayModes": [["standard": Fields()], contents] as [Any]],
    ]
    let config: Fields = [
      "IDEAppearance": mode,
      "DVTWorkspaceThemeSettings": try JSONSerialization.data(withJSONObject: theme),
      "DVTWorkspaceGlobalFontRecipe": try JSONSerialization.data(withJSONObject: ["fonts": fonts]),
    ]
    try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0).write(
      to: settingsFile)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
    task.arguments = ["import", domain, settingsFile.path]
    try task.run()
    task.waitUntilExit()
    try require(task.terminationStatus == 0, "isolated preferences")
  }
  func fonts(_ name: String, _ size: Double) -> Bool {
    let fonts = m.navigator.canvas?.renderedFonts ?? []
    return fonts.count == 2 && fonts.allSatisfy { $0.fontName == name && $0.pointSize == size }
  }
  let installed = XcodeThemes.installed()
  print(
    "Actual installed editor:", style.settings.dark.name, style.settings.dark.codeFont.name,
    style.settings.dark.codeFont.size)
  try writeTheme(0.25)
  try publish(2, "Menlo-Regular", 17)
  style.use(
    ThemeReader(source: XcodeThemes(user: root, builtIn: installed.builtIn), domain: domain))
  try await until("first switch") {
    fonts("Menlo-Regular", 17) && style.settings.dark.name == "Appearance Fixture"
  }
  let oldColor = m.navigator.canvas?.renderedBackground
  try writeTheme(0.37)
  try await until("same filename color change") {
    m.navigator.canvas?.renderedBackground != oldColor
  }
  try publish(1, "Monaco", 14)
  try await until("external font + appearance") {
    fonts("Monaco", 14) && style.scheme == .light
      && window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
  }
  style.setFontSync(false, scheme: .light)
  style.choices.font = EditorFont("Menlo-Bold", 16)
  try await until("manual font") { fonts("Menlo-Bold", 16) }
  try publish(2, "Menlo-Regular", 19)
  try await until("theme-only sync") { style.scheme == .dark && fonts("Menlo-Bold", 16) }
  style.setThemeSync(false)
  style.choices.mode = 1
  style.setFontSync(true, scheme: .light)
  try await until("font-only sync") { style.scheme == .light && fonts("Menlo-Regular", 19) }
  style.setFontSync(false, scheme: .light)
  try await until("remembered font") { fonts("Menlo-Bold", 16) }
  let frozen = style.theme(for: .light)
  try publish(2, "Monaco", 22)
  try await Task.sleep(for: .milliseconds(2050))
  try require(frozen == style.theme(for: .light) && fonts("Menlo-Bold", 16), "opt out")
  let saved = ThemeMonitor(defaults: settings)
  saved.choices = style.choices
  try require(ThemeMonitor(defaults: settings).choices == style.choices, "restore manual choices")
  style.setThemeSync(true)
  style.setFontSync(true, scheme: .dark)
  try await until("sync back on") { style.scheme == .dark && fonts("Monaco", 22) }
  try require(
    m.revision == note && m.selection == selected && m.viewed, "preserved diff and review marks")
  try require((m.navigator.canvas?.alignmentError ?? 200) < 1, "alignment on font change")
  print(
    "Live updates, independent settings, disabled sync, persistence, split alignment and unchanged Git revision passed"
  )
}
