import DiffsideCore
import SwiftUI

struct RevisionComparison {
  var lines: String?
  var match: ClosedRange<Int>?
  var current: DiffsideCore.PreviewImage?
  var original: DiffsideCore.PreviewImage?
  var note: String?

  static func code(_ anchor: ReviewAnchor, content: String) -> Self {
    var rows = content.components(separatedBy: "\n")
    if rows.last == "" { rows.removeLast() }
    let start = anchor.startLine ?? anchor.line ?? 1
    let count = max(1, (anchor.line ?? 1) - start + 1)
    let target = anchor.excerpt?.components(separatedBy: "\n") ?? []
    var match: ClosedRange<Int>?
    var ambiguous = false
    if target.count == count, let first = target.first,
      let excerpt = anchor.excerpt, excerpt.count < 500,
      !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      for i in rows.indices where rows[i] == first && i + count <= rows.count {
        guard rows[i..<(i + count)].elementsEqual(target) else { continue }
        if match != nil {
          ambiguous = true
          match = nil
          break
        }
        match = (i + 1)...(i + count)
      }
    }
    let row = match?.lowerBound ?? min(start, rows.count)
    let lo = max(0, row - 4)
    let hi = min(rows.count, row + min(count, 100) + 2)
    let text = (lo..<hi).map { "\($0 + 1)  " + String(rows[$0].prefix(500)) }.joined(
      separator: "\n")
    return Self(
      lines: text, match: match,
      note: match != nil
        ? String(localized: "Найдено одно точное совпадение")
        : ambiguous
          ? String(localized: "Фрагмент встречается несколько раз. Показан текст рядом с исходной строкой.")
          : String(localized: "Фрагмент не найден. Показан текст рядом с исходной строкой."))
  }

  static func load(
    _ anchor: ReviewAnchor, repo: Repository, diff: Comparison, file: Change?,
    snapshot: Data?
  ) -> Self {
    var result = Self()
    if anchor.imageScope != nil {
      if let snapshot, let frame = try? PicturePair(before: nil, after: snapshot).new {
        result.original = DiffsideCore.PreviewImage(
          image: frame.image, width: anchor.imagePoint?.width ?? frame.width,
          height: anchor.imagePoint?.height ?? frame.height)
      } else if let fields = try? JSONSerialization.jsonObject(with: Data(anchor.version.utf8))
        as? [Any],
        fields.count > 5, let id = fields[5] as? String, [40, 64].contains(id.count),
        id.allSatisfy(\.isHexDigit),
        let bytes = try? repo.git.run(["cat-file", "blob", id], limit: 12_000_000)
      {
        result.original = try? PicturePair(before: nil, after: bytes).new
      }
    }
    guard let file else {
      result.note = String(localized: "В текущем сравнении этого файла нет. Проверьте ветки и фильтры.")
      return result
    }
    do {
      if anchor.imageScope != nil {
        let data = try repo.preview(file, in: diff, context: 3, ignore: false)
        result.current = try PicturePair(before: data.oldImage, after: data.newImage).new
        if let old = anchor.imagePoint, let new = result.current, !old.belongs(to: new) {
          result.note = String(localized: "Размер изображения изменился. Метка видна только на исходной версии.")
        }
      } else if anchor.line != nil && !file.binary {
        let id = anchor.side == .old ? file.oldID : file.newID
        let bytes: Data
        if !id.allSatisfy({ $0 == "0" }) {
          bytes = try repo.git.run(["cat-file", "blob", id], limit: 4_000_000)
        } else if file.working(in: diff) && anchor.side == .new && file.status != "D" {
          bytes = try file.readLocal(repo.git.root, limit: 4_000_000)
        } else {
          result.note = String(localized: "Не удалось открыть эту версию файла.")
          return result
        }
        let content = String(decoding: bytes, as: UTF8.self).replacingOccurrences(
          of: "\r\n", with: "\n")
        return code(anchor, content: content)
      } else {
        let preview = try repo.preview(file, in: diff, context: 3, ignore: false)
        result.lines = preview.note ?? String(preview.patch.prefix(8000))
        result.note = String(localized: "Комментарий ко всему файлу")
      }
    } catch { result.note = error.localizedDescription }
    return result
  }
}

struct RevisionSheet: View {
  let m: Review
  let thread: ReviewThread
  @Environment(\.dismiss) private var dismiss
  @State private var comparison: RevisionComparison?
  @State private var version: String?
  private var anchor: ReviewAnchor { thread.anchor }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Сравнить версии").font(.title2.bold())
        Spacer()
        Text(anchor.label).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
      }
      Text(verbatim: thread.messages.first?.body ?? "").textSelection(.enabled).lineLimit(3)
      if let comparison {
        HStack(spacing: 12) {
          pane(
            String(localized: "На момент комментария"), picture: comparison.original, point: anchor.imagePoint,
            text: anchor.excerpt ?? (anchor.imageScope == nil ? String(localized: "Комментарий ко всему файлу") : nil))
          pane(String(localized: "Сейчас"), picture: comparison.current, point: nil, text: comparison.lines)
        }
        HStack {
          if let note = comparison.note { Text(note).font(.callout).foregroundStyle(.secondary) }
          Spacer()
          if let match = comparison.match, version == m.currentVersion,
            anchor.path == m.current?.path
          {
            Button("Перейти к строке \(match.lowerBound)") {
              m.revealMatch(match, anchor: anchor)
              dismiss()
            }
          }
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack {
        Spacer()
        Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(22).frame(width: 792, height: 490)
    .task(id: m.revision) {
      guard let repo = m.repo, let diff = m.diff else { return }
      let file = m.fileIndex(for: anchor).map { m.files[$0] }
      let snapshot = await m.discussions.snapshot(for: thread.id)
      guard !Task.isCancelled else { return }
      let source = anchor
      version = nil
      let fresh = await Task.detached(priority: .userInitiated) {
        RevisionComparison.load(source, repo: repo, diff: diff, file: file, snapshot: snapshot)
      }.value
      guard !Task.isCancelled else { return }
      comparison = fresh
      version = m.currentVersion
    }
  }

  private func pane(_ title: String, picture: DiffsideCore.PreviewImage?, point: ImagePoint?, text: String?)
    -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      if let picture {
        Image(decorative: picture.image, scale: 1).resizable().aspectRatio(contentMode: .fit)
          .overlay(alignment: .topLeading) {
            GeometryReader { rect in
              if let point, let region = picture.region(of: point, in: rect.size) {
                Rectangle().stroke(Color.orange, lineWidth: 2)
                  .frame(width: region.width, height: region.height)
                  .position(x: region.midX, y: region.midY)
              } else if let point, let pos = picture.position(of: point, in: rect.size) {
                Circle().stroke(Color.orange, lineWidth: 3).frame(width: 14, height: 14).position(
                  pos)
              }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        Text(picture.dimensions + (point.map { " · " + $0.label } ?? "")).font(.caption)
          .monospacedDigit()
      } else if let text {
        ScrollView {
          Text(verbatim: text).font(.system(.body, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
      } else {
        Text("Изображение недоступно").foregroundStyle(.secondary)
        if let point { Text(point.label + " · \(point.width) × \(point.height) px") }
        Spacer()
      }
    }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
  }
}
