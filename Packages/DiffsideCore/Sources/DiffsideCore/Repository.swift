import CryptoKit
import Foundation

public struct Ref: Codable, Equatable, Sendable {
  public let name: String
  public let ref: String

  public init(name: String, ref: String) {
    self.name = name
    self.ref = ref
  }
}
public struct Checkout: Codable, Equatable, Sendable {
  public var path: String
  public var name: String

  public init(path: String, name: String) {
    self.path = path
    self.name = name
  }
}
public struct RepoInfo: Codable, Equatable, Sendable {
  public let path: String
  public let branch: String
  public let head: String
  public let refs: [Ref]
  public let base: String
  public let trees: [Checkout]
}

extension stat {
  // An atomic save replaces the inode. An in-place write can restore mtime but changes ctime.
  var cacheKey: String {
    "\(st_dev):\(st_ino):\(st_size):\(st_mtimespec.tv_sec):\(st_mtimespec.tv_nsec):\(st_ctimespec.tv_sec):\(st_ctimespec.tv_nsec)"
  }
}

public struct Change: Codable, Equatable, Sendable {
  public enum Layer: String, Codable, Hashable, Sendable {
    case commits, staged, unstaged
  }

  // Staged files have a stable identity even when worktree edits are hidden.
  // Other rows only need a separate source when they share a path with an index edit.
  public internal(set) var layer: Layer?
  var repeatsBranchEdit: Bool?
  public var path: String
  public var before: String
  public var status: String
  public var oldMode: String
  public var newMode: String
  public var oldID: String
  public var newID: String
  public var added = 0
  public var removed = 0
  public var binary = false
  public var stamp = ""
  public var untracked = false
  private(set) var localState: String?
  private(set) var localBlobID: String?

  public func working(in diff: Comparison) -> Bool {
    source(in: diff).working
  }

  func source(in diff: Comparison) -> Comparison.Source {
    switch layer {
    case .commits: .commits
    case .staged: .staged
    case .unstaged: .unstaged
    case nil: diff.source
    }
  }

  var needsLocalContents: Bool { status != "D" && newID.allSatisfy { $0 == "0" } }
  public var canMarkReviewed: Bool {
    status != "U" && (!needsLocalContents || stamp.hasPrefix("sha256:"))
  }

  public var oneSided: Bool { untracked || status == "?" || status == "A" || status == "D" }

  public static func isImagePath(_ path: String) -> Bool {
    ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "heic", "heif", "tiff", "tif"]
      .contains((path as NSString).pathExtension.lowercased())
  }

  mutating func inspect(
    _ root: URL, previous: Change?, objectIDLength: Int, read: (Change, URL, Int) throws -> Data
  ) {
    let location = root.appendingPathComponent(path).path
    if untracked { binary = true }
    var info = stat()
    stamp = "unverified"
    guard lstat(location, &info) == 0 else { return }
    let state = info.cacheKey
    localState = state
    if untracked {
      if info.st_mode & S_IFMT == S_IFLNK {
        newMode = "120000"
      } else if info.st_mode & S_IXUSR != 0 {
        newMode = "100755"
      }
    }
    if let previous, previous.localState == state, previous.untracked == untracked,
      previous.newMode == newMode, previous.canMarkReviewed
    {
      stamp = previous.stamp
      localBlobID = previous.localBlobID
      if untracked {
        added = previous.added
        binary = previous.binary
      }
      return
    }

    // Keep an unverified preview distinct from a review mark if a file changes during the read.
    let limit = untracked ? 8_000_000 : (Self.isImagePath(path) ? 12_000_000 : 4_000_000)
    guard info.st_size <= limit, let bytes = try? read(self, root, limit),
      bytes.count == info.st_size, lstat(location, &info) == 0, info.cacheKey == state
    else {
      stamp = "unverified:" + state
      return
    }
    stamp = "sha256:" + Data(SHA256.hash(data: bytes)).base64EncodedString()
    // A resave can make Git report a zero ID for bytes identical to a staged
    // or committed blob. Use the repository's object format without writing it.
    func blobID<H: HashFunction>(_ type: H.Type) -> String {
      var hash = H()
      hash.update(data: Data("blob \(bytes.count)\0".utf8))
      hash.update(data: bytes)
      return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    localBlobID = objectIDLength == 64 ? blobID(SHA256.self) : blobID(Insecure.SHA1.self)
    if untracked {
      binary = bytes.prefix(8000).contains(0)
      if !binary {
        added = bytes.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        if !bytes.isEmpty && bytes.last != 10 { added += 1 }
      }
    }
  }

  public func readLocal(_ root: URL, limit: Int) throws -> Data {
    let file = root.appendingPathComponent(path)
    let parent = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
    guard parent == root.path || parent.hasPrefix(root.path + "/") else {
      throw Problem(String(localized: "Файл находится вне репозитория."))
    }
    if newMode == "120000" {
      return Data(try FileManager.default.destinationOfSymbolicLink(atPath: file.path).utf8)
    }
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Problem(String(localized: "Не удалось открыть файл. Нажмите ⌘R, чтобы обновить сравнение.")) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw Problem(String(localized: "Предпросмотр файлов этого типа недоступен."))
    }
    guard info.st_size <= limit else { throw Problem(String(localized: "Файл слишком большой для предпросмотра.")) }
    return try handle.read(upToCount: limit) ?? Data()
  }
}

public struct Comparison: Codable, Equatable, Sendable {
  enum Source: String, Codable, Sendable {
    case commits, combined, staged, unstaged

    var working: Bool { self == .combined || self == .unstaged }
    var usesIndex: Bool { self == .staged || self == .unstaged }

    func revisions(from start: String, to end: String) -> [String] {
      switch self {
      case .commits: [start, end]
      case .combined: [start]
      case .staged: ["--cached", "--diff-filter=u", end]
      case .unstaged: []
      }
    }
  }

  public let files: [Change]
  public let commits: [Ref]
  public let start: String
  public let end: String
  fileprivate let source: Source
  public var working: Bool { source.working }
  public let count: Int
}

public struct Preview: Codable, Sendable {
  public var patch = ""
  public var oldImage: Data?
  public var newImage: Data?
  public var note: String?

  public init(patch: String = "", oldImage: Data? = nil, newImage: Data? = nil, note: String? = nil) {
    self.patch = patch
    self.oldImage = oldImage
    self.newImage = newImage
    self.note = note
  }
}

public struct Repository: Sendable {
  public let git: Git
  public let info: RepoInfo
  var readLocal: @Sendable (Change, URL, Int) throws -> Data = { try $0.readLocal($1, limit: $2) }

  public init(path: String) throws {
    let folder = URL(fileURLWithPath: path, isDirectory: true)
    let root = try Git(folder).string(["rev-parse", "--show-toplevel"])
    let g = try Git(URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath())
    git = g
    let head = (try? g.commit("HEAD")) ?? ""
    let branch = try g.string(["symbolic-ref", "--short", "-q", "HEAD"], accepting: [0, 1])
    let rawRefs = try g.string([
      "for-each-ref", "--sort=-committerdate", "--format=%(refname)%00%(symref)", "refs/heads",
      "refs/remotes",
    ])
    var origin = ""
    var locals = [Ref]()
    var remotes = [Ref]()
    for line in rawRefs.split(separator: "\n") {
      let parts = line.split(separator: "\0", omittingEmptySubsequences: false)
      guard parts.count == 2 else { continue }
      let ref = String(parts[0])
      if ref == "refs/remotes/origin/HEAD" {
        origin = String(parts[1])
        continue
      }
      if !parts[1].isEmpty { continue }
      if ref.hasPrefix("refs/heads/") {
        locals.append(Ref(name: String(ref.dropFirst(11)), ref: ref))
      } else {
        remotes.append(Ref(name: String(ref.dropFirst(13)), ref: ref))
      }
    }
    let refs = locals + remotes
    let priorities = [
      origin, "refs/remotes/origin/develop", "refs/heads/develop", "refs/remotes/origin/main",
      "refs/heads/main", "refs/remotes/origin/master", "refs/heads/master",
    ]
    let base =
      priorities.first(where: { key in refs.contains { $0.ref == key } }) ?? refs.first?.ref
      ?? "HEAD"
    var trees = [Checkout]()
    for field in try g.run(["worktree", "list", "--porcelain", "-z"]).fields {
      if field.hasPrefix("worktree ") {
        trees.append(Checkout(path: String(field.dropFirst(9)), name: ""))
      } else if field.hasPrefix("branch refs/heads/"), !trees.isEmpty {
        trees[trees.count - 1].name = String(field.dropFirst("branch refs/heads/".count))
      } else if field.hasPrefix("HEAD "), !trees.isEmpty {
        trees[trees.count - 1].name = String(field.dropFirst(5).prefix(8))
      }
    }
    info = RepoInfo(
      path: g.root.path, branch: branch.isEmpty ? "HEAD · " + head.prefix(8) : branch, head: head,
      refs: refs, base: base, trees: trees.filter { !$0.name.isEmpty })
  }

  public func compare(
    base: String, target: String, mode: String, commit: String, ignore: Bool,
    includeUnstaged: Bool = true, previous: Comparison? = nil
  ) throws -> Comparison {
    let empty = try git.string(["hash-object", "-t", "tree", "--stdin"])
    let current = target == "HEAD"
    let unborn = current && info.head.isEmpty
    let end = unborn ? empty : try git.commit(target)
    let local = mode == "local" || unborn
    let includesIndex = local || (current && mode == "all" && commit.isEmpty)
    var start = end
    var finish = end
    var commits = [Ref]()
    var count = 0
    if !local {
      let from = try git.commit(base)
      start = try git.string(["merge-base", from, end], accepting: [0, 1])
      guard !start.isEmpty else {
        throw Problem(String(localized: "У веток нет общего предка. Выберите другую базовую ветку."))
      }
      let range = from + ".." + end
      count = Int(try git.string(["rev-list", "--count", range])) ?? 0
      let history = try git.string(["log", "-n", "500", "--format=%H%x00%s", range, "--"])
      commits = history.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count == 2 ? Ref(name: String(parts[1]), ref: String(parts[0])) : nil
      }
      if !commit.isEmpty {
        guard commits.contains(where: { $0.ref == commit }) else {
          throw Problem(String(localized: "Этого коммита нет в текущем сравнении. Выберите другой коммит."))
        }
        finish = commit
        start = (try? git.commit(commit + "^1")) ?? empty
      }
    }
    func list(_ source: Comparison.Source) throws -> [Change] {
      try Task.checkCancellation()
      let bytes = try git.diff(
        source.revisions(from: start, to: finish),
        flags: ["--raw", "--numstat", "-z", "--abbrev=64"] + (ignore ? ["-w"] : []))
      return try Self.parse(bytes.fields, ignore: ignore)
    }
    // When unstaged edits are hidden, don't enumerate or inspect disk files.
    // With no branch range, read the index and worktree separately once.
    let source: Comparison.Source = includesIndex && includeUnstaged
      ? (start == finish ? .unstaged : .combined) : .commits
    var changes = source == .commits && start == finish ? [] : try list(source)
    var untracked = [Change]()
    if source.working {
      let other = try git.run(["ls-files", "--others", "--exclude-standard", "-z"]).fields
      untracked = other.filter { !$0.hasSuffix("/") }.map { path in
        Change(
          path: path, before: path, status: "?", oldMode: "000000", newMode: "100644",
          oldID: "", newID: "", untracked: true)
      }
      changes += untracked
    }
    if includesIndex {
      let staged = try list(.staged)
      if !staged.isEmpty {
        let branch = source == .commits ? changes : (start == finish ? [] : try list(.commits))
        let disk = source == .unstaged ? changes : (source.working ? try list(.unstaged) + untracked : [])
        changes = Self.includingIndex(net: changes, commits: branch, staged: staged, unstaged: disk)
      }
    }
    if source.working {
      var prior = [String: Change]()
      for file in previous?.files ?? [] where file.localState != nil {
        prior[file.path] = file
      }
      for i in changes.indices where changes[i].status != "U" {
        if let layer = changes[i].layer, layer != .unstaged { continue }
        // With -w Git can report the computed worktree blob ID even though
        // that blob isn't stored. The right side here is always on disk.
        if ignore || source == .unstaged || changes[i].layer == .unstaged,
          changes[i].status != "D", changes[i].newMode != "160000" {
          changes[i].newID = String(repeating: "0", count: changes[i].newID.count)
        }
        guard changes[i].needsLocalContents else { continue }
        try Task.checkCancellation()
        changes[i].inspect(
          git.root, previous: prior[changes[i].path], objectIDLength: empty.count, read: readLocal)
      }
    }
    if includesIndex {
      // The stable sort preserves commit, index, then worktree order within a path.
      changes.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
      // A branch edit A → B, staged undo B → A and working edit A → B
      // can produce the same patch twice (including identical deletions).
      // Disambiguate only the repeat, leaving ordinary version keys intact.
      for i in changes.indices where changes[i].layer == .unstaged && i >= 2 {
        let branch = changes[i - 2], disk = changes[i]
        if branch.layer == .commits, branch.path == disk.path, branch.oldID == disk.oldID,
          branch.newID == (disk.localBlobID ?? disk.newID), branch.status == disk.status,
          branch.newMode == disk.newMode, branch.oldMode == disk.oldMode {
          changes[i].repeatsBranchEdit = true
        }
      }
    }
    return Comparison(
      files: changes, commits: commits, start: start, end: finish, source: source, count: count)
  }

  // The net diff can hide part or all of an index edit. Expand just the
  // paths touched by the index, keeping unrelated files as-is.
  private static func includingIndex(
    net: [Change], commits: [Change], staged: [Change], unstaged: [Change]
  ) -> [Change] {
    var split = Set<String>()
    for file in staged {
      split.insert(file.path)
      split.insert(file.before)
    }

    // Follow renames through all endpoints so the old name doesn't leave
    // a duplicate net deletion or lose a change from the branch.
    var aliases = [String: [String]]()
    for list in [net, commits, staged, unstaged] {
      for file in list where file.before != file.path {
        aliases[file.before, default: []].append(file.path)
        aliases[file.path, default: []].append(file.before)
      }
    }
    var pending = Array(split)
    while let path = pending.popLast() {
      for name in aliases[path] ?? [] where split.insert(name).inserted { pending.append(name) }
    }
    var result = net.filter { !split.contains($0.path) }
    func append(_ list: [Change], layer: Change.Layer) {
      for var file in list where split.contains(file.path) {
        file.layer = layer
        result.append(file)
      }
    }
    append(commits, layer: .commits)
    append(staged, layer: .staged)
    append(unstaged, layer: .unstaged)
    return result
  }

  static func parse(_ fields: [String], ignore: Bool) throws -> [Change] {
    var i = 0
    let malformed = Problem(String(localized: "Не удалось прочитать список изменений, полученный от Git."))
    func next() throws -> String {
      guard i < fields.count else { throw malformed }
      defer { i += 1 }
      return fields[i]
    }
    var raw = [Change]()
    var conflicts = Set<String>()
    while i < fields.count, fields[i].hasPrefix(":") {
      let header = try next().dropFirst().split(separator: " ").map(String.init)
      guard header.count == 5 else { throw malformed }
      let status = String(header[4].prefix(1))
      let before = try next()
      let path = (status == "R" || status == "C") ? try next() : before
      if status == "U" { conflicts.insert(path) }
      raw.append(
        Change(
          path: path, before: before, status: status, oldMode: header[0], newMode: header[1],
          oldID: header[2], newID: header[3]))
    }
    var stats = [String: (Int, Int, Bool)]()
    while i < fields.count {
      let row = try next().split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      guard row.count == 3 else { throw malformed }
      var path = String(row[2])
      if path.isEmpty {
        _ = try next()
        path = try next()
      }
      stats[path] = (Int(row[0]) ?? 0, Int(row[1]) ?? 0, row[0] == "-")
    }
    return raw.compactMap { file in
      // Git can report both U and M for one unmerged path. Its combined
      // merge diff has no single index version or meaningful two-way stats.
      if conflicts.contains(file.path) { return file.status == "U" ? file : nil }
      var f = file
      if let stat = stats[f.path] { (f.added, f.removed, f.binary) = stat }
      // Disabling Git's index refresh leaves raw entries for stat-only
      // changes. The matching numstat is absent if the bytes are unchanged.
      if f.status == "M", f.oldMode == f.newMode,
        stats[f.path] == nil || (ignore && !f.binary && f.added == 0 && f.removed == 0) {
        return nil
      }
      return f
    }
  }

  public func preview(_ file: Change, in diff: Comparison, context: Int, ignore: Bool) throws -> Preview {
    guard file.status != "U" else {
      throw Problem(String(localized: "Сначала разрешите конфликт в Git и обновите сравнение (⌘R)."))
    }
    if Change.isImagePath(file.path),
      file.binary || (file.status == "R" && file.oldID == file.newID && !file.oldID.isEmpty)
    {
      func image(_ id: String, local: Bool) throws -> Data? {
        let maxSize = 12_000_000
        let bytes: Data
        if local {
          bytes = try file.readLocal(git.root, limit: maxSize)
          try checkWorkingVersion(file, in: diff)
        } else if !id.isEmpty && !id.allSatisfy({ $0 == "0" }) {
          bytes = try git.run(["cat-file", "blob", id], limit: maxSize)
        } else {
          return nil
        }
        return bytes
      }
      return try Preview(
        oldImage: image(file.oldID, local: false),
        newImage: image(
          file.newID,
          local: file.working(in: diff) && file.status != "D" && file.newID.allSatisfy { $0 == "0" }))
    }
    if file.binary { return Preview(note: String(localized: "Просмотр недоступен. Файл двоичный или слишком большой.")) }
    if file.added + file.removed > 30_000 {
      return Preview(
        note:
          String(localized: "В файле изменено больше 30 000 строк. Выберите один коммит или откройте файл в редакторе.")
      )
    }
    if file.untracked {
      let bytes = try file.readLocal(git.root, limit: 4_000_000)
      try checkWorkingVersion(file, in: diff)
      if bytes.isEmpty { return Preview(note: String(localized: "Новый пустой файл")) }
      let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n")
      let body = (bytes.last == 10 ? lines.dropLast() : lines[...]).map { "+" + $0 }.joined(
        separator: "\n")
      return Preview(
        patch: "@@ -0,0 +1,\(file.added) @@\n" + body
          + (bytes.last == 10 ? "\n" : "\n\\ No newline at end of file\n"))
    }
    let data = try patchData(
      in: diff, context: context, ignore: ignore, files: [file], limit: 4_000_000)
    return try textPreview(data, for: file)
  }

  private var stalePreview: Problem {
    Problem(String(localized: "Файл изменился. Нажмите ⌘R, чтобы обновить сравнение."))
  }

  private func checkWorkingVersion(_ file: Change, in diff: Comparison) throws {
    guard file.source(in: diff) == .unstaged, let state = file.localState else { return }
    var info = stat()
    guard lstat(git.root.appendingPathComponent(file.path).path, &info) == 0,
      info.cacheKey == state
    else { throw stalePreview }
  }

  func patchData(in diff: Comparison, context: Int, ignore: Bool, files: [Change], limit: Int)
    throws -> Data
  {
    guard let source = files.first?.source(in: diff) else { return Data() }
    let paths = files.flatMap { $0.before == $0.path ? [$0.path] : [$0.before, $0.path] }
    var flags = [
      "--patch", "--src-prefix=a/", "--dst-prefix=b/",
      "--unified=\(min(max(0, context), 1_000_000))",
    ]
    if ignore { flags.append("-w") }
    // A literal path still includes descendants. For example, moving "file"
    // to "file/old" can pull an unrelated addition at "file/new" into the patch.
    if source == .staged, files.count == 1, let file = files.first,
      ["A", "D", "R"].contains(file.status)
    {
      flags.append("--diff-filter=" + file.status)
    }
    if source.usesIndex { flags += ["--raw", "--numstat", "-z", "--abbrev=64"] }
    let revs = source.revisions(from: diff.start, to: diff.end)
    let data = try git.diff(revs, flags: flags, paths: paths, limit: limit)
    guard source.usesIndex else { return data }

    // A user may stage another edit between listing files and loading a
    // patch. Read the object IDs and patch in one invocation, including
    // prefetches, so the new patch can never acquire the previous anchors.
    guard let separator = data.range(of: Data([0, 0])) else { throw stalePreview }
    let actual = try Self.parse(data[..<separator.lowerBound].fields, ignore: ignore)
    guard actual.count == files.count else { throw stalePreview }
    for file in files {
      guard let match = actual.first(where: { $0.path == file.path }),
        match.before == file.before, match.status == file.status, match.oldMode == file.oldMode,
        match.newMode == file.newMode, match.oldID == file.oldID,
        source.working || match.newID == file.newID
      else { throw stalePreview }
      try checkWorkingVersion(file, in: diff)
    }
    return data[separator.upperBound...]
  }

  func textPreview(_ data: Data, for file: Change) throws -> Preview {
    let patch = String(decoding: data, as: UTF8.self)
    if !patch.contains("\n@@ ") {
      let message: String
      if file.before != file.path {
        message = String(localized: "Файл перемещён или переименован. Содержимое не изменилось.")
      } else if file.oldMode != file.newMode && file.status == "M" {
        message = String(localized: "Режим файла в Git изменился с \(file.oldMode) на \(file.newMode).")
      } else if ["A", "D"].contains(file.status) {
        message = String(localized: "Пустой файл")
      } else {
        message = String(localized: "В тексте нет изменений. Если вы только что изменили файл, нажмите ⌘R.")
      }
      return Preview(patch: patch, note: message)
    }
    if data.lazy.filter({ $0 == 10 }).prefix(50_001).count > 50_000 {
      throw Problem(String(localized: "В сравнении больше 50 000 строк. В меню «…» уменьшите число строк вокруг изменений."))
    }
    return Preview(patch: patch)
  }
}
