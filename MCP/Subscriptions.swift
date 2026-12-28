import DiffsideCore
import Foundation

struct ThreadFeed {
  static let template = "diffside-review://inbox{?worktree,branch}"
  let worktree: String
  let branch: String?

  init(worktree: String, branch: String?) {
    self.worktree = worktree
    self.branch = branch
  }

  init(uri: String) throws {
    let invalid = Problem("Use the resource_uri returned by watch_threads.")
    guard let parts = URLComponents(string: uri), parts.scheme == "diffside-review",
      parts.host == "inbox", parts.path.isEmpty, parts.user == nil, parts.password == nil,
      parts.port == nil, parts.fragment == nil, let items = parts.queryItems
    else { throw invalid }
    var fields = [String: String]()
    for item in items {
      guard ["worktree", "branch"].contains(item.name), fields[item.name] == nil,
        let value = item.value, !value.isEmpty, !value.contains("\0")
      else { throw invalid }
      fields[item.name] = value
    }
    guard let path = fields["worktree"], path.hasPrefix("/") else { throw invalid }
    worktree = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    branch = fields["branch"]
  }

  private func uri() throws -> String {
    var parts = URLComponents()
    parts.scheme = "diffside-review"
    parts.host = "inbox"
    var query = [URLQueryItem(name: "worktree", value: worktree)]
    if let branch { query.append(URLQueryItem(name: "branch", value: branch)) }
    parts.queryItems = query
    guard let uri = parts.string else { throw Problem("Invalid subscription URI.") }
    return uri
  }

  func latest(_ store: ReviewStore) throws -> Int {
    try store.inboxCursor(worktree: worktree, branch: branch)
  }

  func read(_ store: ReviewStore, after: Int?) throws -> JSON {
    let batch = try store.inbox(worktree: worktree, branch: branch, after: after, limit: 21)
    let page = batch.prefix(20)
    let cursor = after.map { page.last?.sequence ?? $0 } ?? page.first?.sequence ?? 0
    let threads: [JSON] = try page.map { event in
      var thread = try publicThread(event.thread, reviewID: event.review)
      thread["scope"] = try value(event.scope)
      thread["sequence"] = event.sequence
      return thread
    }
    return [
      "worktree": worktree, "resource_uri": try uri(), "cursor": cursor,
      "threads": threads, "has_more": batch.count > page.count,
    ]
  }
}

func requestKey(_ id: Any) -> String {
  if let string = id as? String { return "s:" + string }
  return "n:" + String(describing: id)
}

final class Subscriptions {
  private struct Listener {
    let feed: ThreadFeed
    var cursor: Int
  }
  private struct Pending {
    let id: Any
    let name: String
    let args: JSON
    let deadline: TimeInterval
  }
  private var listeners = [String: Listener]()
  private var pending = [String: Pending]()
  private var version: String?
  var watching: Bool { !listeners.isEmpty || !pending.isEmpty }

  func reset() {
    pending.removeAll()
    listeners.removeAll()
    version = nil
  }

  func cancel(_ id: Any) { pending.removeValue(forKey: requestKey(id)) }

  func resource(_ method: String, uri: String, db: ReviewStore) throws -> JSON {
    let feed = try ThreadFeed(uri: uri)
    switch method {
    case "resources/subscribe":
      if listeners[uri] == nil {
        guard listeners.count < 32 else { throw Problem("Too many active subscriptions. Unsubscribe from another resource before trying again.") }
        listeners[uri] = Listener(feed: feed, cursor: try feed.latest(db))
      }
      return [:]
    case "resources/unsubscribe":
      listeners.removeValue(forKey: uri)
      return [:]
    default:
      let data = try JSONSerialization.data(withJSONObject: feed.read(db, after: nil))
      return [
        "contents": [
          [
            "uri": uri, "mimeType": "application/json",
            "text": String(decoding: data, as: UTF8.self),
          ]
        ]
      ]
    }
  }

  private func hasResults(_ name: String, _ page: JSON) -> Bool {
    if name == "watch_threads" { return (page["threads"] as? [JSON])?.isEmpty != true }
    return (page["reviews"] as? [JSON])?.contains { ($0["waitingForAgent"] as? Int ?? 0) > 0 }
      == true
  }

  func park(id: Any, name: String, args: JSON, result: Any) throws -> Bool {
    guard name == "watch_threads" || name == "list_reviews",
      let seconds = args["wait_seconds"] as? Int, seconds > 0,
      let page = result as? JSON
    else { return false }
    if hasResults(name, page) { return false }
    var next = args
    if name == "watch_threads" { next["cursor"] = page["cursor"] }
    guard pending.count < 32, pending[requestKey(id)] == nil else {
      throw Problem("Check that the request ID is unique and fewer than 32 requests are pending.")
    }
    pending[requestKey(id)] = Pending(
      id: id, name: name, args: next,
      deadline: ProcessInfo.processInfo.systemUptime + Double(seconds))
    return true
  }

  func tick(_ db: ReviewStore, client: String?, finishing: Bool = false) {
    guard watching else { return }
    // Read the change stamp before the rows. A commit during a query is seen next tick.
    let stamp = try? db.dataVersion()
    let changed = stamp == nil || stamp != version
    if changed && !finishing {
      var retry = false
      for (uri, listener) in listeners {
        do {
          let latest = try listener.feed.latest(db)
          guard latest > listener.cursor else { continue }
          listeners[uri]?.cursor = latest
          writeEnvelope([
            "jsonrpc": "2.0", "method": "notifications/resources/updated",
            "params": ["uri": uri],
          ])
        } catch { retry = true }
      }
      version = retry ? nil : stamp
    }
    let now = ProcessInfo.processInfo.systemUptime
    for (key, waiter) in pending {
      let expired = finishing || now >= waiter.deadline
      guard expired || changed else { continue }
      do {
        let response = try invoke(waiter.name, waiter.args, db: db, clientName: client)
        if !expired, let page = response as? JSON, !hasResults(waiter.name, page) { continue }
        try sendTool(waiter.id, response, client: client)
      } catch {
        sendToolError(waiter.id, error)
      }
      pending.removeValue(forKey: key)
    }
  }
}
