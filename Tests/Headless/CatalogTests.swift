import Testing

@Test("MCP advertises its tools and limits optional agent names to writes")
func toolCatalog() throws {
  let fixture = try Fixtures()
  defer { fixture.remove() }
  let client = try Stdio(executable: Fixtures.helper, database: fixture.folder.appendingPathComponent("db"))
  try client.send(1, "initialize", ["protocolVersion": "2025-11-25"])
  _ = try client.result(1)
  try client.send(nil, "notifications/initialized")
  try client.send(2, "tools/list")
  let tools = try #require(try client.result(2)["tools"] as? [Packet])
  #expect(Set(tools.compactMap { $0["name"] as? String }) == [
    "list_threads", "list_reviews", "get_review", "reply", "create_thread", "open_diff", "watch_threads",
  ])
  for tool in tools {
    let name = try #require(tool["name"] as? String)
    let schema = try #require(tool["inputSchema"] as? Packet)
    let properties = try #require(schema["properties"] as? Packet)
    let required = try #require(schema["required"] as? [String])
    let writes = ["create_thread", "reply"].contains(name)
    #expect((properties["agent_name"] != nil) == writes)
    #expect(!required.contains("agent_name"))
  }
}
