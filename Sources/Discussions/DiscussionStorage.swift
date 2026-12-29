import DiffsideCore
import Foundation

// One connection per editor. SQLite reports other connections' commits via
// data_version. The local counter covers this editor's own writes.
actor DiscussionStorage {
  struct Version: Equatable, Sendable {
    let external: String
    let local: Int
  }

  struct Snapshot: Sendable {
    let sequence: Int
    let version: Version
    let review: Discussion?
    let drafts: [EditorDraft]
    let receipts: [String: String]
  }

  private let location: URL
  private var connection: ReviewStore?
  private var changes = 0
  private var sequence = 0

  init(location: URL) { self.location = location }

  private func store() throws -> ReviewStore {
    try Task.checkCancellation()
    if let connection { return connection }
    let db = try ReviewStore(url: location)
    connection = db
    return db
  }

  func write<Value: Sendable>(_ change: @Sendable (ReviewStore) throws -> Value) throws -> Value {
    let result = try change(store())
    changes += 1
    return result
  }

  func snapshot(for id: String) throws -> Data? {
    try store().snapshot(for: id)
  }

  func load(_ scope: DiscussionScope, after previous: Version?) throws -> Snapshot? {
    let db = try store()
    // Sample before reading so a concurrent commit causes another refresh.
    let version = Version(external: try db.dataVersion(), local: changes)
    guard previous != version else { return nil }
    let review = try db.discussion(scope)
    sequence += 1
    return try Snapshot(
      sequence: sequence, version: version, review: review, drafts: db.drafts(in: scope),
      receipts: review.map { try db.readMessages(in: $0.id) } ?? [:])
  }
}
