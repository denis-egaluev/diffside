import Foundation
import SQLite3

public struct EditorDraft: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let owner: UUID
  public let scope: DiscussionScope
  public let anchor: ReviewAnchor
  public let thread: String?
  public let editing: Bool
  public let text: String
  public let date: Date
  public var snapshot: Data?

  public init(
    id: String, owner: UUID, scope: DiscussionScope, anchor: ReviewAnchor, thread: String?,
    editing: Bool, text: String, date: Date, snapshot: Data? = nil
  ) {
    self.id = id
    self.owner = owner
    self.scope = scope
    self.anchor = anchor
    self.thread = thread
    self.editing = editing
    self.text = text
    self.date = date
    self.snapshot = snapshot
  }
}

public struct DiscussionScope: Codable, Hashable, Sendable {
  public let worktree: String
  public let branch: String
  public let base: String
  public let target: String
  public let commit: String

  public init(worktree: String, branch: String, base: String, target: String, commit: String) {
    self.worktree = worktree
    self.branch = branch
    self.base = base
    self.target = target
    self.commit = commit
  }
}

public struct ReviewAnchor: Codable, Equatable, Sendable {
  public enum Side: String, Codable, Sendable { case old, new, file }
  public let path: String
  public let before: String
  public let side: Side
  public let line: Int?
  public let excerpt: String?
  public let start: String
  public let end: String
  public let working: Bool
  public let version: String
  public let layer: Change.Layer?
  // line is the inclusive end. Older single-line threads have neither of these fields.
  public var startLine: Int?
  public var endExcerpt: String?
  public var imagePoint: ImagePoint?

  public var imageScope: String? {
    if let imagePoint { return imagePoint.label }
    return side == .file && Change.isImagePath(path) ? String(localized: "Всё изображение") : nil
  }

  public var lineLabel: String { lineLabel(prefix: side == .old ? "−" : "+") }
  public var splitLineLabel: String { lineLabel(prefix: side == .old ? "L" : "R") }

  private func lineLabel(prefix: String) -> String {
    guard let line else { return "" }
    return prefix + (startLine.map { "\($0)–" } ?? "") + String(line)
  }

  public var rangeLabel: String {
    guard let startLine, let line else { return lineLabel }
    return String(localized: "Строки \(startLine)–\(line)")
  }

  public var label: String {
    let name = ((side == .old ? before : path) as NSString).lastPathComponent
    return line == nil ? name : "\(name) · \(lineLabel)"
  }

  public init(
    path: String, before: String, side: Side, line: Int?, excerpt: String?, start: String,
    end: String, working: Bool, version: String, startLine: Int? = nil,
    endExcerpt: String? = nil, imagePoint: ImagePoint? = nil, layer: Change.Layer? = nil
  ) {
    self.path = path
    self.before = before
    self.side = side
    self.line = line
    self.excerpt = excerpt
    self.start = start
    self.end = end
    self.working = working
    self.version = version
    self.layer = layer
    self.startLine = startLine
    self.endExcerpt = endExcerpt
    self.imagePoint = imagePoint
  }
}

public struct ReviewMessage: Codable, Identifiable, Equatable, Sendable {
  public enum Author: String, Codable, Sendable { case reviewer, agent }
  public let id: String
  public let author: Author
  public let body: String
  public let date: Date
  // Optional fields keep pre-3.4 messages readable without guessing their source.
  public let agentName: String?
  public let clientName: String?

  enum CodingKeys: String, CodingKey {
    case id, author, body, date
    case agentName = "agent_name"
    case clientName = "client_name"
  }

  public var displayName: String {
    author == .reviewer ? String(localized: "Вы") : (agentName ?? clientName ?? String(localized: "Агент"))
  }

  public var clientLabel: String? {
    guard author == .agent, let clientName, clientName.lowercased() != displayName.lowercased()
    else { return nil }
    return clientName
  }

  public init(
    _ author: Author, _ body: String, at date: Date = Date(),
    agentName: String? = nil, clientName: String? = nil
  ) throws {
    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.utf8.count <= 16_000, !text.contains("\0") else {
      throw Problem(String(localized: "Введите текст комментария. Максимальный размер — 16 КБ."))
    }
    id = UUID().uuidString
    self.author = author
    self.body = text
    self.date = date
    self.clientName = author == .agent ? clientName : nil
    self.agentName = author == .agent ? MCPClient.label(agentName) : nil
    if agentName != nil && self.agentName == nil {
      throw Problem(
        "Use a single line of 1–48 characters for agent_name. Choose a name distinct from the reviewer's."
      )
    }
  }
}

public struct ReviewThread: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let anchor: ReviewAnchor
  public var messages: [ReviewMessage]
  public var published = false
  public var resolved = false
  public var updated: Date

  // Optional for compatibility with threads written by Diffside 3.0.
  public var reopened: Bool?

  public var needsReply: Bool {
    published && !resolved && (reopened == true || messages.last?.author == .reviewer)
  }

  public var status: String {
    if !published { return "draft" }
    if resolved { return "resolved" }
    if reopened == true { return "reopened" }
    if messages.count == 1 && messages.first?.author == .agent { return "agent_opened" }
    if messages.last?.author == .agent { return "answered" }
    return messages.count == 1 ? "new" : "follow_up"
  }
}

public struct Discussion: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let scope: DiscussionScope
  public var threads: [ReviewThread]
}

public struct DiscussionSummary: Codable, Sendable {
  public let id: String
  public let scope: DiscussionScope
  public let openThreads: Int
  public let resolvedThreads: Int
  public let waitingForAgent: Int
  public let updated: Date
}

// One connection per reader or serialized writer. Every mutation reloads the latest thread after taking
// SQLite's write lock; a stale UI snapshot can never replace an agent's response.
public final class ReviewStore {
  private let db: OpaquePointer
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  public static var location: URL {
    URL.applicationSupportDirectory.appendingPathComponent("Diffside", isDirectory: true)
      .appendingPathComponent("Reviews.sqlite3")
  }

  public init(url: URL = ReviewStore.location) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var dbHandle: OpaquePointer?
    guard
      sqlite3_open_v2(url.path, &dbHandle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil)
        == SQLITE_OK, let dbHandle
    else {
      sqlite3_close(dbHandle)
      throw Problem(String(localized: "Не удалось открыть базу данных с обсуждениями."))
    }
    db = dbHandle
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    sqlite3_busy_timeout(db, 1000)
    try run("PRAGMA foreign_keys=ON")
    try run("PRAGMA secure_delete=ON")
    try run(
      """
      CREATE TABLE IF NOT EXISTS reviews (
        id TEXT PRIMARY KEY, worktree TEXT NOT NULL, scope TEXT NOT NULL UNIQUE)
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS threads (
        id TEXT PRIMARY KEY, review TEXT NOT NULL REFERENCES reviews(id),
        published INTEGER NOT NULL, resolved INTEGER NOT NULL,
        updated REAL NOT NULL, payload TEXT NOT NULL)
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS navigation (
        id TEXT PRIMARY KEY, expires REAL NOT NULL, payload TEXT NOT NULL)
      """)
    try run(
      "CREATE TABLE IF NOT EXISTS drafts(id TEXT PRIMARY KEY, scope TEXT NOT NULL, owner TEXT NOT NULL, payload TEXT NOT NULL)"
    )
    try run("CREATE INDEX IF NOT EXISTS drafts_by_scope ON drafts(scope)")
    try run(
      "CREATE TABLE IF NOT EXISTS receipts(thread TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE, message TEXT NOT NULL)"
    )
    try run(
      "CREATE TABLE IF NOT EXISTS snapshots(thread TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE, image TEXT NOT NULL)"
    )
    try run(
      """
      CREATE TABLE IF NOT EXISTS inbox (
        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
        thread TEXT UNIQUE NOT NULL REFERENCES threads(id) ON DELETE CASCADE)
      """)
    try run("CREATE INDEX IF NOT EXISTS by_review ON threads(review, published, updated)")
    try run("CREATE INDEX IF NOT EXISTS by_worktree ON reviews(worktree)")
  }

  deinit { sqlite3_close(db) }

  private func failure() -> Problem {
    Problem(String(localized: "Не удалось обновить данные ревью. \(String(cString: sqlite3_errmsg(db)))"))
  }

  @discardableResult
  private func run(_ sql: String, _ args: [String] = []) throws -> [[String]] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
    defer { sqlite3_finalize(statement) }
    for (index, value) in args.enumerated() {
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard !value.contains("\0"),
        sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK
      else { throw failure() }
    }
    var rows = [[String]]()
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        rows.append(
          (0..<sqlite3_column_count(statement)).map { column in
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
          })
      case SQLITE_DONE: return rows
      default: throw failure()
      }
    }
  }

  private func write<T>(_ changes: () throws -> T) throws -> T {
    try run("BEGIN IMMEDIATE")
    do {
      let value = try changes()
      try run("COMMIT")
      return value
    } catch {
      _ = try? run("ROLLBACK")
      throw error
    }
  }

  private func json(_ item: some Encodable) throws -> String {
    String(decoding: try encoder.encode(item), as: UTF8.self)
  }

  private func decode<T: Decodable>(_ type: T.Type, _ data: String) throws -> T {
    try decoder.decode(type, from: Data(data.utf8))
  }

  public func dataVersion() throws -> String { try run("PRAGMA data_version")[0][0] }

  public func saveDraft(_ draft: EditorDraft) throws {
    try run(
      "INSERT OR REPLACE INTO drafts(id,scope,owner,payload) VALUES(?,?,?,?)",
      [draft.id, json(draft.scope), draft.owner.uuidString, json(draft)])
  }

  public func drafts(in scope: DiscussionScope) throws -> [EditorDraft] {
    try run("SELECT payload FROM drafts WHERE scope=? ORDER BY rowid DESC", [json(scope)])
      .map { try decode(EditorDraft.self, $0[0]) }
  }

  public func removeDraft(_ id: String) throws {
    try run("DELETE FROM drafts WHERE id=?", [id])
  }

  public func readMessages(in review: String) throws -> [String: String] {
    let rows = try run(
      "SELECT thread,message FROM receipts JOIN threads ON threads.id=thread WHERE review=?",
      [review])
    return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
  }

  public func markRead(_ thread: ReviewThread) throws {
    guard let last = thread.messages.last, last.author == .agent else { return }
    try run(
      """
      INSERT OR REPLACE INTO receipts(thread,message)
      SELECT id,? FROM threads WHERE id=? AND json_extract(payload,'$.messages[#-1].id')=?
      """, [last.id, thread.id, last.id])
  }

  public func snapshot(for id: String) throws -> Data? {
    try run("SELECT image FROM snapshots WHERE thread=?", [id]).first.flatMap {
      Data(base64Encoded: $0[0])
    }
  }

  public func clean(now: Date = Date()) throws {
    try write {
      try run("DELETE FROM navigation WHERE expires<=?", [String(now.timeIntervalSince1970)])
      let cutoff = now.timeIntervalSince1970 - Preferences.historyLifetime
      try run(
        "DELETE FROM threads WHERE resolved=1 AND published=1 AND updated<=?", [String(cutoff)])
      try removeEmptyReviews()
    }
  }

  // The launch URL carries only a short-lived, single-use ID. No URL can supply a path or ref.
  public func enqueue(_ target: ReviewTarget, now: Date = Date()) throws -> String {
    let token = UUID().uuidString
    try write {
      try run("DELETE FROM navigation WHERE expires<=?", [String(now.timeIntervalSince1970)])
      try run(
        "INSERT INTO navigation(id,expires,payload) VALUES(?,?,?)",
        [token, String(now.timeIntervalSince1970 + 90), try json(target)])
    }
    return token
  }

  public func pending(_ token: String) throws -> Bool {
    try !run("SELECT 1 FROM navigation WHERE id=?", [token]).isEmpty
  }

  public func consume(_ token: String, now: Date = Date()) throws -> ReviewTarget? {
    try write {
      let payload = try run(
        "SELECT payload FROM navigation WHERE id=? AND expires>?",
        [token, String(now.timeIntervalSince1970)]
      ).first?.first
      try run("DELETE FROM navigation WHERE id=?", [token])
      return try payload.map { try decode(ReviewTarget.self, $0) }
    }
  }

  private func removeEmptyReviews() throws {
    try run("DELETE FROM reviews WHERE NOT EXISTS (SELECT 1 FROM threads WHERE review=reviews.id)")
  }

  public func discussion(_ scope: DiscussionScope) throws -> Discussion? {
    let rows = try run(
      """
      SELECT reviews.id, threads.payload FROM reviews JOIN threads ON reviews.id=threads.review
      WHERE reviews.scope=? ORDER BY threads.updated DESC
      """, [json(scope)])
    guard let first = rows.first else { return nil }
    return Discussion(
      id: first[0], scope: scope, threads: try rows.map { try decode(ReviewThread.self, $0[1]) })
  }

  @discardableResult
  public func create(
    in scope: DiscussionScope, anchor: ReviewAnchor, body: String, published: Bool,
    author: ReviewMessage.Author = .reviewer, agentName: String? = nil, clientName: String? = nil,
    draftID: String? = nil, snapshot: Data? = nil
  ) throws
    -> (reviewID: String, thread: ReviewThread)
  {
    let message = try ReviewMessage(author, body, agentName: agentName, clientName: clientName)
    return try write {
      let key = try json(scope)
      let review =
        try run("SELECT id FROM reviews WHERE scope=?", [key]).first?.first ?? UUID().uuidString
      try run(
        "INSERT OR IGNORE INTO reviews(id, worktree, scope) VALUES(?,?,?)",
        [review, scope.worktree, key])
      let thread = ReviewThread(
        id: UUID().uuidString, anchor: anchor, messages: [message], published: published,
        updated: message.date)
      try save(thread, in: review, notify: thread.needsReply)
      if let draftID { try removeDraft(draftID) }
      if let snapshot {
        try run(
          "INSERT INTO snapshots(thread,image) VALUES(?,?)",
          [thread.id, snapshot.base64EncodedString()])
      }
      return (review, thread)
    }
  }

  private func save(_ thread: ReviewThread, in review: String, notify: Bool = false) throws {
    try run(
      """
      INSERT INTO threads (id,review,published,resolved,updated,payload) VALUES(?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET published=excluded.published, resolved=excluded.resolved,
        updated=excluded.updated, payload=excluded.payload
      """,
      [
        thread.id, review, thread.published ? "1" : "0", thread.resolved ? "1" : "0",
        String(thread.updated.timeIntervalSince1970), json(thread),
      ])
    if notify && thread.needsReply {
      // A draft keeps its original rowid on publication, so it needs a separate delivery sequence.
      try run("INSERT OR REPLACE INTO inbox(thread) VALUES(?)", [thread.id])
    } else if thread.published && !thread.needsReply {
      try run("DELETE FROM inbox WHERE thread=?", [thread.id])
    }
  }

  private func thread(_ id: String, in review: String, publishedOnly: Bool = false) throws
    -> ReviewThread
  {
    let query =
      "SELECT payload FROM threads WHERE review=? AND id=?"
      + (publishedOnly ? " AND published=1" : "")
    guard let text = try run(query, [review, id]).first?.first else {
      throw Problem(String(localized: "Обсуждение не найдено или недоступно."))
    }
    return try decode(ReviewThread.self, text)
  }

  public enum Action: Sendable {
    case edit(String)
    case publish
    case discard
    case deleteThread
    case deleteMessage(String)
    case reply(String)
    case resolve(Bool)
  }

  public func change(
    _ original: ReviewThread, in review: String, action: Action, now: Date = Date(),
    draftID: String? = nil
  )
    throws
  {
    try write {
      var t = try thread(original.id, in: review)
      guard t == original else {
        throw Problem(String(localized: "Обсуждение изменилось. Проверьте последние сообщения и повторите попытку."))
      }
      switch action {
      case .edit(let body) where !t.published:
        t.messages = [try ReviewMessage(.reviewer, body, at: now)]
      case .publish where !t.published:
        t.published = true
      case .discard where !t.published, .deleteThread:
        try run("DELETE FROM threads WHERE review=? AND id=?", [review, t.id])
        try removeEmptyReviews()
        return
      case .deleteMessage(let id) where t.published:
        guard t.messages.count > 1, let index = t.messages.firstIndex(where: { $0.id == id })
        else { throw Problem(String(localized: "Комментарий изменился. Откройте обсуждение заново и проверьте текст.")) }
        t.messages.remove(at: index)
      case .reply(let body) where t.published && !t.resolved:
        t.reopened = nil
        t.messages.append(try ReviewMessage(.reviewer, body, at: now))
      case .resolve(let resolved) where t.published:
        t.resolved = resolved
        t.reopened = !resolved
      default: throw Problem(String(localized: "Действие недоступно для этого обсуждения."))
      }
      t.updated = now
      let notify: Bool
      switch action {
      case .publish, .reply: notify = true
      case .resolve(false): notify = original.resolved
      default: notify = false
      }
      try save(t, in: review, notify: notify)
      if let draftID { try removeDraft(draftID) }
    }
  }

  private func scopeFilter(_ worktree: String, _ branch: String?) -> (String, [String]) {
    guard let branch else { return ("", [worktree]) }
    let filter = """
      AND CASE json_extract(reviews.scope, '$.target')
        WHEN 'HEAD' THEN json_extract(reviews.scope, '$.branch')
        ELSE json_extract(reviews.scope, '$.target')
      END IN (?, ?)
      """
    let prefix = "refs/heads/"
    let short = branch.hasPrefix(prefix) ? String(branch.dropFirst(prefix.count)) : branch
    return (filter, [worktree, short, prefix + short])
  }

  public func inboxCursor(worktree: String, branch: String?) throws -> Int {
    let (filter, args) = scopeFilter(worktree, branch)
    let rows = try run(
      """
      SELECT coalesce(max(inbox.sequence),0)
      FROM reviews JOIN threads ON reviews.id=threads.review JOIN inbox ON threads.id=inbox.thread
      WHERE worktree=? AND published=1 AND resolved=0 \(filter)
      """, args)
    return Int(rows[0][0]) ?? 0
  }

  // A nil cursor reads a newest-first snapshot. A supplied cursor drains in publication order.
  public func inbox(worktree: String, branch: String?, after: Int?, limit: Int) throws
    -> [(sequence: Int, review: String, scope: DiscussionScope, thread: ReviewThread)]
  {
    let (filter, args) = scopeFilter(worktree, branch)
    let order = after == nil ? "DESC" : "ASC"
    let rows = try run(
      """
      SELECT inbox.sequence, reviews.id, reviews.scope, threads.payload
      FROM reviews JOIN threads ON reviews.id=threads.review JOIN inbox ON threads.id=inbox.thread
      WHERE worktree=? AND published=1 AND resolved=0 \(filter) AND inbox.sequence>?
      ORDER BY inbox.sequence \(order) LIMIT ?
      """, args + [String(after ?? 0), String(limit)])
    return try rows.map { row in
      guard let sequence = Int(row[0]) else { throw failure() }
      return (
        sequence, row[1], try decode(DiscussionScope.self, row[2]),
        try decode(ReviewThread.self, row[3])
      )
    }
  }

  // Keep the order independent of the last response, even across several comparisons.
  public func threads(worktree: String, branch: String?, offset: Int, limit: Int) throws
    -> [(review: String, scope: DiscussionScope, thread: ReviewThread)]
  {
    let (filter, parameters) = scopeFilter(worktree, branch)
    var args = parameters
    args += [String(limit), String(offset)]
    let rows = try run(
      """
      SELECT reviews.id, reviews.scope, threads.payload
      FROM reviews JOIN threads ON reviews.id=threads.review
      WHERE worktree=? AND published=1 \(filter)
      ORDER BY threads.rowid LIMIT ? OFFSET ?
      """, args)
    return try rows.map { row in
      (row[0], try decode(DiscussionScope.self, row[1]), try decode(ReviewThread.self, row[2]))
    }
  }

  // MCP queries never fetch private drafts or return unrelated worktrees.
  public func summaries(worktree: String) throws -> [DiscussionSummary] {
    let rows = try run(
      """
      SELECT reviews.id, reviews.scope, threads.payload FROM reviews JOIN threads ON reviews.id=threads.review
      WHERE worktree=? AND published=1 ORDER BY updated DESC
      """, [worktree])
    let grouped = Dictionary(grouping: rows, by: { $0[0] })
    return try grouped.values.map { group in
      let threads = try group.map { try decode(ReviewThread.self, $0[2]) }
      return DiscussionSummary(
        id: group[0][0], scope: try decode(DiscussionScope.self, group[0][1]),
        openThreads: threads.filter { !$0.resolved }.count,
        resolvedThreads: threads.filter { $0.resolved }.count,
        waitingForAgent: threads.filter(\.needsReply).count,
        updated: threads[0].updated)
    }.sorted { $0.updated > $1.updated }
  }

  // Replies update timestamps while an agent reads the next page. Keep insertion order.
  public func published(
    _ id: String, includeResolved: Bool, offset: Int = 0, limit: Int? = nil
  ) throws -> Discussion {
    // One SQLite snapshot for the existence check, visible count and page. Never
    // read private payloads. An all-resolved review still has a valid empty page.
    let filter = includeResolved ? "" : " AND resolved=0"
    let rows = try run(
      """
      WITH page AS (
        SELECT rowid AS position, payload FROM threads
        WHERE review=?1 AND published=1\(filter)
        ORDER BY rowid LIMIT ?2 OFFSET ?3
      )
      SELECT reviews.scope,
             (SELECT COUNT(*) FROM threads WHERE review=?1 AND published=1\(filter)),
             page.payload
      FROM reviews LEFT JOIN page ON 1
      WHERE reviews.id=?1 AND EXISTS (SELECT 1 FROM threads WHERE review=?1 AND published=1)
      ORDER BY page.position
      """, [id, String(limit ?? -1), String(offset)])
    guard let row = rows.first else { throw Problem(String(localized: "Опубликованное ревью с таким ID не найдено.")) }
    guard let count = Int(row[1]), (0...count).contains(offset) else {
      throw Problem("The offset exceeds the thread count. Read the review again with offset=0.")
    }
    let scope = try decode(DiscussionScope.self, row[0])
    let threads = try rows.filter { !$0[2].isEmpty }.map { try decode(ReviewThread.self, $0[2]) }
    return Discussion(id: id, scope: scope, threads: threads)
  }

  public func agentReply(
    review: String, id: String, after: String, body: String,
    agentName: String? = nil, clientName: String? = nil
  ) throws -> ReviewMessage {
    let reply = try ReviewMessage(.agent, body, agentName: agentName, clientName: clientName)
    return try write {
      var t = try thread(id, in: review, publishedOnly: true)
      guard !t.resolved else { throw Problem(String(localized: "Автор ревью отметил обсуждение как решённое.")) }
      if let last = t.messages.last, last.author == .agent, last.body == reply.body,
        last.agentName == reply.agentName, last.clientName == reply.clientName,
        t.messages.dropLast().last?.id == after
      {
        return last
      }
      guard t.messages.last?.id == after else {
        throw Problem(String(localized: "В обсуждении появились новые сообщения. Прочитайте их перед ответом."))
      }
      t.reopened = nil
      t.messages.append(reply)
      t.updated = reply.date
      try save(t, in: review)
      return reply
    }
  }
}
