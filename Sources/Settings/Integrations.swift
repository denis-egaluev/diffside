import DiffsideCore
import AppKit

extension MCPClient {
  var section: String { self == .code || self == .insiders ? "servers" : "mcpServers" }

  func server(command: String) -> MCPSettings.Object {
    var entry: MCPSettings.Object = ["command": command, "args": [String]()]
    switch self {
    case .code, .insiders: entry["type"] = "stdio"
    case .copilot:
      entry["type"] = "local"
      entry["tools"] = ["*"]
    default: break
    }
    return entry
  }
}

struct InstalledClient: Identifiable, Sendable {
  let id: MCPClient
  let app: URL?
  let cli: URL?
  let file: URL
  let state: State
  enum State: Equatable, Sendable {
    case available, configured, disabled, conflict, unavailable
  }
}

enum IntegrationIssue: LocalizedError, Equatable {
  case noServer, changed, notInstalled, timeout, outputLimit, command, write, verification

  var errorDescription: String? {
    switch self {
    case .noServer: String(localized: "В Diffside не найден сервер MCP. Переустановите приложение.")
    case .notInstalled: String(localized: "Не удалось найти клиент. Нажмите «Обновить список».")
    case .changed:
      String(localized: "Настройки клиента изменились. Обновите список и повторите попытку.")
    case .outputLimit: String(localized: "Ответ клиента слишком большой.")
    case .timeout: String(localized: "Клиент не ответил вовремя. Проверьте его настройки и повторите попытку.")
    case .command: String(localized: "Не удалось изменить настройки MCP. Проверьте, установлена ли утилита командной строки для этого клиента.")
    case .write: String(localized: "Не удалось сохранить настройки клиента. Проверьте права на запись в файл настроек.")
    case .verification: String(localized: "Не удалось проверить, сохранил ли клиент настройки MCP. Обновите список.")
    }
  }
}

struct IntegrationHome: Sendable {
  let home: URL
  let codexHome: URL
  let claudeHome: URL?

  init(home: URL, environment: [String: String] = [:]) {
    self.home = home
    func directory(_ key: String) -> URL? {
      guard let path = environment[key], path.hasPrefix("/") else { return nil }
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    codexHome = directory("CODEX_HOME") ?? home.appendingPathComponent(".codex")
    claudeHome = directory("CLAUDE_CONFIG_DIR")
  }

  func config(_ client: MCPClient) -> URL {
    switch client {
    case .codex: return codexHome.appendingPathComponent("config.toml")
    case .claudeCode: return (claudeHome ?? home).appendingPathComponent(".claude.json")
    case .desktop:
      return home.appendingPathComponent(
        "Library/Application Support/Claude/claude_desktop_config.json")
    case .cursor: return home.appendingPathComponent(".cursor/mcp.json")
    case .code: return home.appendingPathComponent("Library/Application Support/Code/User/mcp.json")
    case .insiders:
      return home.appendingPathComponent(
        "Library/Application Support/Code - Insiders/User/mcp.json")
    case .copilot: return home.appendingPathComponent(".copilot/mcp-config.json")
    case .warp: return home.appendingPathComponent(".warp/.mcp.json")
    case .gemini: return home.appendingPathComponent(".gemini/settings.json")
    }
  }
}

// Separate the directory searched for executables from the profile that may be modified.
// The UI test application always uses a disposable profile.
actor IntegrationService {
  private let profile: IntegrationHome
  private let helper: URL
  private let directories: [URL]
  private let apps: [MCPClient: URL]?
  private let fm = FileManager.default

  static var bundledServer: URL {
    serverURL(in: Bundle.main.bundleURL)
  }

  static func serverURL(in app: URL) -> URL {
    app.appendingPathComponent("Contents/MacOS/\(ReviewTarget.helperName)")
  }

  static func installed() -> IntegrationService {
    let home = FileManager.default.homeDirectoryForCurrentUser
    #if UI_TEST
      let scratch = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
        "client-profiles-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let profile = IntegrationHome(
        home: scratch,
        environment: ["CLAUDE_CONFIG_DIR": scratch.appendingPathComponent(".claude").path])
    #else
      let profile = IntegrationHome(home: home, environment: ProcessInfo.processInfo.environment)
    #endif
    let bins =
      [
        ".local/bin", ".codex/packages/standalone/current/bin", ".npm-global/bin", ".bun/bin",
        ".volta/bin", "Library/pnpm", ".claude/local",
      ].map { home.appendingPathComponent($0) }
      + ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    return IntegrationService(profile: profile, helper: bundledServer, directories: bins)
  }

  init(profile: IntegrationHome, helper: URL, directories: [URL], apps: [MCPClient: URL]? = nil) {
    self.profile = profile
    self.helper = helper
    self.directories = directories
    self.apps = apps
  }

  private func application(_ client: MCPClient) -> URL? {
    if let apps { return apps[client] }
    guard let id = client.bundleID,
      let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
      app.isFileURL, !app.pathComponents.contains(".Trash"), fm.fileExists(atPath: app.path)
    else { return nil }
    return app
  }

  private func executable(_ client: MCPClient, app: URL?) -> URL? {
    guard let name = client.executable else { return nil }
    var candidates = directories.map { $0.appendingPathComponent(name) }
    if client == .codex, let app {
      candidates.append(app.appendingPathComponent("Contents/Resources/codex"))
    }
    return candidates.first { file in
      var isDirectory: ObjCBool = false
      return fm.fileExists(atPath: file.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        && fm.isExecutableFile(atPath: file.path)
    }
  }

  func scan() -> [InstalledClient] {
    MCPClient.allCases.compactMap { inspect($0) }
  }

  private func inspect(_ client: MCPClient) -> InstalledClient? {
    let app = application(client)
    let cli = executable(client, app: app)
    guard app != nil || cli != nil else { return nil }
    let file = profile.config(client)
    let status: InstalledClient.State
    do {
      guard client != .codex || cli != nil else { throw IntegrationIssue.notInstalled }
      if client == .codex, let cli {
        status = try codexState(cli)
      } else {
        status = try state(settings(file, client: client).document.entry())
      }
    } catch MCPSettings.Issue.conflict { status = .conflict } catch { status = .unavailable }
    return InstalledClient(id: client, app: app, cli: cli, file: file, state: status)
  }

  private func state(_ entry: MCPSettings.Object?) -> InstalledClient.State {
    guard let entry else { return .available }
    guard let command = entry["command"] as? String, command.hasPrefix("/"),
      URL(fileURLWithPath: command).standardizedFileURL.resolvingSymlinksInPath()
        == helper.standardizedFileURL.resolvingSymlinksInPath(),
      entry["args"] == nil || (entry["args"] as? [String])?.isEmpty == true,
      entry["url"] == nil && entry["serverUrl"] == nil,
      entry["type"] == nil || ["stdio", "local"].contains(entry["type"] as? String ?? "")
    else { return .conflict }
    if entry["disabled"] as? Bool == true || entry["enabled"] as? Bool == false { return .disabled }
    return .configured
  }

  // Read only the named Codex server, using the same profile and TOML parser as the client.
  private func codexState(_ cli: URL) throws -> InstalledClient.State {
    if try !hasConfig(profile.config(.codex)) { return .available }
    let (ok, data) = try run(cli, ["mcp", "get", "diffside", "--json"], capture: true)
    if !ok, String(decoding: data, as: UTF8.self).contains("No MCP server named 'diffside' found") {
      return .available
    }
    guard ok, let json = try JSONSerialization.jsonObject(with: data) as? MCPSettings.Object,
      let transport = json["transport"] as? MCPSettings.Object
    else { throw IntegrationIssue.command }
    let current = state(transport)
    if current == .configured && json["enabled"] as? Bool == false { return .disabled }
    return current
  }

  private func run(_ cli: URL, _ args: [String], capture: Bool = false) throws -> (Bool, Data) {
    let job = Process()
    job.executableURL = cli
    job.currentDirectoryURL = profile.home
    job.arguments = args
    var env = [
      "HOME": profile.home.path, "CODEX_HOME": profile.codexHome.path,
      "PATH": cli.deletingLastPathComponent().path
        + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
      "LANG": "en_US.UTF-8", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
      "DISABLE_AUTOUPDATER": "1",
    ]
    if let dir = profile.claudeHome { env["CLAUDE_CONFIG_DIR"] = dir.path }
    job.environment = env
    job.standardInput = FileHandle.nullDevice
    return try ClientProcess.run(job, capture: capture)
  }

  func set(_ enabled: Bool, for shown: InstalledClient) throws -> InstalledClient {
    guard let client = inspect(shown.id), client.cli == shown.cli, client.app == shown.app else {
      throw IntegrationIssue.notInstalled
    }
    guard client.state == (enabled ? .available : .configured) else {
      throw IntegrationIssue.changed
    }
    if enabled && !fm.isExecutableFile(atPath: helper.path) { throw IntegrationIssue.noServer }
    switch client.id {
    case .codex, .claudeCode:
      guard let cli = client.cli else { throw IntegrationIssue.notInstalled }
      if enabled {
        do {
          try fm.createDirectory(
            at: client.file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        } catch { throw IntegrationIssue.write }
      }
      let scope = client.id == .claudeCode ? ["--scope", "user"] : []
      let args =
        ["mcp", enabled ? "add" : "remove"] + scope + ["diffside"]
        + (enabled ? ["--", helper.path] : [])
      guard try run(cli, args).0 else { throw IntegrationIssue.command }
    default:
      do {
        let snapshot = try settings(client.file, client: client.id)
        guard state(try snapshot.document.entry()) == client.state else {
          throw IntegrationIssue.changed
        }
        let value = enabled ? client.id.server(command: helper.path) : nil
        let data = try snapshot.document.setting(value)
        try save(data, to: client.file, previous: snapshot.data)
      } catch let error as IntegrationIssue { throw error } catch { throw IntegrationIssue.write }
    }
    guard let updated = inspect(client.id), updated.state == (enabled ? .configured : .available)
    else {
      throw IntegrationIssue.verification
    }
    return updated
  }

  private func hasConfig(_ url: URL) throws -> Bool {
    do {
      let attrs = try fm.attributesOfItem(atPath: url.path)
      guard attrs[.type] as? FileAttributeType == .typeRegular,
        (attrs[.size] as? NSNumber)?.intValue ?? Int.max <= 16_000_000
      else { throw MCPSettings.Issue.invalid }
    } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    {
      return false
    }
    return true
  }

  private func contents(_ url: URL) throws -> Data? {
    guard try hasConfig(url) else { return nil }
    return try Data(contentsOf: url)
  }

  private func settings(_ file: URL, client: MCPClient) throws -> (
    data: Data?, document: MCPSettings
  ) {
    let data = try contents(file)
    return (data, try MCPSettings(data ?? Data("{}".utf8), section: client.section))
  }

  private func save(_ data: Data, to file: URL, previous: Data?) throws {
    let folder = file.deletingLastPathComponent()
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let staged = folder.appendingPathComponent(".diffside-\(UUID().uuidString).tmp")
    guard fm.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600])
    else {
      throw IntegrationIssue.write
    }
    defer { try? fm.removeItem(at: staged) }
    guard try contents(file) == previous else { throw IntegrationIssue.changed }
    if previous != nil {
      _ = try fm.replaceItemAt(file, withItemAt: staged)
    } else {
      try fm.moveItem(at: staged, to: file)
    }
  }
}
