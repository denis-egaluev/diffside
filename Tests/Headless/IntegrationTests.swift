import Testing
import DiffsideCore
import Foundation

private enum TestError: Error { case failed(String) }
struct IntegrationTests {
  @Test("Homebrew upgrades keep the registered MCP command stable")
  func homebrewUpgrade() async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let fm = FileManager.default
    let root = fixture.folder.appendingPathComponent("Homebrew test")
    let app = root.appendingPathComponent("Test Applications/Diffside.app")
    let profile = IntegrationHome(home: root)

    func install(_ version: String) throws {
      let executable = app.appendingPathComponent("Contents/MacOS/diffside-mcp")
      try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
      try #require(fm.createFile(
        atPath: executable.path, contents: Data(version.utf8), attributes: [.posixPermissions: 0o700]))
    }

    try install("1.0")
    let command = IntegrationService.serverURL(in: app)
    #expect(command.path == app.path + "/Contents/MacOS/diffside-mcp")
    let service = IntegrationService(profile: profile, helper: command, directories: [], apps: [.cursor: root])
    let cursor = try #require(await service.scan().first)
    let connected = try await service.set(true, for: cursor)
    let before = try Data(contentsOf: connected.file)
    let old = root.appendingPathComponent("Previous/Diffside.app")
    try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.moveItem(at: app, to: old)
    try install("1.1")
    let upgraded = IntegrationService.serverURL(in: app)
    #expect(upgraded.path == command.path)
    #expect(try String(contentsOf: command, encoding: .utf8) == "1.1")
    let current = IntegrationService(profile: profile, helper: upgraded, directories: [], apps: [.cursor: root])
    #expect(await current.scan().first?.state == .configured)
    #expect(try Data(contentsOf: connected.file) == before)

    // Another installation must not silently take over the registered server.
    let other = IntegrationService(
      profile: profile, helper: IntegrationService.serverURL(in: old), directories: [], apps: [.cursor: root])
    #expect(await other.scan().first?.state == .conflict)
    #expect(try Data(contentsOf: connected.file) == before)
  }

  @Test("Discover and configure MCP clients in disposable user profiles")
  func configureClients() async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let fm = FileManager.default
    let root = fixture.folder.appendingPathComponent(
      "Diffside test")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let home = IntegrationHome(
      home: root, environment: ["CLAUDE_CONFIG_DIR": root.appendingPathComponent(".claude").path])
    let bin = root.appendingPathComponent("bin")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let helper = root.appendingPathComponent("Тест с пробелами.app/Contents/MacOS/diffside-mcp")
    try fm.createDirectory(
      at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try #require(
      fm.createFile(atPath: helper.path, contents: Data(), attributes: [.posixPermissions: 0o700]),
      "test helper")
    let empty = IntegrationService(profile: home, helper: helper, directories: [], apps: [:])
    try #require(await empty.scan().isEmpty, "no phantom clients")
    let fakeApps = Dictionary(
      uniqueKeysWithValues: MCPClient.allCases.filter { $0.executable == nil }.map { ($0, root) })
    for name in ["gemini", "copilot"] {
      try #require(
        fm.createFile(
          atPath: bin.appendingPathComponent(name).path, contents: Data(),
          attributes: [.posixPermissions: 0o700]), "executable")
    }
    let service = IntegrationService(
      profile: home, helper: helper, directories: [bin], apps: fakeApps)
    let clients = await service.scan()
    try #require(
      clients.count == fakeApps.count + 2 && clients.allSatisfy { $0.state == .available },
      "discover installed clients only")
    for item in clients {
      let on = try await service.set(true, for: item)
      let data = try Data(contentsOf: item.file)
      let parsed = try JSONSerialization.jsonObject(with: data) as! MCPSettings.Object
      let list = parsed[item.id.section] as! MCPSettings.Object
      let server = list["diffside"] as! MCPSettings.Object
      try #require(
        server["command"] as? String == helper.path && on.state == .configured,
        "fresh setup \(item.id)")
      if item.id == .code { try #require(server["type"] as? String == "stdio", "VS Code format") }
      if item.id == .copilot {
        try #require(server["tools"] as? [String] == ["*"], "Copilot CLI format")
      }
      let mode = try fm.attributesOfItem(atPath: item.file.path)[.posixPermissions] as? NSNumber
      try #require(mode?.intValue == 0o600, "private new file")
      let off = try await service.set(false, for: on)
      try #require(off.state == .available, "uninstall \(item.id)")
    }
    let sample = #"""
      {
        // jsonc examples
        "inputs": [{"id":"literal // \"/**/\"","x":123456789012345678901234567890}],
        "servers": {
          /* keep this untouched */
          "x": {"command":"path/with // and braces { }","args":["a", "b"]},
          "other":{"url":"https://example.invalid/path?q=,"},
        },
      }
      """#
    let code = clients.first { $0.id == .code }!
    try Data(sample.utf8).write(to: code.file)
    let on = try await service.set(true, for: code)
    _ = try await service.set(false, for: on)
    try #require(try Data(contentsOf: code.file) == Data(sample.utf8), "lossless JSONC roundtrip")
    for sample in [
      #"{"servers":{"diffside":{"command":"abc"},"z":{"command":"a"}}}"#,
      #"{"servers":{"z":{"command":"a"},"diffside":{"command":"abc"}}}"#,
      #"{"servers":{"x":{},"diffside":{"command":"abc"},"z":{"command":"a"}}}"#,
    ] {
      let original = try MCPSettings(Data(sample.utf8), section: "servers")
      let clean = try original.setting(nil)
      let top = try JSONSerialization.jsonObject(with: clean) as! MCPSettings.Object
      let rest = top["servers"] as! MCPSettings.Object
      try #require(rest["diffside"] == nil && rest["z"] != nil, "remove only one server")
    }
    let cursor = clients.first { $0.id == .cursor }!
    func guardFile(_ sample: String, state: InstalledClient.State) async throws {
      let bytes = Data(sample.utf8)
      try bytes.write(to: cursor.file)
      let live = await service.scan().first { $0.id == .cursor }!
      try #require(live.state == state, "invalid file or foreign command")
      do {
        _ = try await service.set(true, for: cursor)
        throw TestError.failed("conflict overwrote another entry")
      } catch is IntegrationIssue {}
      try #require(try Data(contentsOf: cursor.file) == bytes, "foreign entry preserved")
    }
    try await guardFile(
      #"{"mcpServers":{"diffside":{"command":"some-other-tool"}}}"#, state: .conflict)
    try await guardFile(#"{"mcpServers":[]}"#, state: .unavailable)
    try await guardFile(#"{"mcpServers":{"diffside":{}},"mcpServers":{}}"#, state: .unavailable)
    try await guardFile(
      #"{"mcpServers":{"diffside":{"command":"abc","command":"other"}}}"#, state: .unavailable)
    try await guardFile(#"{"mcpServers":"#, state: .unavailable)
    try await guardFile(#"{"mcpServers":{"diffside":false}}"#, state: .conflict)
    let disabled = try JSONSerialization.data(withJSONObject: [
      "mcpServers": ["diffside": ["command": helper.path, "disabled": true] as MCPSettings.Object]
    ])
    try await guardFile(String(decoding: disabled, as: UTF8.self), state: .disabled)
    try Data("{}".utf8).write(to: cursor.file)
    let current = try await service.set(true, for: cursor)
    let foreign = Data(#"{"mcpServers":{"diffside":{"url":"https://example.invalid"}}}"#.utf8)
    try foreign.write(to: cursor.file)
    do {
      _ = try await service.set(false, for: current)
      throw TestError.failed("stale disconnect")
    } catch is IntegrationIssue {}
    try #require(
      try Data(contentsOf: cursor.file) == foreign, "stale button never removes replacement")
    print("MCP discovery, JSON profiles, JSONC preservation, conflict and stale-state tests passed")
  }

  private static let cliPaths = [
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin"),
    URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"),
  ]

  private static func installed(_ client: MCPClient) -> Bool {
    guard let name = client.executable else { return false }
    return cliPaths.contains { FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent(name).path) }
  }

  @Test("Codex registration in a temporary profile", .enabled(if: installed(.codex)))
  func codex() async throws { try await registration(.codex) }

  @Test("Claude Code registration in a temporary profile", .enabled(if: installed(.claudeCode)))
  func claude() async throws { try await registration(.claudeCode) }

  private func registration(_ client: MCPClient) async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let fm = FileManager.default
    let root = fixture.folder.appendingPathComponent(
      "Diffside test")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let home = IntegrationHome(
      home: root, environment: ["CLAUDE_CONFIG_DIR": root.appendingPathComponent(".claude").path])
    let helper = root.appendingPathComponent("Тест с пробелами.app/Contents/MacOS/diffside-mcp")
    try fm.createDirectory(
      at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try #require(
      fm.createFile(atPath: helper.path, contents: Data(), attributes: [.posixPermissions: 0o700]),
      "test helper")
    let cli = IntegrationService(profile: home, helper: helper, directories: Self.cliPaths, apps: [:])
    let item = try #require(await cli.scan().first { $0.id == client })
    try #require(item.file.path.hasPrefix(root.path + "/"), "isolated client")
    if item.id == .codex {
      try #require(
        !fm.fileExists(atPath: item.file.deletingLastPathComponent().path),
        "scan does not create config")
      let fresh = try await cli.set(true, for: item)
      _ = try await cli.set(false, for: fresh)
    }
    try fm.createDirectory(
      at: item.file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let config =
      item.id == .codex
      ? "[mcp_servers.other]\ncommand = \"/bin/echo\"\n"
      : #"{"mcpServers":{"other":{"command":"/bin/echo"}}}"#
    try Data(config.utf8).write(to: item.file)
    let on = try await cli.set(true, for: item)
    try #require(on.state == .configured, "CLI \(item.id)")
    let off = try await cli.set(false, for: on)
    let text = try String(contentsOf: item.file, encoding: .utf8)
    try #require(
      off.state == .available && text.contains("other") && !text.contains("diffside-mcp"),
      "CLI untouched registrations")
    print("\(item.id.rawValue) connect and disconnect passed in isolated user profile")
  }
}

struct ClientProcessTests {
  private func shell(_ script: String) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", script]
    process.environment = ["PATH": "/usr/bin:/bin"]
    process.standardInput = FileHandle.nullDevice
    return process
  }

  @Test("Drain either full pipe before the client exits", arguments: [0, 1])
  func fullPipes(exit: Int) throws {
    let process = shell("""
      printf '%1048576s' '' >&2
      printf '%1048576s' ''
      printf 'ok'
      printf 'error' >&2
      exit \(exit)
      """)
    let (success, bytes) = try ClientProcess.run(process, capture: true)
    #expect(success == (exit == 0))
    #expect(bytes.count == 1_048_576 + (success ? 2 : 5))
    #expect(String(decoding: bytes.suffix(success ? 2 : 5), as: UTF8.self) == (success ? "ok" : "error"))
  }

  @Test("Reject oversized output without returning partial settings")
  func oversized() {
    #expect(throws: IntegrationIssue.outputLimit) {
      try ClientProcess.run(shell("printf '%4096s' ''"), capture: true, limit: 1024)
    }
  }

  @Test("A silent client cannot block discovery indefinitely", arguments: [false, true])
  func timeout(capture: Bool) {
    let process = shell("exec sleep 10")
    #expect(throws: IntegrationIssue.timeout) {
      try ClientProcess.run(process, capture: capture, timeout: .milliseconds(150))
    }
    #expect(!process.isRunning)
  }

  @Test("Large valid Codex settings remain discoverable")
  func largeSettings() async throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let home = IntegrationHome(home: fixture.folder)
    try FileManager.default.createDirectory(at: home.codexHome, withIntermediateDirectories: false)
    try Data("# fixture".utf8).write(to: home.config(.codex))
    let cli = home.home.appendingPathComponent("codex")
    let helper = home.home.appendingPathComponent("helper")
    let script = """
      #!/bin/bash
      printf '{"enabled":true,"transport":{"command":"%s/helper"}}' "$HOME"
      printf '%1048576s' ''
      """
    try Data(script.utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let service = IntegrationService(profile: home, helper: helper, directories: [home.home], apps: [:])
    #expect(await service.scan().first?.state == .configured)
  }
}
