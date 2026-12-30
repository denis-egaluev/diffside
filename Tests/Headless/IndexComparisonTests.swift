import DiffsideCore
import Foundation
import Testing

// These synchronous Git reads share the cooperative pool with the other Quick suites.
@Suite(.serialized)
struct IndexComparisonTests {
  @Test("Canceling edits show both versions without refreshing the index")
  func cancelingChanges() throws {
    let fixture = try Fixtures("windows")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("work")
    let repo = try Repository(path: root.path)
    let path = "Tests/Reader.swift"
    let file = root.appendingPathComponent(path)
    let original = try Data(contentsOf: file)
    #expect(try repo.indexComparison("local").files.isEmpty)
    try (original + Data("let staged = true\n".utf8)).write(to: file)
    _ = try repo.git.run(["add", "--", path])
    try original.write(to: file)
    // Resaving unchanged bytes in another file can make git diff update
    // the index despite --no-optional-locks. Compare the actual bytes.
    let other = root.appendingPathComponent("Sources/Review/Author.swift")
    try Data(contentsOf: other).write(to: other, options: .atomic)
    let index = root.appendingPathComponent(".git/index")
    let before = try Data(contentsOf: index)
    let refs = try repo.git.run(["show-ref", "--head"])
    for mode in ["local", "all"] {
      let combined = try repo.indexComparison(mode)
      #expect(combined.files.map(\.path) == [path, path])
      #expect(combined.files.compactMap(\.layer) == [.staged, .unstaged])
      #expect(combined.files.map { $0.working(in: combined) } == [false, true])
      #expect(try repo.indexPreview(combined, path, .staged).patch.contains("+let staged = true"))
      #expect(try repo.indexPreview(combined, path, .unstaged).patch.contains("-let staged = true"))
      let staged = try repo.indexComparison(mode, includeUnstaged: false)
      #expect(!staged.working)
      #expect(staged.files == combined.files.filter { $0.layer == .staged })
      #expect(try repo.indexPreview(staged, path, .staged).patch.contains("+let staged = true"))
    }
    #expect(try Data(contentsOf: index) == before)
    #expect(try repo.git.run(["show-ref", "--head"]) == refs)
    #expect(try Data(contentsOf: file) == original)
    #expect(try repo.git.run(["ls-files", "--others", "--exclude-standard"]).isEmpty)
  }

  @Test("Partial staging, additions, deletions and images use the selected endpoints",
        arguments: [false, true])
  func endpoints(ignore: Bool) throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("repo")
    let repo = try Repository(path: root.path)
    let image = root.appendingPathComponent("icon.png")
    let stagedImage = try Data(contentsOf: image)
    _ = try repo.git.run(["add", "--", "icon.png"])
    let localImage = Data([137, 80, 78, 71, 0, 100])
    try localImage.write(to: image)
    try FileManager.default.removeItem(at: root.appendingPathComponent("staged.txt"))
    let before = try Data(contentsOf: root.appendingPathComponent(".git/index"))
    for mode in ["local", "all"] {
      let diff = try repo.compare(
        base: repo.info.base, target: "HEAD", mode: mode, commit: "", ignore: ignore)
      func preview(_ path: String, _ layer: Change.Layer? = nil) throws -> Preview {
        try repo.indexPreview(diff, path, layer, ignore: ignore)
      }
      let expected: [Change.Layer] = mode == "all" ? [.commits, .staged, .unstaged] : [.staged, .unstaged]
      #expect(diff.files.filter { $0.path == "value.swift" }.compactMap(\.layer) == expected)
      #expect(diff.files.contains { $0.path == "папка/новый.txt" && $0.untracked && $0.layer == nil })
      #expect(diff.files.contains { $0.path == "space.txt" } == !ignore)
      #expect(try preview("value.swift", .staged).patch.contains("-let value = 1\n+let value = 2"))
      #expect(try preview("value.swift", .unstaged).patch.contains("-let value = 2\n+let value = 3"))
      #expect(try preview("staged.txt", .staged).patch.contains("+staged"))
      #expect(try preview("staged.txt", .unstaged).patch.contains("-staged"))
      #expect(try preview("delete.txt", .staged).patch.contains("-delete"))
      #expect(diff.files.filter { $0.path == "delete.txt" }.count == 1)
      #expect(try preview("icon.png", .staged).newImage == stagedImage)
      #expect(try preview("icon.png", .unstaged).oldImage == stagedImage)
      #expect(try preview("icon.png", .unstaged).newImage == localImage)
      let warmed = try repo.preload(diff, context: 3, ignore: ignore, split: false)
      for (i, file) in diff.files.enumerated()
        where ["value.swift", "staged.txt", "delete.txt"].contains(file.path)
      {
        #expect(try warmed[i]?.data.patch == preview(file.path, file.layer).patch)
      }
      let ready = try repo.compare(
        base: repo.info.base, target: "HEAD", mode: mode, commit: "", ignore: ignore,
        includeUnstaged: false)
      #expect(!ready.files.contains { $0.untracked || $0.layer == .unstaged || $0.path == "space.txt" })
      #expect(ready.files.filter { $0.layer == .staged } == diff.files.filter { $0.layer == .staged })
      #expect(ready.files.contains { $0.path == "change.md" } == (mode == "all"))
      #expect(try repo.indexPreview(ready, "icon.png", .staged, ignore: ignore).newImage == stagedImage)
    }
    #expect(try Data(contentsOf: root.appendingPathComponent(".git/index")) == before)
  }

  @Test("A deletion repeated on disk has independent review marks and comment anchors")
  func repeatedDeletion() throws {
    let fixture = try Fixtures("windows")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("work")
    let repo = try Repository(path: root.path)
    let path = "Tests/Reader.swift"
    let file = root.appendingPathComponent(path)
    let original = try Data(contentsOf: file)
    let base = repo.info.head
    _ = try repo.git.run(["rm", "--", path])
    _ = try repo.git.run(["commit", "--no-gpg-sign", "-qm", "Remove reader"])
    try original.write(to: file)
    _ = try repo.git.run(["add", "--", path])
    try FileManager.default.removeItem(at: file)
    let diff = try repo.compare(base: base, target: "HEAD", mode: "all", commit: "", ignore: false)
    let scope = DiscussionScope(
      worktree: repo.info.path, branch: repo.info.branch, base: base, target: "HEAD", commit: "")
    let result = ReviewVersion.identify(diff.files, scope: scope, mode: "all", ignore: false)
    try #require(diff.files.map(\.status) == ["D", "A", "D"])
    #expect(Set(result.keys).count == 3)
    var history = Preferences()
    history.mark(result.versions[2], viewed: true)
    #expect(ReviewProgress(result.versions, marks: history.marks).reviewed == [2])
  }

  @Test("An ordinary working image can be previewed with whitespace ignored")
  func workingImage() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let diff = try repo.compare(
      base: repo.info.base, target: "HEAD", mode: "all", commit: "", ignore: true)
    let preview = try repo.indexPreview(diff, "icon.png", ignore: true)
    #expect(try preview.newImage == Data(contentsOf: repo.git.root.appendingPathComponent("icon.png")))
  }

  @Test("Review marks and anchors survive committing the staged part")
  func committedPart() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let scope = DiscussionScope(
      worktree: repo.info.path, branch: repo.info.branch, base: "HEAD", target: "HEAD", commit: "")
    func versions() throws -> (keys: [String], versions: [ReviewVersion]) {
      let files = try repo.indexComparison("local").files.filter { $0.path == "value.swift" }
      return ReviewVersion.identify(files, scope: scope, mode: "local", ignore: false)
    }
    let before = try versions()
    try #require(before.versions.count == 2)
    var marks = Preferences()
    for version in before.versions { marks.mark(version, viewed: true) }
    #expect(ReviewProgress(before.versions, marks: marks.marks).reviewed == [0, 1])
    _ = try repo.git.run([
      "-c", "user.name=Alex", "-c", "user.email=alex@example.invalid",
      "commit", "--no-gpg-sign", "-qm", "Partial change",
    ])
    let after = try versions()
    #expect(after.keys == [before.keys[1]])
    #expect(ReviewProgress(after.versions, marks: marks.marks).reviewed == [0])
  }

  @Test("MCP asks for the version of a partially staged path and uses its own line")
  func agentTargets() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("repo").resolvingSymlinksInPath().path
    let client = ReviewClient(executable: Fixtures.helper, database: fixture.folder.appendingPathComponent("db"))
    var args: [String: Any] = [
      "worktree": root, "mode": "local", "path": "value.swift", "line": 1, "body": "Check value",
    ]
    _ = try client.call("create_thread", args, expectError: true)
    for (layer, value) in [("staged", 2), ("unstaged", 3)] {
      args["layer"] = layer
      let thread = try client.call("create_thread", args)
      let anchor = try #require(thread["anchor"] as? [String: Any])
      #expect(anchor["layer"] as? String == layer && anchor["version"] == nil)
      #expect(anchor["excerpt"] as? String == "let value = \(value)")
    }
    #expect(throws: Problem.self) {
      try ReviewTarget.resolve(
        worktree: root, base: nil, target: nil, mode: "local", commit: nil, path: "value.swift",
        side: nil, line: 1, startLine: nil, layer: "unstaged", includeUnstaged: false)
    }
  }

  @Test("A changed index cannot supply a patch for an older review version")
  func staleIndex() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let combined = try repo.indexComparison("local")
    _ = try repo.git.run(["add", "--", "value.swift"])
    for layer in [Change.Layer.staged, .unstaged] {
      #expect(throws: Problem.self) { try repo.indexPreview(combined, "value.swift", layer) }
    }
    #expect(throws: Problem.self) { try repo.preload(combined, context: 3, ignore: false, split: false) }
    #expect(try repo.indexPreview(combined, "staged.txt", .staged).patch.contains("+staged"))
  }

  @Test("A worktree matching the merge base retains branch and index versions")
  func mergeBase() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let path = "value.swift"
    try Data("let value = 0\n".utf8).write(to: repo.git.root.appendingPathComponent(path))
    func all(_ includeUnstaged: Bool) throws -> Comparison {
      try repo.compare(
        base: repo.info.base, target: "HEAD", mode: "all", commit: "", ignore: false,
        includeUnstaged: includeUnstaged)
    }
    let diff = try all(true)
    #expect(try repo.indexPreview(diff, path, .commits).patch.contains("-let value = 0\n+let value = 1"))
    #expect(try repo.indexPreview(diff, path, .staged).patch.contains("-let value = 1\n+let value = 2"))
    #expect(try repo.indexPreview(diff, path, .unstaged).patch.contains("-let value = 2\n+let value = 0"))
    let ready = try all(false)
    #expect(ready.files.filter { $0.path == path } == diff.files.filter { $0.path == path && $0.layer != .unstaged })
    _ = try repo.git.run(["add", "--", path])
    let staged = try all(true)
    #expect(staged.files.filter { $0.path == path }.compactMap(\.layer) == [.commits, .staged])
    #expect(try repo.indexPreview(staged, path, .staged).patch.contains("-let value = 1\n+let value = 0"))
    let hidden = try all(false)
    #expect(hidden.files.filter { $0.path == path } == staged.files.filter { $0.path == path })
    #expect(try repo.indexPreview(hidden, path, .commits).patch.contains("-let value = 0\n+let value = 1"))
  }

  @Test("Before the first commit the index compares to the empty tree")
  func unborn() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("empty").path)
    let staged = try repo.indexComparison("local", includeUnstaged: false)
    let combined = try repo.indexComparison("local")
    #expect(staged.files.map(\.path) == ["new staged"])
    #expect(combined.files.map(\.path) == ["new", "new staged"])
    #expect(try repo.indexPreview(staged, "new staged", .staged).note != nil)
    #expect(try repo.indexPreview(combined, "new").note != nil)
  }

  @Test("Unmerged files appear once and do not prevent reviewing other changes")
  func unmerged() throws {
    let fixture = try Fixtures("windows")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("work")
    let repo = try Repository(path: root.path)
    let empty = try repo.git.string(["hash-object", "-t", "tree", "--stdin"])
    _ = try repo.git.run(["read-tree", "-m", empty, "HEAD", "refs/heads/main"])
    let path = "Tests/Reader.swift"
    try Data("unresolved\n".utf8).write(to: root.appendingPathComponent(path))
    try Data("other\n".utf8).write(to: root.appendingPathComponent("Tests/Scroll.swift"))
    #expect(try repo.indexComparison("local", includeUnstaged: false).files.isEmpty)
    let diff = try repo.indexComparison("local")
    let rows = diff.files.filter { $0.path == path }
    #expect(rows.map(\.status) == ["U"])
    let conflict = try #require(rows.first)
    #expect(!conflict.canMarkReviewed)
    #expect(conflict.added == 0 && conflict.removed == 0)
    #expect(throws: Problem.self) { try repo.indexPreview(diff, path) }
    #expect(try repo.indexPreview(diff, "Tests/Scroll.swift").patch.contains("+other"))
  }

  @Test("Staged file and directory replacements preview only the selected path")
  func replacements() throws {
    let fixture = try Fixtures("windows")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("work")
    let repo = try Repository(path: root.path)
    let folder = root.appendingPathComponent("Tests/Reader.swift")
    _ = try repo.git.run(["rm", "-r", "--", "Tests/Reader.swift", "Sources/Review"])
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data("nested\n".utf8).write(to: folder.appendingPathComponent("inside"))
    try Data("flat\n".utf8).write(to: root.appendingPathComponent("Sources/Review"))
    _ = try repo.git.run(["add", "--", "Tests/Reader.swift", "Sources/Review"])
    let diff = try repo.indexComparison("local", includeUnstaged: false)
    let deleted = try repo.indexPreview(diff, "Tests/Reader.swift", .staged).patch
    #expect(deleted.contains("-struct Article") && !deleted.contains("+nested"))
    let added = try repo.indexPreview(diff, "Sources/Review", .staged).patch
    #expect(added.contains("+flat") && !added.contains("-struct Article"))

    let path = "Tests/Scroll.swift"
    let moved = root.appendingPathComponent(path)
    let original = try Data(contentsOf: moved)
    _ = try repo.git.run(["rm", "--", path])
    try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: false)
    try original.write(to: moved.appendingPathComponent("old"))
    try Data("sibling\n".utf8).write(to: moved.appendingPathComponent("new"))
    _ = try repo.git.run(["add", "--", path])
    let renamed = try repo.indexComparison("local", includeUnstaged: false)
    let preview = try repo.indexPreview(renamed, path + "/old", .staged)
    #expect(preview.patch.contains("rename from " + path) && !preview.patch.contains("+sibling"))
  }
}

private extension Repository {
  func indexComparison(_ mode: String, includeUnstaged: Bool = true) throws -> Comparison {
    try compare(
      base: "HEAD", target: "HEAD", mode: mode, commit: "", ignore: false,
      includeUnstaged: includeUnstaged)
  }

  func indexPreview(
    _ diff: Comparison, _ path: String, _ layer: Change.Layer? = nil, ignore: Bool = false
  ) throws -> Preview {
    let file = try #require(diff.files.first { $0.path == path && $0.layer == layer })
    return try preview(file, in: diff, context: 3, ignore: ignore)
  }
}
