import DiffsideCore
import Foundation

import Darwin

typealias Packet = [String: Any]

final class Stdio {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private var buffer = Data()

  init(executable: URL, database: URL, queueOnly: Bool = false) throws {
    process.executableURL = executable
    process.environment = ReviewClient.environment(database: database)
    if queueOnly { process.environment?["DIFFSIDE_TEST_QUEUE_ONLY"] = "1" }
    process.standardInput = input
    process.standardOutput = output
    try process.run()
  }

  deinit { close() }

  func close() {
    try? input.fileHandleForWriting.close()
    let deadline = ProcessInfo.processInfo.systemUptime + 1
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
      Thread.sleep(forTimeInterval: 0.005)
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
  }

  func send(_ id: Int?, _ method: String, _ params: Packet = [:]) throws {
    var packet: Packet = ["jsonrpc": "2.0", "method": method, "params": params]
    packet["id"] = id
    var data = try JSONSerialization.data(withJSONObject: packet)
    data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
  }

  func read(_ timeout: Int32 = 3000) throws -> Packet? {
    let stream = output.fileHandleForReading
    let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout) / 1000
    while !buffer.contains(10) {
      let remaining = Int32(ceil((deadline - ProcessInfo.processInfo.systemUptime) * 1000))
      guard remaining > 0 else { return nil }
      var fd = pollfd(fd: stream.fileDescriptor, events: Int16(POLLIN), revents: 0)
      guard poll(&fd, 1, remaining) > 0 else { return nil }
      let chunk = stream.availableData
      guard !chunk.isEmpty else { throw Problem("Unexpected end of MCP stream") }
      buffer.append(chunk)
    }
    let end = buffer.firstIndex(of: 10)!
    let line = Data(buffer[..<end])
    buffer.removeSubrange(...end)
    return try JSONSerialization.jsonObject(with: line) as? Packet
  }

  func result(_ id: Int, timeout: Int32 = 3000) throws -> Packet {
    guard let packet = try read(timeout), packet["id"] as? Int == id,
      let result = packet["result"] as? Packet
    else { throw Problem("Missing response \(id)") }
    return result
  }

  func payload(_ response: Packet, resource: Bool = false) throws -> Packet {
    guard let content = response[resource ? "contents" : "content"] as? [Packet],
      let text = content.first?["text"] as? String,
      let body = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Packet
    else { throw Problem("Missing thread data") }
    return body
  }
}

// Launch the same framed stdio helper that ships inside the app, on an isolated database.
final class ReviewClient {
  let executable: URL
  let database: URL
  let clientInfo: [String: String]?

  static func environment(database: URL) -> [String: String] {
    var values = ["DIFFSIDE_TEST_DB": database.path]
    // Preserve Xcode's coverage output location without passing the user's environment to MCP.
    values["LLVM_PROFILE_FILE"] = ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"]
    return values
  }

  private var transport: Stdio?
  private var sequence = 1

  init(executable: URL, database: URL, clientInfo: [String: String]? = nil) {
    self.executable = executable
    self.database = database
    self.clientInfo = clientInfo
  }

  private func connected() throws -> Stdio {
    if let transport { return transport }
    let stream = try Stdio(executable: executable, database: database)
    var initialization: Packet = ["protocolVersion": "2025-11-25"]
    initialization["clientInfo"] = clientInfo
    try stream.send(1, "initialize", initialization)
    guard try stream.result(1)["protocolVersion"] as? String == "2025-11-25" else {
      throw Problem("Unexpected MCP protocol version")
    }
    try stream.send(nil, "notifications/initialized")
    transport = stream
    return stream
  }

  func call(_ name: String, _ arguments: Packet, expectError: Bool = false) throws -> Packet {
    let stream = try connected()
    sequence += 1
    try stream.send(sequence, "tools/call", ["name": name, "arguments": arguments])
    let result = try stream.result(sequence, timeout: 15000)
    guard result["isError"] as? Bool == expectError else {
      throw Problem("Unexpected MCP result for \(name): \(result["content"] ?? "")")
    }
    return expectError ? [:] : try stream.payload(result)
  }
}
