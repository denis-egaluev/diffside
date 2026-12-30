import CryptoKit
import Foundation

// The file identity survives an edit or a moving branch tip. The version identifies
// both sides of the actual diff, just as it does for bookmarks and comment anchors.
public struct ReviewVersion: Hashable, Codable, Sendable {
  let file: String?
  let mode: String?
  let version: String

  public init(scope: DiscussionScope, mode: String, ignore: Bool, path: String, key: String) {
    // NUL cannot occur in a Git path or ref.
    let fields = [
      scope.worktree, scope.branch, scope.base, scope.target, scope.commit, String(ignore), path,
    ]
    file = Self.digest(fields.joined(separator: "\0"))
    self.mode = mode
    version = Self.digest(key)
  }

  public static func identify(
    _ files: [Change], scope: DiscussionScope, mode: String, ignore: Bool
  ) -> (keys: [String], versions: [ReviewVersion]) {
    let keys = files.map { $0.reviewVersion(root: scope.worktree, ignore: ignore) }
    // Removing a tracked file from the index can leave a deletion and an
    // untracked replacement at the same path. They are separate review rows.
    let deleted = Set(files.lazy.filter { $0.status == "D" }.map(\.path))
    let versions = zip(files, keys).map { file, key in
      let replacement = file.untracked && deleted.contains(file.path)
      var normalized = key
      if let blob = file.localBlobID {
        var copy = file
        copy.newID = blob
        copy.stamp = ""
        if file.untracked {
          copy.status = "A"
          copy.oldID = String(repeating: "0", count: blob.count)
        }
        normalized = copy.reviewVersion(root: scope.worktree, ignore: ignore)
      }
      // Multiple versions of the same path can coexist in one comparison.
      // Reviewing the second must not evict the mark for the first.
      let source: String
      switch file.layer {
      case .commits: source = mode + ".commits"
      case .staged: source = mode + ".staged"
      case .unstaged, nil: source = mode
      }
      return ReviewVersion(
        scope: scope, mode: source, ignore: ignore,
        path: replacement ? file.path + "\0untracked" : file.path, key: normalized)
    }
    return (keys, versions)
  }

  fileprivate init(legacy key: String) {
    file = nil
    mode = nil
    version = Self.digest(key)
  }

  private static func digest(_ text: String) -> String {
    Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
  }
}

public struct ReviewMark: Codable, Equatable, Sendable {
  public let value: ReviewVersion
  let date: Date
}

public struct ReviewProgress: Sendable {
  public private(set) var reviewed = Set<Int>()
  public private(set) var changed = Set<Int>()

  public private(set) var migrations = [String: ReviewVersion]()

  public init(_ versions: [ReviewVersion], marks: [ReviewMark], keys: [String] = []) {
    // Identical diffs share checkmarks across source filters. A different diff
    // only joins the queue if it was reviewed in this source mode.
    var legacy = Set<String>()
    var latest = [String: [String: String]]()
    for mark in marks {
      let value = mark.value
      if let file = value.file, let mode = value.mode {
        latest[file, default: [:]][mode] = value.version
      } else {
        legacy.insert(value.version)
      }
    }
    for (i, current) in versions.enumerated() {
      guard let file = current.file, let mode = current.mode else { continue }
      if let saved = latest[file]?[mode] {
        if saved == current.version { reviewed.insert(i) } else { changed.insert(i) }
      } else if latest[file]?.values.contains(current.version) == true {
        reviewed.insert(i)
      } else if !legacy.isEmpty {
        // Legacy local checkmarks used the editor key before blob normalization.
        let key = keys.indices.contains(i) ? ReviewVersion(legacy: keys[i]).version : current.version
        for match in [current.version, key] where legacy.contains(match) {
          reviewed.insert(i)
          migrations[match] = current
        }
      }
    }
  }
}

public struct Preferences: Codable, Sendable {
  public var recent = [String]()
  public var bases = [String: String]()
  // Read once from older builds. These keys did not identify a comparison.
  private var seen = [String]()
  private var seenAt: [Date]?
  private var fileReviews: [ReviewMark]?
  public var marks: [ReviewMark] { fileReviews ?? [] }
  public var recentAt: [String: Date]?
  public var split = false
  public var wrap = true
  public var tree = true
  public var size = 13
  public var context = 3

  public init() {}
}

extension Preferences {
  public static let historyLifetime: TimeInterval = 90 * 86_400
  private static let historyLimit = 1500

  public mutating func cleanHistory(
    now: Date, revisited: Set<ReviewVersion> = [], migrations: [String: ReviewVersion] = [:]
  ) {
    let cutoff = now.addingTimeInterval(-Self.historyLifetime)
    var history = marks
    if !seen.isEmpty {
      let dates = seenAt ?? []
      for (i, key) in seen.enumerated() {
        let date = dates.indices.contains(i) ? dates[i] : now
        history.append(ReviewMark(value: ReviewVersion(legacy: key), date: date))
      }
      seen = []
      seenAt = nil
    }
    // A staged and an unstaged legacy key can match the same contents.
    // Keep only the newest of those marks, in its original position.
    var migrated = Set<ReviewVersion>()
    var kept = [ReviewMark]()
    for mark in history.reversed() {
      if kept.count == Self.historyLimit { break }
      if mark.value.file == nil, let match = migrations[mark.value.version] {
        if migrated.insert(match).inserted { kept.append(ReviewMark(value: match, date: now)) }
      } else if revisited.contains(mark.value) {
        kept.append(ReviewMark(value: mark.value, date: now))
      } else if mark.date > cutoff {
        kept.append(mark)
      }
    }
    fileReviews = Array(kept.reversed())
    var paths = recentAt ?? [:]
    for path in Set(recent).union(bases.keys) where paths[path] == nil { paths[path] = now }
    paths = paths.filter { $0.value > cutoff }
    recent = Array(recent.filter { paths[$0] != nil }.prefix(12))
    bases = bases.filter { paths[$0.key] != nil }
    recentAt = paths.filter { recent.contains($0.key) || bases[$0.key] != nil }
  }

  public mutating func visit(_ path: String, now: Date = Date()) {
    recent = Array(([path] + recent.filter { $0 != path }).prefix(12))
    if recentAt == nil { recentAt = [:] }
    recentAt?[path] = now
  }

  // Return true if a different file lost its mark at the history limit.
  @discardableResult
  public mutating func mark(_ value: ReviewVersion, viewed: Bool, now: Date = Date()) -> Bool {
    if fileReviews == nil { cleanHistory(now: now) }
    fileReviews?.removeAll { mark in
      let old = mark.value
      if old.file == nil { return old.version == value.version }
      return old.file == value.file && (old.mode == value.mode || (!viewed && old.version == value.version))
    }
    if viewed {
      fileReviews?.append(ReviewMark(value: value, date: now))
      if marks.count > Self.historyLimit {
        fileReviews?.removeFirst()
        return true
      }
    }
    return false
  }
}
