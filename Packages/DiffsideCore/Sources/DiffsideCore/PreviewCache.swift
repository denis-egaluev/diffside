import Foundation

// A comparison pins commit IDs. Files on disk can change independently of that comparison.
public struct PreviewSource: Equatable, Sendable {
  private let stamps: [String]

  public init?(_ file: Change, root: URL, working: Bool) {
    guard !file.binary, file.status != "U", file.oldMode != "160000", file.newMode != "160000"
    else { return nil }
    var values = [String]()
    if working {
      for path in file.before == file.path ? [file.path] : [file.before, file.path] {
        var info = stat()
        if lstat(root.path + "/" + path, &info) == 0 {
          values.append(info.cacheKey)
        } else if errno == ENOENT {
          values.append("missing")
        } else {
          return nil
        }
      }
    }
    stamps = values
  }
}

public struct PreparedPreview: Sendable {
  public let data: Preview
  public let layout: Patch
  public let split: Bool
  public let source: PreviewSource?

  public init(_ data: Preview, split: Bool, source: PreviewSource?) {
    self.data = data
    self.layout = Patch(data.patch, split: split)
    self.split = split
    self.source = source
  }

  public var cost: Int {
    let pictures = (data.oldImage?.count ?? 0) + (data.newImage?.count ?? 0)
    return 512 + pictures + data.patch.utf8.count * 3 + layout.rows.count * (split ? 320 : 224)
  }
}

// Each cache is scoped to one comparison, whitespace policy and context size.
// Keep only one parsed layout per file. Switching columns can reuse the raw patch.
public struct PreviewCache: Sendable {
  public static let budget = 24 * 1024 * 1024
  private var entries = [Int: PreparedPreview]()
  private var order = [Int]()
  public private(set) var cost = 0
  public var count: Int { entries.count }
  public func contains(_ index: Int) -> Bool { entries[index] != nil }

  public mutating func get(_ index: Int, source: PreviewSource?) -> PreparedPreview? {
    guard let source, let hit = entries[index], hit.source == source else { return nil }
    order.removeAll { $0 == index }
    order.append(index)
    return hit
  }

  public mutating func put(_ item: PreparedPreview, at index: Int) {
    guard item.source != nil, item.cost <= Self.budget else { return }
    if let old = entries[index] {
      order.removeAll { $0 == index }
      cost -= old.cost
    }
    entries[index] = item
    order.append(index)
    cost += item.cost
    while cost > Self.budget || order.count > 512 {
      if let old = entries.removeValue(forKey: order.removeFirst()) { cost -= old.cost }
    }
  }

  public mutating func merge(_ batch: [Int: PreparedPreview]) {
    for (index, item) in batch where entries[index] == nil {
      put(item, at: index)
    }
  }

  public init() {}
}

extension Repository {
  // Match a bounded set of paths. Passing both names keeps renames intact.
  public func preload(
    _ diff: Comparison, context: Int, ignore: Bool, split: Bool,
    indices: [Int]? = nil
  ) throws -> [Int: PreparedPreview] {
    guard context <= 30, diff.files.count > 1 else { return [:] }
    let candidates = indices ?? Array(diff.files.indices.prefix(128))
    var groups = [Comparison.Source: [Int]]()
    var remaining = 8000
    var sources = [Int: PreviewSource]()
    for index in candidates.prefix(128) {
      let file = diff.files[index]
      let lines = file.added + file.removed
      guard !file.untracked, lines <= min(remaining, 2000) else { continue }
      guard let source = PreviewSource(file, root: git.root, working: file.working(in: diff)) else {
        continue
      }
      remaining -= lines
      groups[file.source(in: diff), default: []].append(index)
      sources[index] = source
    }

    // Two versions can have the same header. Parse only within a single
    // Git comparison and keep the original budgets across all groups.
    var items = [Int: PreparedPreview]()
    var remainingBytes = 4_000_000
    var used = 0
    for group in groups.values {
      try Task.checkCancellation()
      let bytes = try patchData(
        in: diff, context: context, ignore: ignore, files: group.map { diff.files[$0] },
        limit: remainingBytes)
      remainingBytes -= bytes.count
      try collect(bytes, in: diff, indices: group, sources: sources, split: split,
                  items: &items, used: &used)
    }
    return items
  }

  private func collect(
    _ bytes: Data, in diff: Comparison, indices: [Int], sources: [Int: PreviewSource], split: Bool,
    items: inout [Int: PreparedPreview], used: inout Int
  ) throws {
    var headers = [Data: [Int]]()
    for index in indices {
      let file = diff.files[index]
      let header = Data("diff --git a/\(file.before) b/\(file.path)".utf8)
      headers[header, default: []].append(index)
    }
    // Payload lines always start with a diff marker. Match complete, unique header
    // bytes instead of splitting paths at spaces or assuming raw and -w order agree.
    let boundary = Data("\ndiff --git ".utf8)
    var start = bytes.startIndex
    var seen = Set<Int>()
    while start < bytes.endIndex {
      try Task.checkCancellation()
      let end =
        bytes.range(of: boundary, in: start..<bytes.endIndex).map { $0.lowerBound + 1 }
        ?? bytes.endIndex
      defer { start = end }
      guard let newline = bytes[start..<end].firstIndex(of: 10),
        let matches = headers[bytes[start..<newline]], matches.count == 1, let index = matches.first
      else { continue }
      guard seen.insert(index).inserted else {
        items[index] = nil
        continue
      }
      let file = diff.files[index]
      guard end - start <= 500_000,
        let data = try? textPreview(bytes[start..<end], for: file),
        sources[index] == PreviewSource(file, root: git.root, working: file.working(in: diff))
      else { continue }
      let prepared = PreparedPreview(data, split: split && !file.oneSided, source: sources[index])
      guard used + prepared.cost <= PreviewCache.budget / 3 else { continue }
      items[index] = prepared
      used += prepared.cost
    }
  }
}

// Serialize disk reads within each lane. A burst of key events can run at most
// one foreground Git command and one background prefetch at a time.
public actor PreviewReader {
  public func load(
    _ file: Change, repo: Repository, diff: Comparison, context: Int,
    ignore: Bool, split: Bool, source: PreviewSource?, cached: Preview?
  ) throws -> PreparedPreview {
    try Task.checkCancellation()
    let data = try cached ?? repo.preview(file, in: diff, context: context, ignore: ignore)
    try Task.checkCancellation()
    return PreparedPreview(data, split: split, source: source)
  }

  public func neighbors(
    _ indices: [Int], repo: Repository, diff: Comparison, context: Int,
    ignore: Bool, split: Bool
  ) throws -> [Int: PreparedPreview] {
    try Task.checkCancellation()
    return try repo.preload(diff, context: context, ignore: ignore, split: split, indices: indices)
  }

  public init() {}
}
