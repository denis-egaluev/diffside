import Testing
import DiffsideCore
import Foundation

private func mustFail(_ body: () throws -> Void) throws {
  do { try body() } catch { return }
  throw Problem("Expected rejection.")
}

struct ReviewTests {
  private func version(
    _ key: String, path: String = "Sample.swift", worktree: String = "/example",
    branch: String = "topic", base: String = "main", target: String = "HEAD", commit: String = "",
    mode: String = "all", ignore: Bool = false
  ) -> ReviewVersion {
    let scope = DiscussionScope(
      worktree: worktree, branch: branch, base: base, target: target, commit: commit)
    return ReviewVersion(scope: scope, mode: mode, ignore: ignore, path: path, key: key)
  }

  @Test("Migrate exact checkmarks, expire history and cap recent state")
  func history() throws {
    let now = Date()
    let old = now.addingTimeInterval(-Preferences.historyLifetime - 1)
    let original = """
      {"recent":["/example"],"bases":{"/example":"main"},"seen":["keep","unstaged"],
       "split":false,"wrap":true,"tree":true,"size":13,"context":3}
      """
    var migrated = try JSONDecoder().decode(Preferences.self, from: Data(original.utf8))
    migrated.cleanHistory(now: now)
    let keep = version("keep")
    let prior = ReviewProgress(
      [keep, version("other")], marks: migrated.marks, keys: ["unstaged", "other"])
    #expect(prior.reviewed == [0] && prior.changed.isEmpty)
    migrated.cleanHistory(now: now, revisited: [keep], migrations: prior.migrations)
    #expect(migrated.marks.map(\.value) == [keep])
    #expect(ReviewProgress([version("edit")], marks: migrated.marks).changed == [0])
    migrated.mark(version("expire", path: "old"), viewed: true, now: old)
    migrated.visit("/old", now: old)
    migrated.bases["/old"] = "main"
    migrated.cleanHistory(now: now)
    #expect(migrated.marks.map(\.value) == [keep] && migrated.recent == ["/example"])
    #expect(migrated.bases == ["/example": "main"])
    for n in 0..<1502 { migrated.mark(version("v", path: "k\(n)"), viewed: true) }
    #expect(migrated.marks.count == 1500)
    #expect(migrated.marks.first?.value == version("v", path: "k2"))
    migrated.mark(version("v", path: "k1499"), viewed: false)
    #expect(migrated.marks.count == 1499)
  }

  @Test("The latest review wins after a restart, even if an earlier version returns")
  func latestReview() throws {
    var history = Preferences()
    let first = version("before")
    let last = version("after")
    let new = version("unseen", path: "New.swift")
    history.mark(first, viewed: true)
    #expect(ReviewProgress([last, new], marks: history.marks).changed == [0])
    history.mark(last, viewed: true)
    #expect(history.marks.count == 1)
    let data = try JSONEncoder().encode(history)
    let json = String(decoding: data, as: UTF8.self)
    #expect(!json.contains("after") && !json.contains("Sample.swift"))
    var restored = try JSONDecoder().decode(Preferences.self, from: data)
    restored.cleanHistory(now: Date())
    let reverted = ReviewProgress([new, first], marks: restored.marks)
    #expect(reverted.changed == [1] && reverted.reviewed.isEmpty)
    let unchanged = ReviewProgress([last, new], marks: restored.marks)
    #expect(unchanged.reviewed == [0] && unchanged.changed.isEmpty)
    restored.mark(last, viewed: false)
    #expect(restored.marks.isEmpty)
  }

  @Test("Only the same comparison queues changes, while identical source views share marks")
  func comparisonIsolation() {
    var history = Preferences()
    history.mark(version("first"), viewed: true)
    let other = [
      version("edit", worktree: "/linked"), version("edit", branch: "second"),
      version("edit", base: "develop"), version("edit", target: "feature"),
      version("edit", commit: "abc"), version("edit", ignore: true),
      version("edit", mode: "branch"), version("edit", mode: "local"),
      version("first", worktree: "/linked"), version("first", base: "develop"),
    ]
    let unrelated = ReviewProgress(other, marks: history.marks)
    #expect(unrelated.reviewed.isEmpty && unrelated.changed.isEmpty)
    let sources = ReviewProgress([version("first", mode: "branch")], marks: history.marks)
    #expect(sources.reviewed == [0] && sources.changed.isEmpty)
    history.mark(version("edit", mode: "branch"), viewed: true)
    let original = ReviewProgress([version("edit")], marks: history.marks)
    #expect(original.changed == [0] && original.reviewed.isEmpty)
  }

  @Test("Agent-created threads, identity and one-time navigation")
  func agentReview() throws {
    let fixture = try Fixtures("comments")
    defer { fixture.remove() }
    let dir = fixture.folder
    let old = Date().addingTimeInterval(-Preferences.historyLifetime - 1)
    let url = dir.appendingPathComponent("reviews.sqlite3")
    let db = try ReviewStore(url: url)
    let clientCheck = ReviewClient(
      executable: Fixtures.helper, database: url)
    let tree = dir.appendingPathComponent("comments").resolvingSymlinksInPath().path
    let filename = "Пример файла.swift"
    let params: [String: Any] = [
      "worktree": tree, "path": filename, "base": "main", "start_line": 2, "line": 3,
      "body": "Проверить несколько строк",
    ]
    let agent = try clientCheck.call("create_thread", params)
    #expect(agent["status"] as? String == "agent_opened")
    #expect(agent["needsReply"] as? Bool == false)
    let fileThread = try clientCheck.call(
      "create_thread", ["worktree": tree, "path": filename, "body": "Про файл"])
    try #require(
      (fileThread["anchor"] as? [String: Any])?["side"] as? String == "file", "file-level thread")
    let local = try clientCheck.call(
      "create_thread", params.merging(["mode": "local", "path": "New.txt"]) { _, rhs in rhs })
    try #require(
      (local["anchor"] as? [String: Any])?["excerpt"] as? String == "two\nthree", "untracked file"
    )
    let failures: [[String: Any]] = [
      ["line": 29], ["line": 99], ["start_line": 4], ["start_line": 0], ["side": "invalid"],
      ["mode": "local", "target": "main"], ["path": "../other"], ["base": "no-such-ref"],
      ["line": true], ["body": " "], ["agent_name": " "], ["agent_name": "Вы"],
      ["agent_name": "x\u{202e}y"], ["agent_name": String(repeating: "A", count: 49)],
      ["agent_name": 4],
    ]
    for overrides in failures {
      _ = try clientCheck.call(
        "create_thread", params.merging(overrides) { _, rhs in rhs }, expectError: true)
    }
    let resolved = try ReviewTarget.resolve(
      worktree: tree, base: nil, target: nil, mode: nil, commit: nil, path: filename, side: "new",
      line: 3, startLine: 2)
    let activeReview = try #require(try db.discussion(resolved.scope))
    try #require(
      activeReview.threads.count == 3
        && activeReview.threads.allSatisfy { $0.messages.first?.author == .agent },
      "invalid addresses never create threads")
    let question = try #require(activeReview.threads.first { $0.id == agent["id"] as? String })
    try #require(question.anchor == resolved.anchor, "same version in agent and application")
    try db.change(question, in: activeReview.id, action: .reply("Да, проверь"))
    let pendingAgent = try db.discussion(resolved.scope)!.threads.first(where: {
      $0.id == question.id
    })!
    try #require(pendingAgent.needsReply, "user response to agent thread")
    // The client is announced at initialization. The optional alias is scoped to one message.
    let codex = ReviewClient(
      executable: clientCheck.executable, database: url,
      clientInfo: ["name": "codex-mcp-client", "version": "1"])
    let claude = ReviewClient(
      executable: clientCheck.executable, database: url,
      clientInfo: ["name": "claude-code", "version": "2"])
    let custom = ReviewClient(
      executable: clientCheck.executable, database: url,
      clientInfo: ["name": "test-editor", "title": "Test Editor", "version": "1"])
    let metadata = try codex.call(
      "create_thread", params.merging(["agent_name": " Атлас "]) { _, new in new })
    let firstMessage = try #require((metadata["messages"] as? [Packet])?.first)
    try #require(
      firstMessage["author"] as? String == "agent"
        && firstMessage["client_name"] as? String == "Codex"
        && firstMessage["agent_name"] as? String == "Атлас", "agent-created thread identity")
    let answerArgs: [String: Any] = [
      "review_id": metadata["review_id"]!, "thread_id": metadata["thread_id"]!,
      "after_message_id": firstMessage["id"]!, "body": "Проверил.", "agent_name": "Reviewer",
    ]
    var invalid = answerArgs
    invalid["agent_name"] = "Broken\nname"
    _ = try claude.call("reply", invalid, expectError: true)
    let secondMessage = try claude.call("reply", answerArgs)
    try #require(
      secondMessage["client_name"] as? String == "Claude Code"
        && secondMessage["agent_name"] as? String == "Reviewer",
      "different clients in the same thread")
    let retry = try claude.call("reply", answerArgs)
    try #require(
      retry["id"] as? String == secondMessage["id"] as? String, "retry by same alias and client")
    _ = try codex.call("reply", answerArgs, expectError: true)
    _ = try claude.call(
      "reply", answerArgs.merging(["agent_name": "Other"]) { _, new in new }, expectError: true)
    let unnamed = try custom.call(
      "reply",
      [
        "review_id": metadata["review_id"]!, "thread_id": metadata["thread_id"]!,
        "after_message_id": secondMessage["id"]!, "body": "Вижу.", "client_name": "Spoofed",
      ])
    try #require(
      unnamed["client_name"] as? String == "Test Editor" && unnamed["agent_name"] == nil,
      "title fallback and no tool override")
    let actual = try ReviewStore(url: url).discussion(resolved.scope)!.threads.first {
      $0.id == metadata["id"] as? String
    }!
    try #require(
      actual.messages.map(\.displayName) == ["Атлас", "Reviewer", "Test Editor"]
        && actual.messages[0].clientLabel == "Codex"
        && actual.messages[1].clientLabel == "Claude Code"
        && actual.messages[2].clientLabel == nil, "per-message attribution after reload")
    let listed =
      try custom.call("list_threads", ["worktree": tree])["threads"] as! [[String: Any]]
    let messages =
      listed.first { $0["id"] as? String == actual.id }!["messages"] as! [[String: Any]]
    try #require(
      messages.count == 3 && messages[0]["agent_name"] as? String == "Атлас"
        && messages[1]["client_name"] as? String == "Claude Code", "metadata in list_threads")
    let previous = try JSONDecoder().decode(
      ReviewMessage.self, from: Data(#"{"id":"old","author":"agent","body":"Hi","date":0}"#.utf8))
    try #require(
      previous.displayName == "Агент" && previous.clientName == nil && previous.agentName == nil,
      "old thread decoding")
    try #require(try ReviewMessage(.reviewer, "Hi").displayName == "Вы", "reviewer identity")
    try #require(
      try ReviewMessage(.agent, "Hi", agentName: "codex", clientName: "Codex").clientLabel == nil,
      "no duplicated client name")
    for client in MCPClient.allCases {
      try #require(
        MCPClient.displayName(name: client.rawValue, title: nil) == client.rawValue
          && MCPClient.identify(client.rawValue) == client,
        "canonical client mapping")
    }
    try #require(
      MCPClient.displayName(name: "codex_cli_rs", title: nil) == "Codex"
        && MCPClient.displayName(name: "claude-ai", title: nil) == "Claude Desktop"
        && MCPClient.displayName(name: "  ", title: "bad\nname") == nil,
      "aliases and missing metadata")
    print(
      "MCP identities passed for thread creation, replies, automatic names, multiple clients, retries, storage and legacy data"
    )
    let token = try db.enqueue(resolved)
    try #require(try db.consume(token)?.anchor == resolved.anchor, "open a verified diff")
    try #require(try db.consume(token) == nil, "cannot reuse navigation token")
    let stale = try db.enqueue(resolved, now: old)
    try #require(try db.consume(stale) == nil, "expired navigation")
    print(
      "Agent-created file and range discussions, validation, followups and one-time navigation passed"
    )
  }

  @Test("Line, range, point and area labels")
  func anchors() throws {
    let anchor = ReviewAnchor(
      path: "После.swift", before: "До.swift", side: .old, line: 7,
      excerpt: "return count", start: "base", end: "head", working: true,
      version: "private-version")
    try #require(anchor.label == "До.swift · −7", "old line in the inspector")
    var oldRange = anchor
    oldRange.startLine = 5
    let newRange = ReviewAnchor(
      path: anchor.path, before: anchor.before, side: .new, line: 8,
      excerpt: nil, start: anchor.start, end: anchor.end, working: true,
      version: anchor.version, startLine: 5)
    try #require(
      oldRange.rangeLabel == "Строки 5–7" && oldRange.label == "До.swift · −5–7"
        && newRange.rangeLabel == "Строки 5–8" && newRange.label == "После.swift · +5–8",
      "unified ranges omit the side and inspector ranges keep signs and the correct file")
    var newLine = newRange
    newLine.startLine = nil
    #expect(anchor.splitLineLabel == "L7")
    #expect(newLine.splitLineLabel == "R8")
    #expect(oldRange.splitLineLabel == "L5–7")
    #expect(newRange.splitLineLabel == "R5–8")
    var image = ReviewAnchor(
      path: "Map.png", before: "Map.png", side: .file, line: nil,
      excerpt: nil, start: anchor.start, end: anchor.end, working: true, version: anchor.version)
    try #require(image.imageScope == "Всё изображение", "whole image scope")
    image.imagePoint = ImagePoint(x: 110, y: 86, width: 800, height: 600)
    try #require(image.imageScope == "x 110, y 86 px", "point without a side prefix")
    image.imagePoint?.areaWidth = 40
    image.imagePoint?.areaHeight = 25
    try #require(image.imageScope == "x 110, y 86 · 40 × 25 px", "region without a side prefix")
  }

  @Test("Drafts, replies, conflicts, resolution, removal and pagination")
  func discussionLifecycle() throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let dir = fixture.folder
    let now = Date()
    let old = now.addingTimeInterval(-Preferences.historyLifetime - 1)
    let url = dir.appendingPathComponent("reviews.sqlite3")
    let db = try ReviewStore(url: url)
    let scope = DiscussionScope(
      worktree: dir.resolvingSymlinksInPath().path, branch: "feature", base: "main",
      target: "HEAD", commit: "")
    let scope2 = DiscussionScope(
      worktree: scope.worktree, branch: "other", base: "main", target: "HEAD", commit: "")
    let client = ReviewClient(
      executable: Fixtures.helper, database: url)
    let anchor = ReviewAnchor(
      path: "После.swift", before: "До.swift", side: .old, line: 7,
      excerpt: "return count", start: "base", end: "head", working: true,
      version: "private-version")
    let editor = EditorDraft(
      id: UUID().uuidString, owner: UUID(), scope: scope, anchor: anchor,
      thread: nil, editing: false, text: "частный ответ", date: Date())
    try db.saveDraft(editor)
    try #require(try db.drafts(in: scope) == [editor], "persist unsent editor by scope")
    try #require(try db.drafts(in: scope2).isEmpty, "no cross-scope drafts")
    let record = try db.create(
      in: scope, anchor: anchor, body: "Temporary", published: true,
      draftID: editor.id, snapshot: Data([1, 2, 3]))
    try #require(try db.drafts(in: scope).isEmpty, "publishing consumes saved editor")
    try #require(try db.snapshot(for: record.thread.id) == Data([1, 2, 3]), "private snapshot")
    _ = try db.agentReply(
      review: record.reviewID, id: record.thread.id, after: record.thread.messages[0].id,
      body: "Reply")
    let refreshed = try db.discussion(scope)!.threads[0]
    try db.markRead(refreshed)
    let persisted = try ReviewStore(url: url)
    try #require(
      try persisted.readMessages(in: record.reviewID)[record.thread.id]
        == refreshed.messages.last?.id, "last read persisted")
    try db.change(refreshed, in: record.reviewID, action: .deleteThread)
    try #require(
      try persisted.readMessages(in: record.reviewID).isEmpty, "clear receipt with thread")
    try #require(try persisted.snapshot(for: record.thread.id) == nil, "clear snapshot with thread")
    let tid = try db.create(
      in: scope, anchor: anchor, body: "Проверить ноль\nи пустой список", published: false
    ).thread.id
    try db.create(in: scope2, anchor: anchor, body: "другой контекст", published: false)
    let draft = try db.discussion(scope)!
    let rid = draft.id
    let hidden = try client.call("list_reviews", ["worktree": scope.worktree])
    try #require((hidden["reviews"] as? [Any])?.isEmpty == true, "unpublished review is private")
    _ = try client.call("get_review", ["review_id": rid], expectError: true)
    let args: [String: Any] = [
      "review_id": rid, "thread_id": tid, "after_message_id": draft.threads[0].messages[0].id,
      "body": "Исправил.\nПроверил тестом.",
    ]
    _ = try client.call("reply", args, expectError: true)
    func discover(_ branch: String? = "feature", offset: Int = 0) throws -> [[String: Any]] {
      var input: [String: Any] = ["worktree": scope.worktree, "offset": offset]
      input["branch"] = branch
      return try client.call("list_threads", input)["threads"] as! [[String: Any]]
    }
    func status(_ expected: String, pending: Bool) throws {
      let list = try discover()
      try #require(
        list.count == 1 && list[0]["status"] as? String == expected
          && list[0]["needsReply"] as? Bool == pending, Comment(rawValue: expected))
    }
    try #require(try discover(nil).isEmpty, "no private drafts via discovery")
    try db.change(draft.threads[0], in: rid, action: .publish)
    try status("new", pending: true)
    let found = try discover()[0]
    try #require(
      found["review_id"] as? String == rid && found["thread_id"] as? String == tid
        && found["after_message_id"] as? String == draft.threads[0].messages[0].id
        && (found["anchor"] as? [String: Any])?["version"] == nil, "reply without a manual ID")
    try db.create(in: scope, anchor: anchor, body: "private draft", published: false)
    let other = try client.call("list_reviews", ["worktree": "/different-root"])
    try #require((other["reviews"] as? [Any])?.isEmpty == true, "worktree isolation")
    let publicList = try client.call("list_reviews", ["worktree": scope.worktree])
    try #require(
      (publicList["reviews"] as? [[String: Any]])?.first?["id"] as? String == rid,
      "discover correct review")
    let threadList = try client.call("get_review", ["review_id": rid])
    let text = String(
      decoding: try JSONSerialization.data(withJSONObject: threadList), as: UTF8.self)
    try #require(
      !text.contains("private") && text.contains("До.swift") && text.contains("Проверить ноль"),
      "no drafts or private fingerprints in tool results")
    let beforeReply = try db.published(rid, includeResolved: false).threads[0]
    let version = try db.dataVersion()
    let answer = try client.call("reply", args)
    try #require(
      try db.dataVersion() != version && answer["author"] as? String == "agent", "remote change")
    try status("answered", pending: false)
    let repeated = try client.call("reply", args)
    try #require(answer["id"] as? String == repeated["id"] as? String, "retry safe")
    var conflict = args
    conflict["body"] = "late answer"
    _ = try client.call("reply", conflict, expectError: true)
    try mustFail { try db.change(beforeReply, in: rid, action: .resolve(true)) }
    let fresh = try db.published(rid, includeResolved: false).threads[0]
    try #require(
      fresh.messages.count == 2 && fresh.messages.last?.author == .agent, "two-way conversation")
    try db.change(fresh, in: rid, action: .resolve(true))
    try status("resolved", pending: false)
    try db.change(
      db.published(rid, includeResolved: true).threads[0], in: rid, action: .resolve(false))
    try status("reopened", pending: true)
    try db.change(
      db.published(rid, includeResolved: false).threads[0], in: rid,
      action: .reply("Ещё один вопрос"))
    try status("follow_up", pending: true)
    let asked = try db.published(rid, includeResolved: false).threads[0]
    try #require(asked.needsReply, "reviewer follow-up")
    try db.change(asked, in: rid, action: .resolve(true), now: old)
    _ = try client.call("reply", args, expectError: true)
    try #require(
      try db.published(rid, includeResolved: false).threads.isEmpty, "hidden resolved threads")
    try db.clean(now: now)
    try #require(try db.discussion(scope)?.threads.count == 1, "expired resolved thread removed")
    try #require(try db.discussion(scope2)?.threads.count == 1, "other branch unaffected")
    let live = try db.discussion(scope)!
    try db.change(live.threads[0], in: live.id, action: .publish)
    try db.clean(now: now.addingTimeInterval(2 * Preferences.historyLifetime))
    try #require(try db.discussion(scope)?.threads.count == 1, "open threads never expire")
    let pending = try db.discussion(scope2)!
    try db.change(pending.threads[0], in: pending.id, action: .discard)
    try #require(try db.discussion(scope2) == nil, "last draft removed")
    let removal = try db.create(in: scope2, anchor: anchor, body: "First", published: true)
    try db.change(removal.thread, in: removal.reviewID, action: .reply("Second"))
    try mustFail { try db.change(removal.thread, in: removal.reviewID, action: .deleteThread) }
    let pair = try db.discussion(scope2)!.threads[0]
    try db.change(pair, in: removal.reviewID, action: .deleteMessage(pair.messages[0].id))
    let survivor = try db.published(removal.reviewID, includeResolved: true).threads[0]
    try #require(
      survivor.messages == [pair.messages[1]] && survivor.anchor == anchor,
      "deleting an individual message preserves the remaining messages and anchor")
    try mustFail {
      try db.change(
        survivor, in: removal.reviewID, action: .deleteMessage(survivor.messages[0].id))
    }
    try db.change(survivor, in: removal.reviewID, action: .deleteThread)
    try #require(try db.discussion(scope2) == nil, "empty discussion removed")
    try mustFail { _ = try db.published(removal.reviewID, includeResolved: true) }
    print("Single message, whole thread, stale deletion and MCP visibility passed")
    for i in 1...23 {
      try db.create(in: scope, anchor: anchor, body: "Thread #\(i)", published: true)
    }
    try db.create(in: scope2, anchor: anchor, body: "not feature", published: true)
    let zero = try client.call("list_threads", ["worktree": "/another-worktree"])
    try #require((zero["threads"] as? [Any])?.isEmpty == true, "worktree isolation")
    try #require(try discover("other").count == 1, "other branch found")
    try #require(try discover("feature", offset: 20).count == 4, "branch isolation across pages")
    try #require(try discover(nil, offset: 20).count == 5, "all comparisons on request")
    _ = try client.call("list_threads", ["worktree": "../"], expectError: true)
    _ = try client.call(
      "list_threads", ["worktree": scope.worktree, "offset": -1], expectError: true)
    print(
      "MCP thread discovery, branch filtering, instant publication, visibility and reviewer thread states passed"
    )
    let page = try client.call("get_review", ["review_id": rid])
    let first = page["threads"] as! [[String: Any]]
    try #require(first.count == 20 && page["next_offset"] as? Int == 20, "review pagination")
    let target = first[0]
    let last = (target["messages"] as! [[String: Any]]).last!
    _ = try client.call(
      "reply",
      [
        "review_id": rid, "thread_id": target["id"]!,
        "after_message_id": last["id"]!, "body": "Done",
      ])
    let updated = try client.call("get_review", ["review_id": rid])
    let updatedFirst = updated["threads"] as! [[String: Any]]
    try #require(
      updatedFirst.first?["id"] as? String == target["id"] as? String
        && updatedFirst.first?["needsReply"] as? Bool == false, "stable order and pending state")
    let remaining = try client.call("get_review", ["review_id": rid, "offset": 20])
    let second = remaining["threads"] as! [[String: Any]]
    try #require(
      second.count == 4 && remaining["next_offset"] == nil
        && Set((first + second).compactMap { $0["id"] as? String }).count == 24,
      "no skipped threads")
    _ = try client.call(
      "list_reviews", ["worktree": scope.worktree, "wait_seconds": 46], expectError: true)
    _ = try client.call("get_review", ["review_id": rid, "offset": -1], expectError: true)
    print(
      "Diffside review, migration, expiry, thread isolation, MCP stdio and conflict tests passed")
  }
}
