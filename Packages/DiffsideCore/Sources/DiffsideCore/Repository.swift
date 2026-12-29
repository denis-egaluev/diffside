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

  var needsLocalContents: Bool { status != "D" && newID.allSatisfy { $0 == "0" } }
  public var canMarkReviewed: Bool {
    !needsLocalContents || stamp.hasPrefix("sha256:")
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
  public let files: [Change]
  public let commits: [Ref]
  public let start: String
  public let end: String
  public let working: Bool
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
    previous: Comparison? = nil
  ) throws -> Comparison {
    let empty = try git.string(["hash-object", "-t", "tree", "--stdin"])
    let current = target == "HEAD"
    let unborn = current && info.head.isEmpty
    let end = unborn ? empty : try git.commit(target)
    let local = mode == "local" || unborn
    let working = local || (current && mode == "all" && commit.isEmpty)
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
    let revs = working ? [start] : [start, finish]
    let bytes = try git.diff(
      revs, flags: ["--raw", "--numstat", "-z", "--abbrev=64"] + (ignore ? ["-w"] : []))
    var changes = try Self.parse(bytes.fields, ignore: ignore)
    if working {
      var prior = [String: Change]()
      for file in previous?.files ?? [] where file.localState != nil {
        prior[file.path] = file
      }
      let other = try git.run(["ls-files", "--others", "--exclude-standard", "-z"]).fields
      for path in other where !path.hasSuffix("/") {
        let change = Change(
          path: path, before: path, status: "?", oldMode: "000000", newMode: "100644",
          oldID: "", newID: "", untracked: true)
        changes.append(change)
      }
      for i in changes.indices where changes[i].needsLocalContents {
        try Task.checkCancellation()
        changes[i].inspect(
          git.root, previous: prior[changes[i].path], objectIDLength: empty.count, read: readLocal)
      }
      changes.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    }
    return Comparison(
      files: changes, commits: commits, start: start, end: finish, working: working, count: count)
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
    while i < fields.count, fields[i].hasPrefix(":") {
      let header = try next().dropFirst().split(separator: " ").map(String.init)
      guard header.count == 5 else { throw malformed }
      let status = String(header[4].prefix(1))
      let before = try next()
      let path = (status == "R" || status == "C") ? try next() : before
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
      var f = file
      if let stat = stats[f.path] { (f.added, f.removed, f.binary) = stat }
      if ignore && f.status == "M" && !f.binary && f.added == 0 && f.removed == 0
        && f.oldMode == f.newMode
      {
        return nil
      }
      return f
    }
  }

  public func preview(_ file: Change, in diff: Comparison, context: Int, ignore: Bool) throws -> Preview {
    if Change.isImagePath(file.path),
      file.binary || (file.status == "R" && file.oldID == file.newID && !file.oldID.isEmpty)
    {
      func image(_ id: String, local: Bool) throws -> Data? {
        let maxSize = 12_000_000
        let bytes: Data
        if local {
          bytes = try file.readLocal(git.root, limit: maxSize)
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
          local: diff.working && file.status != "D" && file.newID.allSatisfy { $0 == "0" }))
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
      if bytes.isEmpty { return Preview(note: String(localized: "Новый пустой файл")) }
      let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\n")
      let body = (bytes.last == 10 ? lines.dropLast() : lines[...]).map { "+" + $0 }.joined(
        separator: "\n")
      return Preview(
        patch: "@@ -0,0 +1,\(file.added) @@\n" + body
          + (bytes.last == 10 ? "\n" : "\n\\ No newline at end of file\n"))
    }
    let paths = file.before == file.path ? [file.path] : [file.before, file.path]
    let data = try patchData(
      in: diff, context: context, ignore: ignore, paths: paths, limit: 4_000_000)
    return try textPreview(data, for: file)
  }

  func patchData(in diff: Comparison, context: Int, ignore: Bool, paths: [String], limit: Int)
    throws -> Data
  {
    var flags = [
      "--patch", "--src-prefix=a/", "--dst-prefix=b/",
      "--unified=\(min(max(0, context), 1_000_000))",
    ]
    if ignore { flags.append("-w") }
    let revs = diff.working ? [diff.start] : [diff.start, diff.end]
    return try git.diff(revs, flags: flags, paths: paths, limit: limit)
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
