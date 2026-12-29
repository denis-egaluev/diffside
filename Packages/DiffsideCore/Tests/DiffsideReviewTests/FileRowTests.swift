import DiffsideReview
import Testing

struct FileRowTests {
  let files = ["Sources/UI/First", "Sources/UI/Second", "Tests/First", "README"]

  @Test("Folder totals include hidden files")
  func progress() {
    let counts = FolderProgress.counts(for: files, reviewed: [0, 3])
    #expect(counts["Sources/"]?.total == 2)
    #expect(counts["Sources/UI/"]?.viewed == 1)
    #expect(counts["Tests/"]?.viewed == 0)
  }

  @Test("Filtering and folding preserve comparison indices", arguments: [false, true])
  func filter(tree: Bool) {
    let rows = FileRow.build(
      paths: files, tree: tree, filter: "FIRST", reviewed: [0], changed: [],
      reviewFilter: .unreviewed, folded: [])
    #expect(rows.compactMap(\.index) == [2])
    let folded = FileRow.build(
      paths: files, tree: tree, filter: "", reviewed: [], changed: [],
      reviewFilter: .all, folded: ["Sources/UI/"])
    #expect(folded.compactMap(\.index) == (tree ? [2, 3] : [0, 1, 2, 3]))
    if tree { #expect(folded.first?.folder == "Sources/UI") }
  }

  @Test("Review queues compose with search without renumbering files", arguments: [false, true])
  func reviewQueues(tree: Bool) {
    func visible(_ filter: FileReviewFilter, search: String = "") -> [Int] {
      FileRow.build(
        paths: files, tree: tree, filter: search, reviewed: [1], changed: [0, 3],
        reviewFilter: filter, folded: []
      ).compactMap(\.index)
    }
    #expect(visible(.changed) == [0, 3])
    #expect(visible(.changed, search: "first") == [0])
    #expect(visible(.neverReviewed) == [2])
    #expect(visible(.unreviewed) == [0, 2, 3])
    #expect(visible(.all) == [0, 1, 2, 3])
  }
}
