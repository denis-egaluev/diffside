import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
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
    await board.attach(scope)
    board.filter = .new
    try check(
      board.openCount == 20 && board.filteredThreads.count == 2, "two unread replies out of twenty")
    let first = board.filteredThreads[0]
    board.show(first)
    board.text = "Несохранённый ответ"
    try check(await board.flushDraft(), "checkpoint in-progress reply")
    let other = Discussions(testLocation: board.location)
    await other.attach(scope)
    other.start(anchor)
    other.text = "Частное замечание"
    try check(await other.flushDraft(), "checkpoint second tab")
    let reviewID = board.review!.id
    try await waitFor { (try? db.readMessages(in: reviewID).count) == 1 }
    let relaunched = Discussions(testLocation: board.location)
    relaunched.owner = board.owner
    await relaunched.attach(scope)
    try check(
      relaunched.active?.id == first.id && relaunched.text == board.text
        && relaunched.unread.count == 1, "restore reply, receipts and correct tab")
    let reopened = Discussions(testLocation: board.location)
    reopened.owner = other.owner
    await reopened.attach(scope)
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
    try await waitFor { (try? db.readMessages(in: reviewID).count) == 2 }
    let last = Discussions(testLocation: board.location)
    await last.attach(scope)
    last.filter = .waiting
    try check(last.unread.isEmpty && last.filteredThreads.count == 18, "receipts survive reopen")
    try check(
      last.unreadPaths.isEmpty && board.unreadPaths.contains(anchor.path),
      "file badge follows receipts")
    await board.sync()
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

  func discussions(_ w: NSWindow) async throws {
    guard let first = m.visible.first else { throw Problem("Missing file") }
    m.reviewFilter = .all
    w.setContentSize(NSSize(width: 1410, height: 820))
    m.select(first)
    m.setSplit(false)
    try await waitFor {
      m.pending == nil && m.selection == first && m.navigator.canvas?.drawnRevision == m.revision
    }
    let board = m.discussions
    guard let unified = m.navigator.canvas,
      let removed = m.patch.rows.firstIndex(where: { $0.first?.kind == .deletion }),
      let oldNumber = m.patch.rows[removed].first?.old,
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
    try await capture("review-hover", w)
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
      board.composing?.side == .old && board.composing?.line == oldNumber,
      "deleted line anchor")
    board.text = english ? "How did we get 42 minutes?" : "Как мы получили 42 минуты?"
    try await waitFor { (unified.discussions.frame("new")?.height ?? 0) > 90 }
    try check(unified.discussions.lineReference("new") == "−\(oldNumber)", "unified deletion sign")
    try await capture("review-compose", w)
    try check(
      board.inline && !board.visible && (unified.discussions.frame("new")?.height ?? 0) > 90,
      "editor under deleted line")
    await board.save(asDraft: true)
    try check(board.drafts == 1 && board.error == nil, "save pending review")
    guard let draft = board.threads.first(where: { !$0.published }) else {
      throw Problem("No draft")
    }
    m.setSplit(true)
    try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
    guard let splitCanvas = m.navigator.canvas,
      let inserted = m.patch.rows.firstIndex(where: { $0.last?.kind == .addition })
    else { throw Problem("Expected a split addition.") }
    try check(
      splitCanvas.discussions.lineReference(draft.id) == "L\(oldNumber)", "left draft after layout switch")
    var point: NSPoint {
      NSPoint(x: floor(splitCanvas.bounds.width / 2) + 8, y: splitCanvas.positions[inserted] + 2)
    }
    try check(
      splitCanvas.comment(at: point) && board.composing?.side == .new, "right column anchor")
    try await waitFor { splitCanvas.discussions.frame("new") != nil }
    try check(splitCanvas.discussions.lineReference("new") == "R\(firstNumber)", "right composer")
    try await capture("review-split-compose", w, card: splitCanvas)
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
    try await capture("review-drafts", w)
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
    await board.sync()
    try check(board.unread.contains(thread.id), "agent reply observed")
    try await reviewContinuity(thread.anchor, scope: review.scope)
    try check(
      MCPActivity.last(.codex, database: board.location)?.version == MCPActivity.serverVersion,
      "reports successful Codex tool call")
    try await waitFor { (splitCanvas.discussions.frame(thread.id)?.height ?? 0) > 100 }
    try await capture("review-thread", w)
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
    try await capture("agents", w, delay: 0, card: card)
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
    try await waitFor { (splitCanvas.discussions.frame(thread.id)?.height ?? expanded.height) < expanded.height }
    try await capture("review-collapsed", w)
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
    try await waitFor { (splitCanvas.discussions.frame(thread.id)?.height ?? 0) > expanded.height }
    try check(
      splitCanvas.discussions.lineReference(thread.id) == "R\(firstNumber)", "reopened right thread")
    try await capture("review-answer", w)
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
    try await capture("review-resolved", w)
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
    try check(
      m.navigator.canvas?.discussions.lineReference(thread.id) == "+\(firstNumber)",
      "restore unified sign")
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
    try await waitFor { rangeCanvas.discussions.frame("new") != nil }
    try check(
      rangeCanvas.discussions.lineReference("new") == "R\(firstNumber)–\(lastNumber)",
      "right range in a full-width composer")
    board.text = "Проверь этот диапазон."
    await board.save()
    try await capture("review-range", w)
    if let rangeThread = board.threads.first(where: { $0.anchor.startLine == firstNumber }) {
      board.toggle(rangeThread)
      try await waitFor { rangeCanvas.discussions.highlights[LineKey(old: false, number: firstNumber)] != nil }
      try await capture("review-range-folded", w)
      try check(
        board.isCollapsed(rangeThread)
          && rangeCanvas.discussions.highlights[LineKey(old: false, number: firstNumber)] != nil
          && rangeCanvas.discussions.highlights[LineKey(old: false, number: lastNumber)] != nil,
        "collapsed thread keeps range highlighted")
      await board.apply(.resolve(true), to: rangeThread)
      try await waitFor { rangeCanvas.discussions.highlights[LineKey(old: false, number: firstNumber)]?.open == false }
      try await capture("review-range-resolved", w)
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
    await board.sync()
    guard let automatic = board.threads.first(where: { $0.id == draft.id }),
      automatic.messages.last?.displayName == "Codex", automatic.messages.last?.clientLabel == nil
    else { throw Problem("Missing automatic client name") }
    board.visible = true
    try await capture("agent-list", w)
    m.nextReply()
    try check(
      board.focusedThread == automatic.id && board.panelThread == nil && board.unread.isEmpty,
      "jump to inline and keep inspector list")
    try await capture("agent-auto", w)
    if let multi = board.threads.first(where: { $0.id == thread.id }) {
      m.openThread(multi)
      try await capture("agent-detail", w)
    }
    print(
      "Automatic client names and per-message agent names passed for inline threads and inspector")
    print(
      "Draft and submitted threads, old/new gutters, agent reply, resolve and stale markers passed")
  }
}
