import Foundation

/// Ranges use the same UTF-16 offsets as NSTextStorage, in pane order.
public struct TextMatch: Sendable, Equatable {
  public let column: Int
  public let range: NSRange

  public static func find(_ query: String, in columns: [String]) -> [Self] {
    guard !query.isEmpty else { return [] }
    var matches = [Self]()
    for (column, source) in columns.enumerated() {
      let text = source as NSString
      var start = 0
      while start < text.length && matches.count < 15_000 {
        if Task.isCancelled { return [] }
        let range = text.range(
          of: query, options: .caseInsensitive,
          range: NSRange(location: start, length: text.length - start))
        guard range.location != NSNotFound, range.length > 0 else { break }
        matches.append(Self(column: column, range: range))
        start = NSMaxRange(range)
      }
    }
    return matches
  }
}
