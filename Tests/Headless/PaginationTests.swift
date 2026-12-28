import DiffsideCore
import Foundation
import Testing

@Test("Review pages count only published threads and keep insertion order across replies")
func reviewPages() throws {
  let fixture = try Fixtures()
  defer { fixture.remove() }
  let url = fixture.folder.appendingPathComponent("reviews.sqlite3")
  let store = try ReviewStore(url: url)
  let client = ReviewClient(executable: Fixtures.helper, database: url)
  let scope = DiscussionScope(
    worktree: fixture.folder.path, branch: "feature", base: "main", target: "HEAD", commit: "")
  let anchor = ReviewAnchor(
    path: "Notes.swift", before: "Notes.swift", side: .file, line: nil, excerpt: nil,
    start: "start", end: "end", working: false, version: "private-version")
  let draft = try store.create(in: scope, anchor: anchor, body: "private", published: false)
  let id = draft.reviewID
  _ = try client.call("get_review", ["review_id": id], expectError: true)
  let closed = try store.create(in: scope, anchor: anchor, body: "closed", published: true)
  try store.change(closed.thread, in: id, action: .resolve(true))

  func page(_ offset: Int, resolved: Bool = false) throws -> (ids: [String], next: Int?) {
    let result = try client.call("get_review", [
      "review_id": id, "offset": offset, "include_resolved": resolved,
    ])
    let threads = try #require(result["threads"] as? [Packet])
    let ids = try threads.map { try #require($0["id"] as? String) }
    return (ids, result["next_offset"] as? Int)
  }

  #expect(try page(0).ids.isEmpty)
  let open = try (1...22).map {
    try store.create(in: scope, anchor: anchor, body: "Message \($0)", published: true).thread
  }
  let first = try page(0)
  #expect(first.ids == Array(open.prefix(20).map(\.id)))
  let next = try #require(first.next)
  #expect(next == 20)
  try store.change(open[0], in: id, action: .reply("Follow-up"))
  let last = try page(next)
  #expect(last.ids == Array(open.suffix(2).map(\.id)))
  #expect(last.next == nil)
  #expect(try page(22).ids.isEmpty)
  _ = try client.call("get_review", ["review_id": id, "offset": 23], expectError: true)
  #expect(try page(0, resolved: true).ids.first == closed.thread.id)
  #expect(try page(20, resolved: true).ids == Array(open.suffix(3).map(\.id)))
}
