import Foundation

// Count every changed descendant, even with reviewed files hidden.
public struct FolderProgress: Sendable {
  public private(set) var total = 0
  public var viewed = 0

  public static func parents(of path: String) -> [String] {
    path.indices.compactMap { path[$0] == "/" ? String(path[...$0]) : nil }
  }
  public static func counts(for paths: some Sequence<String>, reviewed: Set<Int>) -> [String: FolderProgress] {
    var counts = [String: FolderProgress]()
    var complete = [String: Bool]()
    for (index, path) in paths.enumerated() {
      complete[path] = (complete[path] ?? true) && reviewed.contains(index)
    }
    for (path, done) in complete {
      for parent in parents(of: path) {
        counts[parent, default: FolderProgress()].total += 1
        if done { counts[parent]?.viewed += 1 }
      }
    }
    return counts
  }
}

public enum FileReviewFilter: String, Codable, CaseIterable, Sendable {
  case all, unreviewed, changed, neverReviewed
}

public struct FileRow: Equatable, Sendable {
  public let path: String
  public let level: Int
  public let folder: String?
  public let index: Int?

  // The index always refers to the original comparison, even under filters.
  public static func build(
    paths list: [String], tree: Bool, matches: IndexSet?, reviewed: Set<Int>, changed: Set<Int>,
    reviewFilter: FileReviewFilter, folded: Set<String>
  ) -> [FileRow] {
    let indexes = list.indices.filter { index in
      switch reviewFilter {
      case .all: break
      case .unreviewed: guard !reviewed.contains(index) else { return false }
      case .changed: guard changed.contains(index) else { return false }
      case .neverReviewed: guard !reviewed.contains(index) && !changed.contains(index) else { return false }
      }
      return matches?.contains(index) ?? true
    }
    var result = [FileRow]()
    func group(_ items: [Int], _ prefix: String, _ depth: Int) {
      var groups = [String: [Int]]()
      var order = [String]()
      var plain = [Int]()
      for i in items {
        let rest = list[i].dropFirst(prefix.count)
        if tree, let slash = rest.firstIndex(of: "/") {
          let part = String(rest[...slash])
          if groups[part] == nil { order.append(part) }
          groups[part, default: []].append(i)
        } else {
          plain.append(i)
        }
      }
      for part in order {
        guard let kids = groups[part], let first = kids.first else { continue }
        var path = prefix + part
        while true {
          let rest = list[first].dropFirst(path.count)
          guard let end = rest.firstIndex(of: "/") else { break }
          let candidate = path + String(rest[...end])
          if !kids.allSatisfy({ list[$0].hasPrefix(candidate) }) { break }
          path = candidate
        }
        result.append(
          FileRow(
            path: path, level: depth, folder: String(path.dropFirst(prefix.count).dropLast()),
            index: nil))
        if !folded.contains(path) { group(kids, path, min(depth + 1, 5)) }
      }
      for i in plain {
        result.append(FileRow(path: list[i], level: depth, folder: nil, index: i))
      }
    }
    group(indexes, "", 0)
    return result
  }
}
