import DiffsideReview
import Foundation
import Testing

@Test("Editor search uses UTF-16, ignores case and preserves column order")
func editorSearch() {
  let matches = TextMatch.find("код", in: ["🐾 Код код", "КОД"])
  #expect(matches.map(\.column) == [0, 0, 1])
  #expect(matches.map(\.range.location) == [3, 7, 0])
  #expect(TextMatch.find("", in: ["text"]).isEmpty)
}

@Test("The match limit applies across both panes")
func matchLimit() {
  let matches = TextMatch.find("x", in: ["x", String(repeating: "x", count: 15_000)])
  #expect(matches.count == 15_000)
  #expect(matches.last?.range.location == 14_998)
}
