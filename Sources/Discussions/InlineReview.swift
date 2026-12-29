import DiffsideCore
import SwiftUI

struct DiscussionEditor: View {
  @Bindable var board: Discussions
  let thread: ReviewThread?
  var inline = false
  @FocusState private var writing: Bool

  private var valid: Bool { board.hasText && board.text.utf8.count <= 16_000 }
  private var title: String {
    guard let thread else { return String(localized: "Опубликовать") }
    return thread.published ? String(localized: "Ответить") : String(localized: "Сохранить")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextEditor(text: $board.text)
        .font(.body).focused($writing)
        .scrollContentBackground(.hidden)
        .padding(6).frame(height: inline ? 64 : thread == nil ? 116 : 74)
        .accessibilityIdentifier("review.editor")
        .accessibilityLabel("Текст комментария")
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
          RoundedRectangle(cornerRadius: 7).stroke(
            writing ? Color.accentColor : Color.secondary.opacity(0.35)))
      if thread == nil || board.text.utf8.count > 16_000 {
        Text(
          board.text.utf8.count > 16_000
            ? String(localized: "Размер комментария превышает 16 КБ. Сократите текст.") : String(localized: "После публикации агент сможет прочитать комментарий.")
        )
        .font(.caption).foregroundStyle(board.text.utf8.count > 16_000 ? Color.orange : .secondary)
        .lineLimit(1)
      }
      HStack(spacing: 8) {
        Button("Отмена") {
          if inline || thread == nil {
            board.reset()
          } else {
            board.text = ""
            board.editing = false
            writing = false
          }
        }
        .buttonStyle(.plain)
        Spacer(minLength: 0)
        if thread == nil {
          Button("В черновики") { Task { await board.save(asDraft: true) } }
            .help("Сохранить комментарий в черновиках. Его видите только вы.")
            .disabled(!valid)
        }
        if thread?.published == true {
          Button("В черновики") { Task { await board.parkDraft() } }
            .help("Сохранить ответ в черновиках. Его видите только вы.").disabled(!valid)
        }
        Button(title) {
          if let thread {
            let action: ReviewStore.Action = thread.published ? .reply(board.text) : .edit(board.text)
            Task { await board.apply(action, to: thread) }
          } else {
            Task { await board.save() }
          }
        }
        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
        .disabled(!valid)
        .help(title + "  ⌘↩")
      }.controlSize(.small)
    }
    .disabled(board.submitting)
    .onAppear { if inline || thread == nil || board.editing { writing = true } }
  }
}

struct ResolutionButton: View {
  let board: Discussions
  let thread: ReviewThread
  var body: some View {
    Button {
      Task { await board.apply(.resolve(!thread.resolved), to: thread) }
    } label: {
      Label(
        thread.resolved ? String(localized: "Открыть снова") : String(localized: "Отметить как решённое"),
        systemImage: thread.resolved ? "arrow.uturn.backward" : "checkmark.circle")
    }
    .controlSize(.small)
    .disabled(board.selected == thread.id && board.hasText)
  }
}

struct MessageAuthorIcon: View {
  let message: ReviewMessage
  let size: CGFloat
  var profile: ReviewerProfile? = nil

  var body: some View {
    if message.author == .reviewer, let profile {
      ReviewerAvatar(profile: profile, size: size)
    } else if message.author == .agent, let client = message.clientName.flatMap(MCPClient.init(rawValue:))
    {
      ClientIcon(client: client, size: size).help(client.rawValue)
    } else {
      Image(systemName: message.author == .agent ? "terminal.fill" : "person.crop.circle.fill")
        .font(.system(size: size * 0.78)).frame(width: size, height: size)
        .foregroundStyle(message.author == .agent ? Color.accentColor : Color.secondary)
        .accessibilityHidden(true)
    }
  }
}

struct MessageAuthor: View {
  let message: ReviewMessage
  var profile: ReviewerProfile? = nil
  var compact = false

  var body: some View {
    let name = profile?.displayName(for: message) ?? message.displayName
    HStack(spacing: compact ? 4 : 6) {
      if compact { MessageAuthorIcon(message: message, size: 16, profile: profile) }
      Text(verbatim: name).fontWeight(.semibold)
      if let client = message.clientLabel, !compact {
        Text(verbatim: "· " + client).font(.callout).foregroundStyle(.secondary)
      }
    }
    .lineLimit(1)
    .help(message.clientLabel.map { name + " · " + $0 } ?? name)
  }
}

struct RemoveDiscussion: View {
  let board: Discussions
  let thread: ReviewThread
  var message: ReviewMessage?
  var body: some View {
    Button(role: .destructive) {
      board.deletion = ReviewDeletion(thread: thread, message: message)
    } label: {
      Label(
        !thread.published
          ? String(localized: "Удалить черновик…") : message == nil ? String(localized: "Удалить обсуждение…") : String(localized: "Удалить комментарий…"),
        systemImage: "trash")
    }.disabled(board.selected == thread.id && board.hasText)
  }
}

struct DiscussionMessage: View {
  let board: Discussions
  let thread: ReviewThread
  let message: ReviewMessage
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      MessageAuthorIcon(message: message, size: 21, profile: board.reviewer)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 7) {
          MessageAuthor(message: message, profile: board.reviewer)
          Text(message.date, style: .time).font(.caption).foregroundStyle(.secondary)
            .fixedSize().help(message.date.formatted())
          Spacer(minLength: 0)
          Menu {
            if thread.messages.count > 1 {
              RemoveDiscussion(board: board, thread: thread, message: message)
              Divider()
            }
            RemoveDiscussion(board: board, thread: thread)
          } label: {
            Image(systemName: "ellipsis").frame(width: 22, height: 20).contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Действия с комментарием").help("Действия с комментарием")
        }.frame(minHeight: 21)
        Text(verbatim: message.body).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }.font(.system(size: 13))
  }
}

struct InlineItem: Identifiable, Equatable {
  let anchor: ReviewAnchor
  let thread: ReviewThread?
  let folded: Bool
  let writing: Bool
  var id: String { thread?.id ?? "new" }
}

extension Discussions {
  func inlineItems(version: String?) -> [InlineItem] {
    guard let version else { return [] }
    var items = threads.compactMap { t -> InlineItem? in
      guard t.anchor.line != nil && t.anchor.version == version else { return nil }
      return InlineItem(
        anchor: t.anchor, thread: t, folded: isCollapsed(t), writing: inline && selected == t.id)
    }
    if inline, let composing, composing.version == version {
      items.append(InlineItem(anchor: composing, thread: nil, folded: false, writing: true))
    }
    return items
  }
}

struct InlineReview: View {
  let board: Discussions
  let item: InlineItem
  let split: Bool
  let width: CGFloat
  let dark: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let thread = item.thread {
        header(thread)
        if !item.folded {
          Divider()
          VStack(alignment: .leading, spacing: 12) {
            ForEach(thread.messages) { message in
              DiscussionMessage(board: board, thread: thread, message: message)
            }
            if item.writing {
              DiscussionEditor(board: board, thread: thread, inline: true)
            } else if thread.published && !thread.resolved {
              HStack {
                Button {
                  board.show(thread, inPlace: true)
                } label: {
                  Label("Ответить", systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(.borderless)
                Spacer(minLength: 6)
                ResolutionButton(board: board, thread: thread)
              }
            } else if !thread.published {
              HStack {
                Button("Изменить черновик") { board.editDraft(thread, inPlace: true) }
                Spacer()
                Button("Опубликовать") { Task { await board.apply(.publish, to: thread) } }
              }.controlSize(.small)
                .disabled(board.selected == thread.id && board.editing)
            }
          }.padding(.horizontal, 13).padding(.vertical, 11)
        }
      } else {
        HStack(spacing: 7) {
          Image(systemName: "text.bubble").foregroundStyle(Color.accentColor)
          Text("Новый комментарий").fontWeight(.semibold)
          lineLabel
        }.padding(.horizontal, 12).padding(.top, 10)
        DiscussionEditor(board: board, thread: nil, inline: true).padding(12)
      }
    }
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    .overlay(
      RoundedRectangle(cornerRadius: 9).stroke(
        board.focusedThread == item.id ? Color.accentColor : Color(nsColor: .separatorColor),
        lineWidth: 1)
    )
    .padding(.horizontal, 14).padding(.vertical, 8)
    .frame(width: width).fixedSize(horizontal: false, vertical: true)
    .environment(\.colorScheme, dark ? .dark : .light)
  }

  var lineReference: String {
    split ? item.anchor.splitLineLabel : item.anchor.rangeLabel
  }

  private var spokenLineReference: String {
    guard split, let line = item.anchor.line else { return lineReference }
    let left = item.anchor.side == .old
    if let start = item.anchor.startLine {
      return left
        ? String(localized: "Строки \(start)–\(line) слева")
        : String(localized: "Строки \(start)–\(line) справа")
    }
    return left
      ? String(localized: "Строка \(line) слева")
      : String(localized: "Строка \(line) справа")
  }

  private var lineLabel: some View {
    Text(verbatim: lineReference)
      .accessibilityLabel(spokenLineReference)
      .font(.system(.caption, design: .monospaced).weight(.medium))
      .foregroundStyle(
        item.anchor.startLine != nil
          ? Color.primary : (item.anchor.side == .old ? Color.red : Color.green)
      )
      .lineLimit(1).layoutPriority(1)
      .padding(.horizontal, item.anchor.startLine == nil ? 0 : 6)
      .padding(.vertical, item.anchor.startLine == nil ? 0 : 2)
      .background {
        if item.anchor.startLine != nil {
          RoundedRectangle(cornerRadius: 4).fill(
            item.thread?.resolved == true
              ? Color.secondary.opacity(0.14) : Color.accentColor.opacity(0.23))
        }
      }
  }

  private func header(_ thread: ReviewThread) -> some View {
    HStack(spacing: 9) {
      Button {
        board.toggle(thread)
      } label: {
        HStack(spacing: 8) {
          Image(systemName: item.folded ? "chevron.right" : "chevron.down")
            .font(.system(size: 10, weight: .bold)).frame(width: 10)
          lineLabel
          if board.unread.contains(thread.id) {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
          }
          if thread.resolved {
            Label("Решено", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          } else if !thread.published {
            Text("Черновик").foregroundStyle(.orange)
          } else if !item.folded {
            Text("Обсуждение").fontWeight(.medium)
          }
          if item.folded, let first = thread.messages.first {
            if first.author == .agent || board.reviewer != nil {
              MessageAuthor(message: first, profile: board.reviewer, compact: true)
                .frame(maxWidth: 140, alignment: .leading)
            }
            Text(verbatim: first.body).foregroundStyle(.secondary)
              .lineLimit(1).truncationMode(.tail)
          }
          Spacer(minLength: 0)
          Label("\(thread.messages.count)", systemImage: "bubble.left")
            .foregroundStyle(.secondary).monospacedDigit()
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(item.folded ? String(localized: "Развернуть обсуждение") : String(localized: "Свернуть обсуждение"))
      if thread.resolved { ResolutionButton(board: board, thread: thread) }
    }
    .font(.system(size: 12))
    .padding(.horizontal, 12).frame(height: 32)
    .onHover { inside in
      if inside {
        board.hoveredAnchor = item.anchor
      } else if board.hoveredAnchor == item.anchor {
        board.hoveredAnchor = nil
      }
    }
    .onDisappear { if board.hoveredAnchor == item.anchor { board.hoveredAnchor = nil } }
    .contextMenu {
      Button("Свернуть все обсуждения") { board.foldAll(true) }
      Button("Развернуть все обсуждения") { board.foldAll(false) }
      Divider()
      RemoveDiscussion(board: board, thread: thread)
    }
  }
}

// The text views keep a single selectable string. The canvas reserves paragraph spacing
// below the matching line in both panes, then places these views inside those gaps.
@MainActor
final class InlineLayout {
  private struct Entry {
    var row: Int
    var x: CGFloat
    var y: CGFloat
    let host: NSHostingView<InlineReview>
  }
  private var entries = [String: Entry]()
  private var reveal: String?
  private var items = [InlineItem]()
  private(set) var gaps = [Int: CGFloat]()
  private(set) var pairedRows = Set<Int>()
  struct RangeMark {
    var writing = false
    var open = false
    var first = false
    var last = false
  }
  private(set) var highlights = [LineKey: RangeMark]()

  func update(_ next: [InlineItem]) -> Bool {
    guard items != next else { return false }
    if let editor = next.first(where: \.writing),
      !items.contains(where: { $0.id == editor.id && $0.writing && $0.anchor == editor.anchor })
    {
      reveal = editor.id
    }
    items = next
    return true
  }

  func arrange(in canvas: CodeCanvas, board: Discussions, patch: Patch, width: CGFloat, dark: Bool)
  {
    gaps.removeAll(keepingCapacity: true)
    pairedRows.removeAll(keepingCapacity: true)
    highlights.removeAll(keepingCapacity: true)
    guard !items.isEmpty else {
      for entry in entries.values { entry.host.removeFromSuperview() }
      entries.removeAll()
      return
    }
    let needed = Set(
      items.flatMap { item -> [LineKey] in
        guard let n = item.anchor.line else { return [] }
        let old = item.anchor.side == .old
        return [
          LineKey(old: old, number: item.anchor.startLine ?? n), LineKey(old: old, number: n),
        ]
      })
    var lines = [LineKey: Int]()
    for (row, cells) in patch.rows.enumerated() {
      if let n = cells.first?.old {
        let key = LineKey(old: true, number: n)
        if needed.contains(key) { lines[key] = row }
      }
      if let n = cells.last?.new {
        let key = LineKey(old: false, number: n)
        if needed.contains(key) { lines[key] = row }
      }
      if lines.count == needed.count { break }
    }
    var groups = [Int: [InlineItem]]()
    for item in items {
      let old = item.anchor.side == .old
      guard let n = item.anchor.line, let row = lines[LineKey(old: old, number: n)],
        let start = lines[LineKey(old: old, number: item.anchor.startLine ?? n)], start <= row,
        let span = LineSpan(patch: patch, old: old, rows: start...row),
        span.excerpt == item.anchor.excerpt,
        span.lastText == (item.anchor.endExcerpt ?? item.anchor.excerpt)
      else { continue }
      if item.writing || item.anchor.startLine != nil {
        for number in span.first...span.last {
          let key = LineKey(old: old, number: number)
          var mark = highlights[key] ?? RangeMark()
          mark.open = mark.open || item.thread?.resolved != true
          mark.writing = mark.writing || item.writing
          mark.first = mark.first || number == span.first
          mark.last = mark.last || number == span.last
          highlights[key] = mark
        }
      }
      groups[row, default: []].append(item)
    }

    var next = [String: Entry]()
    for (row, group) in groups {
      let split = patch.rows[row].count == 2
      let paired =
        width >= 820 && split && group.count == 2
        && group.first?.anchor.side != group.last?.anchor.side
      if paired { pairedRows.insert(row) }
      let available = paired ? floor(width / 2) : width
      let sorted = group.sorted { a, b in
        if a.anchor.side != b.anchor.side { return a.anchor.side == .old }
        return (a.thread?.messages.first?.date ?? .distantFuture)
          < (b.thread?.messages.first?.date ?? .distantFuture)
      }
      var gap: CGFloat = 0
      for item in sorted {
        let card = InlineReview(board: board, item: item, split: split, width: available, dark: dark)
        let host: NSHostingView<InlineReview>
        if let existing = entries[item.id]?.host {
          host = existing
          if host.rootView.item != item || host.rootView.width != available
            || host.rootView.dark != dark || host.rootView.split != split
          {
            host.rootView = card
          }
        } else {
          host = NSHostingView(rootView: card)
          host.sizingOptions = [.intrinsicContentSize]
        }
        if host.superview == nil { canvas.addSubview(host) }
        let h = ceil(host.intrinsicContentSize.height)
        let x = paired && item.anchor.side == .new ? available : 0
        host.setFrameSize(NSSize(width: available, height: h))
        next[item.id] = Entry(row: row, x: x, y: paired ? 0 : gap, host: host)
        gap = paired ? max(gap, h) : gap + h
      }
      gaps[row] = gap
    }
    for (id, entry) in entries where next[id] == nil { entry.host.removeFromSuperview() }
    entries = next
  }

  func place(positions: [CGFloat], x: CGFloat) {
    for entry in entries.values where positions.indices.contains(entry.row + 1) {
      let top = positions[entry.row + 1] - (gaps[entry.row] ?? 0)
      entry.host.setFrameOrigin(NSPoint(x: x + entry.x, y: top + entry.y))
    }
  }

  func scrollHorizontally(to x: CGFloat) {
    for entry in entries.values where entry.host.frame.minX != x + entry.x {
      entry.host.setFrameOrigin(NSPoint(x: x + entry.x, y: entry.host.frame.minY))
    }
  }

  func revealEditor(in canvas: CodeCanvas) {
    guard let id = reveal else { return }
    reveal = nil
    guard let entry = entries[id] else { return }
    var rect = entry.host.frame
    rect.origin.y -= 24
    rect.size.height += 24
    if rect.height > canvas.visibleRect.height {
      rect.origin.y = rect.maxY - canvas.visibleRect.height
      rect.size.height = canvas.visibleRect.height
    }
    canvas.scrollToVisible(rect)
  }

  #if UI_TEST
    func frame(_ id: String) -> NSRect? { entries[id]?.host.frame }
    func lineReference(_ id: String) -> String? { entries[id]?.host.rootView.lineReference }
  #endif
}
