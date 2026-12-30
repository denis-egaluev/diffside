import DiffsideCore
import Foundation
import MCP

#if !UI_TEST
  #error("The SDK prototype requires the isolated test helper")
#endif

// CallTool.Result elides isError when false. Existing Diffside clients test it explicitly.
private nonisolated enum Call: MCP.Method {
  static let name = CallTool.name
  typealias Parameters = CallTool.Parameters
  struct Result: Codable, Hashable, Sendable {
    let content: [Tool.Content]
    let isError: Bool

    init(_ response: Any) throws {
      let data = try JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes])
      content = [.text(String(decoding: data, as: UTF8.self))]
      isError = false
    }

    init(error: Error) {
      content = [.text(error.localizedDescription)]
      isError = true
    }
  }
}

// Subscriptions.tick emits notifications before completing parked calls. Collect its
// synchronous outputs on the same actor as the database, then let the SDK send them.
private var updates: [String] = []
private var replies: [(String, Call.Result)] = []

func writeEnvelope(_ envelope: JSON) {
  if let uri = (envelope["params"] as? JSON)?["uri"] as? String { updates.append(uri) }
}

func sendTool(_ id: Any, _ response: Any, client: String?) throws {
  replies.append((requestKey(id), try Call.Result(response)))
}

func sendToolError(_ id: Any, _ error: Error) {
  replies.append((requestKey(id), Call.Result(error: error)))
}

private final class Session {
  let database: URL
  private let subscriptions = Subscriptions()
  private var store: ReviewStore?
  private var waiting: [String: AsyncStream<Call.Result>.Continuation] = [:]
  private var openings: [String: PendingPresentation] = [:]

  init(database: URL) { self.database = database }

  private func connection() throws -> ReviewStore {
    if let store { return store }
    let db = try ReviewStore(url: database)
    store = db
    return db
  }

  func close() {
    if let store {
      for pending in openings.values { pending.cancel(in: store) }
    }
    for waiter in waiting.values { waiter.finish() }
  }

  func poll(_ server: Server) async throws {
    while true {
      try await Task.sleep(for: .milliseconds(100))
      guard subscriptions.watching, let store else { continue }
      subscriptions.tick(store, client: nil)
      for uri in updates {
        try await server.notify(ResourceUpdatedNotification.message(.init(uri: uri)))
      }
      updates.removeAll()
      for (key, result) in replies { waiting[key]?.yield(result) }
      replies.removeAll()
    }
  }

  func resource<T: Decodable & Sendable>(_ method: String, uri: String) throws -> T {
    do {
      let result = try subscriptions.resource(method, uri: uri, db: connection())
      return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: result))
    } catch {
      throw MCPError.serverError(code: .invalidParams, message: error.localizedDescription)
    }
  }

  func call(_ params: Call.Parameters, context: Server.HandlerContext) async throws -> Call.Result {
    let info = context.clientInfo
    // Initialize.Parameters substitutes this implementation when clientInfo is absent.
    // Preserve the unnamed author used by ReviewStore's idempotent retry check.
    let client = info == Implementation(name: "unknown", version: "0.0.0")
      ? nil : MCPClient.displayName(name: info?.name, title: info?.title)
    // The SDK owns the wire ID and cancels this task. A fresh internal key keeps a
    // delayed tick from delivering a cancelled result to a later call reusing that ID.
    let id = UUID().uuidString
    do {
      try Task.checkCancellation()
      let db = try connection()
      let data = try JSONEncoder().encode(params.arguments ?? [:])
      let args = try JSONSerialization.jsonObject(with: data) as! JSON
      let response = try invoke(params.name, args, db: db, clientName: client)
      let result: Call.Result
      if let presentation = response as? Presentation {
        guard openings.count < 8 else {
          throw Problem("Check that the request ID is unique and fewer than 8 windows are pending.")
        }
        let pending = try presentation.launch(id: id, db: db)
        openings[id] = pending
        defer { openings.removeValue(forKey: id) }
        do {
          while try !pending.acknowledged(in: db) { try await Task.sleep(for: .milliseconds(50)) }
          result = try Call.Result(pending.response)
        } catch {
          pending.cancel(in: db)
          throw error
        }
      } else if try subscriptions.park(id: id, name: params.name, args: args, result: response) {
        let key = requestKey(id)
        let (stream, continuation) = AsyncStream<Call.Result>.makeStream()
        waiting[key] = continuation
        defer {
          subscriptions.cancel(id)
          waiting.removeValue(forKey: key)
        }
        var events = stream.makeAsyncIterator()
        guard let next = await events.next() else { throw CancellationError() }
        result = next
      } else {
        result = try Call.Result(response)
      }
      if !result.isError { try? MCPActivity.record(client, database: database) }
      return result
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return Call.Result(error: error)
    }
  }
}

func runPrototype(tools: [JSON], advice: String) async throws {
  guard let path = ProcessInfo.processInfo.environment["DIFFSIDE_TEST_DB"], path.hasPrefix("/") else {
    throw Problem("Supply a disposable DIFFSIDE_TEST_DB.")
  }
  let session = Session(database: URL(fileURLWithPath: path))
  let server = Server(
    name: "diffside", version: MCPActivity.serverVersion, instructions: advice,
    capabilities: .init(resources: .init(subscribe: true), tools: .init()),
    configuration: .handshake)
  let catalog = try JSONDecoder().decode([Tool].self, from: JSONSerialization.data(withJSONObject: tools))
  // Share the database executor so ping cannot overtake a synchronous enqueue in progress.
  await server.setHandler(for: Ping.self) { _, _ in await MainActor.run { Ping.Result() } }
  await server.setHandler(for: ListTools.self) { _, _ in .init(tools: catalog) }
  await server.setHandler(for: Call.self) { params, context in
    guard catalog.contains(where: { $0.name == params.name }) else {
      throw MCPError.serverError(code: .invalidParams, message: "Unknown tool")
    }
    return try await session.call(params, context: context)
  }
  await server.setHandler(for: ListResources.self) { _, _ in .init(resources: []) }
  await server.setHandler(for: ListResourceTemplates.self) { [template = ThreadFeed.template] _, _ in
    .init(templates: [.init(
      uriTemplate: template, name: "Diffside reviewer inbox",
      description: "Up to 20 recent threads awaiting a reply in one worktree, optionally filtered by branch. Call watch_threads for resource_uri and cursor. To read all updates since a saved cursor, follow has_more with watch_threads.",
      mimeType: "application/json")])
  }
  await server.setHandler(for: SubscribeToResource.self) { params, context in
    try await session.resource(context.method, uri: params.uri)
  }
  await server.setHandler(for: UnsubscribeFromResource.self) { params, context in
    try await session.resource(context.method, uri: params.uri)
  }
  await server.setHandler(for: ReadResource.self) { params, context in
    try await session.resource(context.method, uri: params.uri)
  }
  try await server.start(transport: StdioTransport())
  let polling = Task {
    do { try await session.poll(server) }
    catch { if !Task.isCancelled { await server.stop() } }
  }
  defer {
    polling.cancel()
    session.close()
  }
  try await server.waitUntilFinished()
}
