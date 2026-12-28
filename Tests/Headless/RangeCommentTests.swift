import Foundation
import Testing

struct RangeCommentTests {
  enum Side: String, CaseIterable, Sendable {
    case old, new
    var expected: String { self == .old ? "2\n3" : "new two\nnew three" }
  }

  @Test("Range comment quotes the selected side", arguments: Side.allCases)
  func quote(_ side: Side) throws {
    let fixture = try Fixtures("comments")
    defer { fixture.remove() }

    let anchor = try fixture.comment(on: side, lines: 2...3)

    #expect(anchor.startLine == 2)
    #expect(anchor.line == 3)
    #expect(anchor.excerpt == side.expected)
    #expect(anchor.endExcerpt == nil)
  }
}

private struct AnchorResponse: Decodable {
  let startLine: Int
  let line: Int
  let excerpt: String
  let endExcerpt: String?
}

private extension Fixtures {
  func comment(on side: RangeCommentTests.Side, lines: ClosedRange<Int>) throws -> AnchorResponse {
    let client = ReviewClient(executable: Self.helper, database: folder.appendingPathComponent("reviews.sqlite3"))
    let result = try client.call("create_thread", [
      "worktree": folder.appendingPathComponent("comments").path, "base": "main",
      "path": "Пример файла.swift", "side": side.rawValue, "start_line": lines.lowerBound,
      "line": lines.upperBound, "body": "Check the selected range",
    ])
    let anchor = try #require(result["anchor"] as? [String: Any])
    return try JSONDecoder().decode(AnchorResponse.self, from: JSONSerialization.data(withJSONObject: anchor))
  }
}
