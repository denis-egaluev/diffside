import Foundation

public struct Problem: LocalizedError, Sendable {
  public let message: String
  public init(_ text: String) { message = text }
  public var errorDescription: String? { message }
}

public struct Git: Sendable {
  public let root: URL
  private var options: [String] = [
    "--no-pager", "--no-optional-locks", "--literal-pathspecs",
    "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
    "-c", "core.quotePath=false", "-c", "diff.relative=false",
    "-c", "diff.submodule=short", "-c", "diff.suppressBlankEmpty=false",
  ]

  public init(_ root: URL) throws {
    self.root = root
    // A diff of a working tree can otherwise start external clean filters (including LFS).
    let keys = try string(
      ["config", "--name-only", "--get-regexp", #"^filter\..*\.(clean|process)$"#],
      accepting: [0, 1])
    let prefixes = keys.split(separator: "\n").compactMap { key in
      key.lastIndex(of: ".").map { String(key[..<$0]) }
    }
    for prefix in Set(prefixes) {
      options += [
        "-c", prefix + ".process=", "-c", prefix + ".clean=", "-c", prefix + ".required=false",
      ]
    }
  }

  public func run(_ arguments: [String], accepting: Set<Int32> = [0], limit: Int = 32_000_000) throws
    -> Data
  {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    task.currentDirectoryURL = root
    task.arguments = options + arguments
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    env["LC_ALL"] = "C"
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_ALLOW_PROTOCOL"] = ""
    env["GIT_OPTIONAL_LOCKS"] = "0"
    task.environment = env
    task.standardInput = FileHandle.nullDevice
    let output = Pipe()
    let errors = Pipe()
    task.standardOutput = output
    task.standardError = errors
    // Signal completion directly instead of polling a run loop on a worker thread.
    let group = DispatchGroup()
    group.enter()
    task.terminationHandler = { _ in group.leave() }
    do {
      try task.run()
    } catch {
      group.leave()
      throw error
    }
    let diagnostic = LockedData()
    group.enter()
    // The calling thread waits for stderr to drain. Match its priority, including during prefetch.
    let priority = DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .default
    DispatchQueue.global(qos: priority).async {
      defer { group.leave() }
      while true {
        let bytes = errors.fileHandleForReading.availableData
        if bytes.isEmpty { break }
        diagnostic.append(bytes)
      }
    }
    var result = Data()
    var overflow = false
    while true {
      let bytes = output.fileHandleForReading.availableData
      if bytes.isEmpty { break }
      if !overflow && result.count + bytes.count <= limit {
        result.append(bytes)
      } else if !overflow {
        overflow = true
        task.terminate()
      }
    }
    group.wait()
    if overflow {
      throw Problem(
        String(localized: "Слишком много данных для просмотра. Выберите один коммит или уменьшите число строк вокруг изменений.")
      )
    }
    guard accepting.contains(task.terminationStatus) else {
      let message = diagnostic.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if message.contains("not a git repository") {
        throw Problem(String(localized: "В выбранной папке нет репозитория Git. Откройте папку проекта."))
      }
      if message.contains("bad revision") || message.contains("Needed a single revision") {
        throw Problem(String(localized: "Не удалось найти ветку или коммит. Обновите сравнение (⌘R) и проверьте выбор."))
      }
      throw Problem(message.isEmpty ? String(localized: "Команда Git завершилась с кодом \(task.terminationStatus).") : message)
    }
    return result
  }

  public func string(_ arguments: [String], accepting: Set<Int32> = [0], limit: Int = 32_000_000) throws
    -> String
  {
    var result = String(
      decoding: try run(arguments, accepting: accepting, limit: limit), as: UTF8.self)
    if result.hasSuffix("\n") { result.removeLast() }
    return result
  }

  public func commit(_ ref: String) throws -> String {
    try string(["rev-parse", "--verify", "--end-of-options", ref + "^{commit}"])
  }

  public func diff(_ revisions: [String], flags: [String], paths: [String] = [], limit: Int = 32_000_000)
    throws -> Data
  {
    // Even --no-optional-locks can let 'git diff' refresh the on-disk index
    // when a worktree file was resaved with identical contents.
    try run(
      [
        "-c", "diff.autoRefreshIndex=false",
        "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-relative",
        "--ignore-submodules=none", "-M", "--diff-algorithm=myers",
      ] + flags + revisions + ["--"] + paths, limit: limit)
  }
}

private final class LockedData: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()
  func append(_ bytes: Data) {
    lock.withLock { if data.count < 8192 { data.append(bytes.prefix(8192)) } }
  }
  var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

extension Data {
  public var fields: [String] {
    var parts = split(separator: 0, omittingEmptySubsequences: false)
    if parts.last?.isEmpty == true { parts.removeLast() }
    return parts.map { String(decoding: $0, as: UTF8.self) }
  }
}
