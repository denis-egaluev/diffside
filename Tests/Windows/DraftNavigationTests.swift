import Foundation
import DiffsideCore
import SQLite3
import Testing
@testable import DiffsideHarness

@MainActor
struct DraftNavigationTests {
  enum Destination: CaseIterable, Sendable {
    case target, base, whitespace, scope, newTab, existingTab
  }

  @Test("A failed checkpoint aborts the entire change", arguments: Destination.allCases)
  func failedTransition(_ destination: Destination) async throws {
    let fixture = try await Task.detached { try Fixtures("comments") }.value
    defer { fixture.remove() }
    let tabs = ReviewTabs(defaults: nil)
    let other = tabs.active
    tabs.newTab()
    let tab = tabs.active
    let path = fixture.folder.appendingPathComponent("comments").path
    tab.open(path)
    try await waitFor { !tab.busy && tab.pending == nil && tab.preview != nil }
    let board = tab.discussions
    let before = try #require(tab.savedTab)
    let original = try #require(tab.diff)
    let originalBase = tab.library.value.bases
    tab.newComment()
    board.text = "Private comment"
    try #require(await board.flushDraft())
    board.text = "Unsent edit"

    var lock: OpaquePointer?
    try #require(sqlite3_open(board.location.path, &lock) == SQLITE_OK)
    defer { sqlite3_close(lock) }
    try #require(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
    let start = ContinuousClock.now
    switch destination {
    case .target: tab.chooseRef(before.scope.base, for: .target)
    case .base: tab.chooseRef("HEAD", for: .base)
    case .whitespace: tab.setIgnoreWhitespace(true)
    case .scope: tab.setScope(.branch)
    case .newTab: tabs.newTab(path)
    case .existingTab: tabs.activate(other)
    }
    #expect(start.duration(to: .now) < .milliseconds(500))
    try await waitFor { board.error != nil }
    #expect(tabs.items.count == 2)
    #expect(tabs.active === tab)
    #expect(tab.diff == original)
    #expect(tab.savedTab?.scope == before.scope)
    #expect(tab.savedTab?.mode == before.mode)
    #expect(tab.ignore == before.ignore)
    #expect(board.scope == before.scope)
    #expect(tab.library.value.bases == originalBase)
    #expect(board.text == "Unsent edit")
    try #require(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    tabs.newTab()
    try await waitFor { tabs.items.count == 3 }
    #expect(tabs.active !== tab)
    #expect(board.savedDrafts.map(\.text) == ["Unsent edit"])
    #expect(tabs.active.discussions.location == board.location)
    tabs.activate(tab)
    #expect(board.text == "Unsent edit")
  }

  @Test("An unsaved draft stays with its hidden version even if the database is locked")
  func hiddenPart() async throws {
    let fixture = try await Task.detached { try Fixtures("index") }.value
    defer { fixture.remove() }
    let tabs = ReviewTabs(defaults: nil)
    let tab = tabs.active
    tab.open(fixture.folder.appendingPathComponent("ReaderKit").path)
    try await waitFor { tab.canReviewPreview }
    tab.advance(1)
    try await waitFor { tab.canReviewPreview && tab.current?.layer == .unstaged }
    let board = tab.discussions
    tab.newComment()
    let anchor = try #require(board.composing)
    var lock: OpaquePointer?
    try #require(sqlite3_open(board.location.path, &lock) == SQLITE_OK)
    defer { sqlite3_close(lock) }
    try #require(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
    board.text = "Private edit"
    tabs.setIncludeUnstaged(false)
    try await waitFor { tab.canReviewPreview && tab.current?.layer == .staged }
    #expect(tab.fileIndex(for: anchor) == nil && tab.fileCount == 1)
    #expect(board.composing == anchor && board.text == "Private edit")
    try #require(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    try #require(await board.flushDraft())
    #expect(board.savedDrafts.first?.anchor == anchor)
  }

  @Test("Typing cancels pending navigation and publishing consumes the latest draft")
  func superseded() async throws {
    let fixture = try await Task.detached { try Fixtures("comments") }.value
    defer { fixture.remove() }
    let tabs = ReviewTabs(defaults: nil)
    let tab = tabs.active
    tab.open(fixture.folder.appendingPathComponent("comments").path)
    try await waitFor { !tab.busy && tab.pending == nil && tab.preview != nil }
    let board = tab.discussions
    tab.newComment()
    board.text = "First"
    tabs.newTab()
    board.text = "Second"
    try #require(await board.flushDraft())
    #expect(tabs.items.count == 1)
    #expect(board.savedDrafts.map(\.text) == ["Second"])
    let observer = Discussions(testLocation: board.location)
    await observer.attach(try #require(board.scope))
    #expect(observer.savedDrafts.count == 1)
    await board.save()
    await observer.sync()
    #expect(observer.threads.first?.messages.first?.body == "Second")
    #expect(observer.savedDrafts.isEmpty)
    #expect(board.savedDrafts.isEmpty)
  }

  @Test("An MCP navigation token survives a failed checkpoint and can be retried")
  func pendingNavigation() async throws {
    let fixture = try await Task.detached { try Fixtures("comments") }.value
    defer { fixture.remove() }
    let tabs = ReviewTabs(defaults: nil)
    let tab = tabs.active
    let path = fixture.folder.appendingPathComponent("comments").path
    tab.open(path)
    try await waitFor { !tab.busy && tab.pending == nil && tab.preview != nil }
    let board = tab.discussions
    let store = try ReviewStore(url: board.location)
    let request = try await Task.detached {
      try ReviewTarget.resolve(
        worktree: path, base: "main", target: nil, mode: nil, commit: nil, path: nil,
        side: nil, line: nil, startLine: nil)
    }.value
    let token = try store.enqueue(request)
    let url = try #require(URL(string: "\(ReviewTarget.scheme)://show/\(token)"))
    tab.newComment()
    board.text = "Private comment"

    var lock: OpaquePointer?
    try #require(sqlite3_open(board.location.path, &lock) == SQLITE_OK)
    defer { sqlite3_close(lock) }
    try #require(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
    tabs.handle(url)
    try await waitFor { board.error != nil }
    #expect(try store.pending(token))
    #expect(tabs.items.count == 1)
    try #require(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    tabs.handle(url)
    try await waitFor { tabs.items.count == 2 && !tabs.active.busy }
    #expect(try !store.pending(token))
    #expect(board.text == "Private comment")
    #expect(tabs.active.discussions.text.isEmpty)
  }

  @Test("A blocked read leaves the main actor free and cannot restore a previous comparison")
  func staleRead() async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let url = fixture.folder.appendingPathComponent("read.sqlite3")
    let store = try ReviewStore(url: url)
    let board = Discussions(testLocation: url)
    func scope(_ branch: String) -> DiscussionScope {
      DiscussionScope(worktree: fixture.folder.path, branch: branch, base: "main", target: "HEAD", commit: "")
    }
    let old = scope("first")
    let next = scope("second")
    let anchor = ReviewAnchor(
      path: "Example.swift", before: "Example.swift", side: .file, line: nil,
      excerpt: nil, start: "A", end: "B", working: false, version: "1")
    try store.create(in: old, anchor: anchor, body: "Old comment", published: true)

    var lock: OpaquePointer?
    try #require(sqlite3_open(url.path, &lock) == SQLITE_OK)
    defer { sqlite3_close(lock) }
    try #require(sqlite3_exec(lock, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK)
    let start = ContinuousClock.now
    let blocked = Task { await board.attach(old) }
    try await waitFor { board.scope == old }
    #expect(start.duration(to: .now) < .milliseconds(500))
    board.leaveIfChanging(to: next)
    try #require(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
    await blocked.value
    #expect(board.review == nil)
    #expect(board.error == nil)
    await board.attach(next)
    #expect(board.threads.isEmpty)
    await board.attach(old)
    #expect(board.threads.count == 1)
  }

  @Test("An overlapping poll does not discard a completed MCP refresh")
  func overlappingRefresh() async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let url = fixture.folder.appendingPathComponent("poll.sqlite3")
    let store = try ReviewStore(url: url)
    let board = Discussions(testLocation: url)
    let scope = DiscussionScope(
      worktree: fixture.folder.path, branch: "topic", base: "main", target: "HEAD", commit: "")
    await board.attach(scope)
    let anchor = ReviewAnchor(
      path: "Example.swift", before: "Example.swift", side: .file, line: nil,
      excerpt: nil, start: "A", end: "B", working: false, version: "1")
    try store.create(in: scope, anchor: anchor, body: "New region", published: true)

    // The visibility observer and the explicit refresh can both run in the same turn.
    let poll = Task {
      await board.sync()
      return board.threads.count
    }
    await board.sync()
    #expect(board.threads.count == 1)
    #expect(await poll.value == 1)
  }

  private func waitFor(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !predicate() {
      guard ContinuousClock.now < deadline else { throw Problem("Timed out waiting for review state") }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
