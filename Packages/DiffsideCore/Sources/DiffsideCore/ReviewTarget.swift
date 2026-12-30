import Foundation

// The editor and MCP use the same key. Git-backed versions keep the original format.
extension Change {
  public func reviewVersion(root: String, ignore: Bool) -> String {
    var fields: [Any] = [root, path, before, status, oldID, newID, oldMode, newMode, stamp, ignore]
    if repeatsBranchEdit == true { fields.append("unstaged") }
    let data = try? JSONSerialization.data(
      withJSONObject: fields, options: [.withoutEscapingSlashes])
    return String(decoding: data ?? Data(), as: UTF8.self)
  }
}

public struct LineSpan: Sendable {
  public let first: Int
  public let last: Int
  public let old: Bool
  public let excerpt: String
  public let lastText: String
  public let rows: ClosedRange<Int>

  // In unified mode the opposite side's changed rows are interleaved.
  // Never include them or jump across context hidden by a hunk header.
  public init?(patch: Patch, old: Bool, rows: ClosedRange<Int>) {
    guard patch.rows.indices.contains(rows.lowerBound),
      patch.rows.indices.contains(rows.upperBound)
    else { return nil }
    var lower: Int?
    var previous: Int?
    var text = ""
    var ending = ""
    for i in rows {
      guard let cell = old ? patch.rows[i].first : patch.rows[i].last, cell.kind != .hunk else {
        return nil
      }
      guard let number = old ? cell.old : cell.new else {
        if i == rows.lowerBound || i == rows.upperBound { return nil }
        continue
      }
      if let previous, number != previous + 1 { return nil }
      if lower == nil { lower = number }
      if text.count < 500 {
        if previous != nil { text.append("\n") }
        text += cell.text.prefix(500 - text.count)
      }
      if i == rows.upperBound { ending = String(cell.text.prefix(500)) }
      previous = number
    }
    guard let lower, let previous else { return nil }
    self.rows = rows
    self.old = old
    first = lower
    last = previous
    excerpt = text
    lastText = ending
  }

  public init?(patch: Patch, old: Bool, first: Int, last: Int) {
    guard first > 0, first <= last else { return nil }
    var start: Int?
    for (row, cells) in patch.rows.enumerated() {
      let number = old ? cells.first?.old : cells.last?.new
      if number == first { start = row }
      if number == last, let start {
        self.init(patch: patch, old: old, rows: start...row)
        return
      }
    }
    return nil
  }
}

extension ReviewAnchor {
  public static func make(
    file: Change, diff: Comparison, version: String, span: LineSpan?, imagePoint: ImagePoint? = nil
  ) -> Self {
    let multi = span.map { $0.first != $0.last } ?? false
    return Self(
      path: file.path, before: file.before,
      side: span.map { $0.old ? .old : .new } ?? (imagePoint == nil ? .file : .new),
      line: span?.last, excerpt: span?.excerpt, start: diff.start, end: diff.end,
      working: file.working(in: diff),
      version: version, startLine: multi ? span?.first : nil,
      endExcerpt: multi ? span?.lastText : nil, imagePoint: imagePoint, layer: file.layer)
  }

  public func matchedSpan(in patch: Patch) -> LineSpan? {
    guard let line,
      let span = LineSpan(patch: patch, old: side == .old, first: startLine ?? line, last: line),
      span.excerpt == excerpt, span.lastText == (endExcerpt ?? excerpt)
    else { return nil }
    return span
  }
}

public struct ReviewTarget: Codable, Sendable {
  public let scope: DiscussionScope
  public let mode: String
  public let start: String
  public let end: String
  public let anchor: ReviewAnchor?

  public static func resolve(
    worktree: String, base: String?, target: String?, mode: String?, commit: String?,
    path: String?, side: String?, line: Int?, startLine: Int?, pixel: (x: Int, y: Int)? = nil,
    area: (width: Int, height: Int)? = nil, layer: String? = nil, includeUnstaged: Bool = true,
    capture: ((PreviewImage) -> Void)? = nil
  ) throws -> Self {
    guard pixel != nil || area == nil else { throw Problem(String(localized: "Укажите координаты левого верхнего угла области в image_x и image_y.")) }
    let repo = try Repository(path: worktree)
    guard repo.info.path == worktree else { throw Problem(String(localized: "Укажите абсолютный путь к корню рабочей папки Git.")) }
    func ref(_ name: String) throws -> String {
      if name == "HEAD" { return "HEAD" }
      let matches = repo.info.refs.filter { $0.ref == name || $0.name == name }
      guard matches.count == 1, let match = matches.first else {
        throw Problem(String(localized: "Ветка не найдена или имя неоднозначно. Укажите полное имя ссылки Git, например refs/heads/main."))
      }
      return match.ref
    }
    let from = try base.map(ref) ?? repo.info.base
    let to = try target.map(ref) ?? "HEAD"
    let source =
      mode ?? (repo.info.head.isEmpty ? "local" : to == "HEAD" && commit == nil ? "all" : "branch")
    guard ["all", "branch", "local"].contains(source),
      source == "branch" || (to == "HEAD" && commit == nil),
      !repo.info.head.isEmpty || source == "local"
    else {
      throw Problem(String(localized: "Для локальных изменений укажите target=HEAD и пропустите commit. В репозитории без коммитов используйте mode=local."))
    }
    var revision = ""
    if let commit {
      guard (7...64).contains(commit.count), commit.allSatisfy(\.isHexDigit) else {
        throw Problem(String(localized: "Укажите хеш коммита длиной от 7 до 64 шестнадцатеричных символов."))
      }
      revision = try repo.git.commit(commit)
    }
    let diff = try repo.compare(
      base: from, target: to, mode: source, commit: revision, ignore: false, includeUnstaged: includeUnstaged)
    let scope = DiscussionScope(
      worktree: worktree, branch: repo.info.branch, base: from, target: to, commit: revision)
    var anchor: ReviewAnchor?
    if let path {
      let candidates = diff.files.filter { $0.path == path }
      guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), !candidates.isEmpty
      else {
        throw Problem(String(localized: "Выберите изменённый файл и укажите путь от корня репозитория. После переименования используйте новый путь."))
      }
      let matches = candidates.filter { layer == nil || $0.layer?.rawValue == layer }
      guard matches.count == 1, let file = matches.first else {
        let choices = candidates.compactMap { $0.layer?.rawValue }.joined(separator: ", ")
        if choices.isEmpty { throw Problem("This path has no separate layers. Omit layer or choose another path.") }
        throw Problem("Choose the version of this path with layer. Available values: \(choices).")
      }
      guard file.status != "U" else {
        throw Problem(String(localized: "Сначала разрешите конфликт в Git и обновите сравнение (⌘R)."))
      }
      var span: LineSpan?
      var point: ImagePoint?
      if let pixel {
        guard line == nil, startLine == nil, side == nil || side == "new",
          Change.isImagePath(file.path),
          let data = try repo.preview(file, in: diff, context: 3, ignore: false).newImage,
          let picture = try PicturePair(before: nil, after: data).new
        else { throw Problem(String(localized: "Координаты можно задать только на новом изображении. Укажите side=new и пропустите line и start_line.")) }
        let p = ImagePoint(
          x: pixel.x, y: pixel.y, width: picture.width, height: picture.height,
          areaWidth: area?.width, areaHeight: area?.height)
        guard p.belongs(to: picture) else { throw Problem(String(localized: "Точка или область выходит за границы изображения. Координаты отсчитываются от нуля.")) }
        point = p
        capture?(picture)
      } else if let line {
        guard side == nil || side == "old" || side == "new", line > 0, (startLine ?? line) > 0,
          (startLine ?? line) <= line,
          !file.binary
        else { throw Problem(String(localized: "Для выбора строк укажите side=old или side=new. Номера начинаются с 1. Значение start_line не должно превышать line.")) }
        let preview = try repo.preview(file, in: diff, context: 3, ignore: false)
        let patch = Patch(preview.patch, split: false)
        guard
          let found = LineSpan(
            patch: patch, old: side == "old", first: startLine ?? line, last: line)
        else {
          throw Problem(
            String(localized: "Выберите строки одной версии в пределах одного блока изменений с тремя строками контекста.")
          )
        }
        span = found
      } else if startLine != nil || (side != nil && side != "file") {
        throw Problem(String(localized: "Укажите line, если заданы start_line, side=old или side=new."))
      }
      if pixel == nil, Change.isImagePath(file.path), let capture,
        let data = try? repo.preview(file, in: diff, context: 3, ignore: false),
        let pair = try? PicturePair(before: data.oldImage, after: data.newImage),
        let picture = pair.new ?? pair.old
      {
        capture(picture)
      }
      anchor = ReviewAnchor.make(
        file: file, diff: diff, version: file.reviewVersion(root: worktree, ignore: false),
        span: span, imagePoint: point)
    } else if line != nil || startLine != nil || side != nil || pixel != nil || layer != nil {
      throw Problem(String(localized: "В поле path укажите путь к изменённому файлу от корня репозитория."))
    }
    return Self(scope: scope, mode: source, start: diff.start, end: diff.end, anchor: anchor)
  }
}
