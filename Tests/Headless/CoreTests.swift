import Testing
@testable import DiffsideCore
import Foundation
import Synchronization

struct CoreTests {
  @Test("Local review marks follow content across saves, replacements and reverts")
  func localReviewMarks() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let root = repo.git.root
    let paths = ["value.swift", "папка/новый.txt", "icon.png", "binary"]
    let time = Date(timeIntervalSince1970: 1_700_000_000)
    func write(_ value: UInt8, at date: Date, atomic: Bool = false) throws {
      for path in paths {
        let url = root.appendingPathComponent(path)
        let binary = path == "icon.png" || path == "binary"
        let bytes = Data([binary ? 0 : 65, value, 10])
        try bytes.write(to: url, options: atomic ? .atomic : [])
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
      }
    }
    let scope = DiscussionScope(
      worktree: root.path, branch: repo.info.branch, base: "", target: "HEAD", commit: "")
    func keys() throws -> [ReviewVersion] {
      let diff = try repo.compare(base: "", target: "HEAD", mode: "local", commit: "", ignore: false)
      let files = try paths.map { path in
        try #require(diff.files.first { $0.path == path && $0.working(in: diff) })
      }
      let (keys, versions) = ReviewVersion.identify(files, scope: scope, mode: "local", ignore: false)
      for (file, key) in zip(files, keys) {
        #expect(key != file.reviewVersion(root: root.path, ignore: true))
        #expect(key != file.reviewVersion(root: root.path + "-other", ignore: false))
      }
      return versions
    }
    try write(66, at: time)
    var history = Preferences()
    for key in try keys() { history.mark(key, viewed: true) }
    let later = time.addingTimeInterval(60)
    try write(66, at: later, atomic: true)
    let saved = try keys()
    #expect(saved == history.marks.map(\.value))
    try write(67, at: later)
    let changed = try keys()
    #expect(Set(changed).isDisjoint(with: saved))
    let progress = ReviewProgress(changed, marks: history.marks)
    #expect(progress.changed == Set(paths.indices))
    #expect(progress.reviewed.isEmpty)
    try write(66, at: later)
    let restored = try keys()
    #expect(restored == history.marks.map(\.value))
    #expect(ReviewProgress(restored, marks: history.marks).changed.isEmpty)
    try fixture.run("verify-git")
  }

  @Test("Staging identical bytes keeps the mark in either Git object format", arguments: ["sha1", "sha256"])
  func stagingReviewMarks(format: String) throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let git = try Git(fixture.folder)
    _ = try git.run(["init", "-q", "--object-format=" + format, "-b", "main"])
    let path = "Value.swift"
    let file = fixture.folder.appendingPathComponent(path)
    try Data("let value = 42\n".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    let repo = try Repository(path: fixture.folder.path)
    let scope = DiscussionScope(
      worktree: repo.info.path, branch: "main", base: "HEAD", target: "HEAD", commit: "")
    func versions() throws -> [ReviewVersion] {
      let diff = try repo.compare(base: "HEAD", target: "HEAD", mode: "local", commit: "", ignore: false)
      return ReviewVersion.identify(diff.files, scope: scope, mode: "local", ignore: false).versions
    }
    var history = Preferences()
    history.mark(try #require(try versions().first), viewed: true)
    _ = try git.run(["add", "--", path])
    let staged = try versions()
    #expect(ReviewProgress(staged, marks: history.marks).reviewed == [0])
    try Data("let value = 43\n".utf8).write(to: file)
    let partial = try versions()
    #expect(partial.count == 2 && partial.first == staged.first)
    #expect(ReviewProgress(partial, marks: history.marks).reviewed == [0])
    try Data("let value = 42\n".utf8).write(to: file)
    #expect(try versions() == staged)
  }

  @Test("A deletion and untracked replacement with the same path have independent marks")
  func replacementReviewMarks() throws {
    let fixture = try Fixtures("comments")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("comments").path)
    let path = "Пример файла.swift"
    _ = try repo.git.run(["rm", "--cached", "--", path])
    let diff = try repo.compare(base: "", target: "HEAD", mode: "local", commit: "", ignore: false)
    let scope = DiscussionScope(
      worktree: repo.info.path, branch: repo.info.branch, base: "", target: "HEAD", commit: "")
    let files = diff.files.filter { $0.path == path }
    let versions = ReviewVersion.identify(files, scope: scope, mode: "local", ignore: false).versions
    let removed = try #require(files.firstIndex { $0.status == "D" })
    let replacement = try #require(files.firstIndex { $0.untracked })
    var history = Preferences()
    history.mark(versions[removed], viewed: true)
    let first = ReviewProgress(versions, marks: history.marks)
    #expect(first.reviewed == [removed] && first.changed.isEmpty)
    history.mark(versions[replacement], viewed: true)
    let both = ReviewProgress(versions, marks: history.marks)
    #expect(both.reviewed == [removed, replacement] && both.changed.isEmpty)
  }

  @Test("Background checks only reread changed local files in a 1,000-file comparison")
  func incrementalReviewMarks() throws {
    let fixture = try Fixtures("comments")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("comments")
    var repo = try Repository(path: root.path)
    let reads = Mutex<[String]>([])
    repo.readLocal = { file, root, limit in
      reads.withLock { $0.append(file.path) }
      return try file.readLocal(root, limit: limit)
    }
    func compare(_ previous: Comparison? = nil) throws -> Comparison {
      try repo.compare(
        base: "", target: "HEAD", mode: "local", commit: "", ignore: false, previous: previous)
    }
    // The fixture already contains one untracked file.
    for i in 0..<998 {
      try Data("new\n".utf8).write(to: root.appendingPathComponent("file-\(i)"))
    }
    let tracked = root.appendingPathComponent("Пример файла.swift")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    func edit(_ text: String) throws {
      try Data(text.utf8).write(to: tracked)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: tracked.path)
    }
    try edit("before")
    let first = try compare()
    #expect(first.files.count == 1_000)
    #expect(reads.withLock { $0.count } == 1_000)
    reads.withLock { $0.removeAll() }
    let second = try compare(first)
    #expect(second == first)
    #expect(reads.withLock { $0.isEmpty })
    try edit("after!")
    let changed = try compare(second)
    #expect(reads.withLock { $0 } == [tracked.lastPathComponent])
    #expect(changed != second)
    reads.withLock { $0.removeAll() }
    try Data("line 1\nline 2\n".utf8).write(
      to: root.appendingPathComponent("file-42"), options: .atomic)
    let replaced = try compare(changed)
    #expect(reads.withLock { $0 } == ["file-42"])
    #expect(replaced.files.first { $0.path == "file-42" }?.added == 2)
    #expect(try compare() == replaced)
  }

  @Test("Oversized and concurrently replaced local files cannot inherit reviewed marks")
  func unverifiableLocalChanges() throws {
    let fixture = try Fixtures("comments")
    defer { fixture.remove() }
    let root = fixture.folder.appendingPathComponent("comments")
    var repo = try Repository(path: root.path)
    let file = root.appendingPathComponent("New.txt")
    func change() throws -> Change {
      let diff = try repo.compare(base: "", target: "HEAD", mode: "local", commit: "", ignore: false)
      return try #require(diff.files.first { $0.path == "New.txt" })
    }
    let original = try change()
    #expect(original.canMarkReviewed)
    try Data(count: 8_000_001).write(to: file)
    let large = try change()
    #expect(!large.canMarkReviewed && large.binary)
    try Data("one\ntwo\nthree\n".utf8).write(to: file)
    repo.readLocal = { item, dir, limit in
      let data = try item.readLocal(dir, limit: limit)
      try Data("other version\n".utf8).write(to: file, options: .atomic)
      return data
    }
    let raced = try change()
    #expect(!raced.canMarkReviewed)
    #expect(raced.reviewVersion(root: root.path, ignore: false)
      != original.reviewVersion(root: root.path, ignore: false))
  }

  @Test("Git comparisons, working tree and bounded preview cache")
  func compareWorktrees() throws {
    let fixture = try Fixtures("git")
    defer { fixture.remove() }
    let repo = try Repository(path: fixture.folder.appendingPathComponent("repo").path)
    let local = try repo.compare(
      base: "", target: "HEAD", mode: "local", commit: "", ignore: false)
    let branch = try repo.compare(
      base: repo.info.base, target: "HEAD", mode: "branch", commit: "", ignore: false)
    let all = try repo.compare(
      base: repo.info.base, target: "HEAD", mode: "all", commit: "", ignore: false)
    let first = try repo.compare(
      base: repo.info.base, target: "HEAD", mode: "branch", commit: branch.commits.last!.ref,
      ignore: false)
    let noSpaces = try repo.compare(
      base: "", target: "HEAD", mode: "local", commit: "", ignore: true)
    func paths(_ diff: Comparison) -> Set<String> { Set(diff.files.map(\.path)) }
    func preview(_ diff: Comparison, _ path: String, _ layer: Change.Layer? = nil) throws -> Preview {
      guard let f = diff.files.first(where: { $0.path == path && (layer == nil || $0.layer == layer) }) else {
        throw Problem("Missing \(path): \(paths(diff))")
      }
      return try repo.preview(f, in: diff, context: 3, ignore: false)
    }
    print("branch", paths(branch), "local", paths(local), "all", paths(all))
    try #require(
      repo.info.branch == "feature" && repo.info.base == "refs/heads/main", "default branch")
    try #require(repo.info.trees.count == 2, "linked worktrees")
    try #require(
      branch.count == 2
        && paths(branch) == ["new name.txt", "value.swift", "change.md", "icon.png"],
      "merge base excludes base-only commit")
    try #require(paths(first) == ["value.swift", "new name.txt"], "single commit")
    try #require(
      branch.files.contains {
        $0.status == "R" && $0.before == "old name.txt" && $0.path == "new name.txt"
      }, "rename")
    try #require(try preview(branch, "new name.txt").note != nil, "rename preview")
    try #require(
      paths(local) == [
        "staged.txt", "value.swift", "space.txt", "delete.txt", "папка/новый.txt", "test.link",
        "[abc].txt", "zero", "binary", "note\t2", "icon.png", "literal*", "empty staged",
        "другой файл.txt", "tab\tfile",
      ], "unstaged, staged, and untracked")
    try #require(paths(noSpaces) == paths(local).subtracting(["space.txt"]), "ignore whitespace")
    try #require(paths(all) == paths(local).union(paths(branch)), "all paths")
    try #require(
      try preview(all, "value.swift", .commits).patch.contains("-let value = 0\n+let value = 1"),
      "branch part of the full comparison")
    for diff in [all, local] {
      try #require(
        try preview(diff, "value.swift", .staged).patch.contains("-let value = 1\n+let value = 2"))
      try #require(
        try preview(diff, "value.swift", .unstaged).patch.contains("-let value = 2\n+let value = 3"))
    }
    try #require(
      try preview(branch, "value.swift").patch.contains("+let value = 1"), "branch comparison")
    try #require(try preview(local, "staged.txt").patch.contains("+staged"), "index")
    try #require(try preview(local, "delete.txt").patch.contains("-delete"), "delete")
    try #require(try preview(local, "literal*").patch.contains("+wildcard"), "literal pathspec")
    try #require(
      try preview(local, "папка/новый.txt").patch.contains("+hello\n+world\n\\ No newline"),
      "utf8 untracked")
    try #require(
      try preview(local, "test.link").patch.contains("+value.swift"),
      "symbolic link, not its target")
    try #require(try preview(local, "binary").note != nil, "binary")
    try #require(try preview(local, "zero").note != nil, "empty")
    let img = try preview(branch, "icon.png")
    let workImg = try preview(local, "icon.png")
    try #require(
      img.newImage != nil && img.oldImage != nil && workImg.oldImage == img.newImage
        && workImg.oldImage != workImg.newImage, "images")
    for (comparison, ignore, context) in [
      (all, false, 3), (local, false, 0), (noSpaces, true, 10), (branch, false, 3),
    ] {
      let batch = try repo.preload(comparison, context: context, ignore: ignore, split: true)
      var cache = PreviewCache()
      cache.merge(batch)
      for (index, file) in comparison.files.enumerated() where !file.binary && !file.untracked {
        let version = PreviewSource(file, root: repo.git.root, working: file.working(in: comparison))
        if file.path == "tab\tfile" {
          try #require(cache.get(index, source: version) == nil, "quoted path uses single reader")
          try #require(
            try preview(comparison, file.path).patch.contains("+quoted path"),
            "quoted path contents")
          continue
        }
        guard let item = cache.get(index, source: version) else {
          throw Problem("Missing prepared diff for \(file.path)")
        }
        let direct = try repo.preview(file, in: comparison, context: context, ignore: ignore)
        try #require(
          item.data.patch == direct.patch && item.data.note == direct.note,
          "batch vs single for \(file.path)")
        try #require(
          item.layout.rows.count == Patch(direct.patch, split: true).rows.count, "prepared columns")
      }
    }
    try #require(
      try repo.preload(all, context: 1_000_000, ignore: false, split: false).isEmpty,
      "no eager full-file diffs")
    let index = all.files.firstIndex(where: { $0.path == "literal*" })!
    let file = all.files[index]
    let value = repo.git.root.appendingPathComponent(file.path)
    let original = try Data(contentsOf: value)
    var cache = PreviewCache()
    cache.merge(try repo.preload(all, context: 3, ignore: false, split: false))
    let source = PreviewSource(file, root: repo.git.root, working: true)
    try #require(cache.get(index, source: source) != nil, "warm cache")
    try Data("let value = 9\n".utf8).write(to: value, options: .atomic)
    let replacement = PreviewSource(file, root: repo.git.root, working: true)
    try #require(cache.get(index, source: replacement) == nil, "replace file with same size")
    try #require(
      try preview(all, file.path).patch.contains("+let value = 9"), "re-read working change")
    try original.write(to: value, options: .atomic)
    let small = PreparedPreview(Preview(patch: "test"), split: false, source: source)
    for i in 0...512 { cache.put(small, at: i) }
    try #require(
      cache.get(0, source: source) == nil && cache.get(512, source: source) != nil,
      "bounded eviction")
    print("Bulk Git patches, working file invalidation, cache bounds and context checks passed")
    let other = try repo.compare(
      base: "refs/heads/feature", target: "refs/heads/main", mode: "branch", commit: "",
      ignore: false)
    try #require(paths(other) == ["base-only"], "non-current ref")
    let unborn = try Repository(path: fixture.folder.appendingPathComponent("empty").path)
    let initial = try unborn.compare(
      base: "HEAD", target: "HEAD", mode: "local", commit: "", ignore: false)
    try #require(paths(initial) == ["new", "new staged"], "unborn branch")
    try fixture.run("verify-git")
  }

  @Test("Hunk numbering, paired lines, Unicode and inline changes")
  func parsePatches() throws {
    let patch =
      "@@ -5,2 +5,3 @@ title\n context\n-old text\n+new text\n+++ strange\n@@ -20 +21 @@\n-до 😅\n+после 🎯\n\\ No newline at end of file\n"
    let flat = Patch(patch, split: false)
    let pair = Patch(patch, split: true)
    try #require(
      flat.hunks.count == 2 && flat.rows[2][0].old == 6 && flat.rows[3][0].new == 6, "line numbers")
    try #require(pair.rows[2][0].edits.count == 1 && pair.rows[2][1].edits.count == 1, "word changes")
    try #require(
      pair.rows[3][0].kind == .blank && pair.rows[3][1].text == "++ strange", "paired diff")
    try #require(pair.rows.last?[0].kind == .note, "no newline")
    let tokens = Patch(
      "@@ -1 +1 @@\n-let foo = f(old, a: 10)\n+let foo = f(new, a: 20)\n", split: true)
    try #require(
      tokens.rows[1][0].edits.count == 2 && tokens.rows[1][1].edits.count == 2, "multiple changes")
    print("Git integration and patch checks passed")
  }
}
