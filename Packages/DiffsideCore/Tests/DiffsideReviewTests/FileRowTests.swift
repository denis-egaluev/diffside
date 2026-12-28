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
      paths: files, tree: tree, filter: "FIRST", reviewed: [0], unseen: true, folded: [])
    #expect(rows.compactMap(\.index) == [2])
    let folded = FileRow.build(
      paths: files, tree: tree, filter: "", reviewed: [], unseen: false, folded: ["Sources/UI/"])
    #expect(folded.compactMap(\.index) == (tree ? [2, 3] : [0, 1, 2, 3]))
    if tree { #expect(folded.first?.folder == "Sources/UI") }
  }
}
