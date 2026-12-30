import DiffsideReview
import DiffsideCore
import SwiftUI

struct Counts: View {
  let plus: Int
  let minus: Int
  var emphasized = false
  var viewed = false
  @Environment(\.colorSchemeContrast) private var contrast

  private var weight: Font.Weight {
    if viewed { return .regular }
    return emphasized ? .semibold : .medium
  }

  private func tint(_ color: NSColor) -> Color {
    if emphasized { return Color(nsColor: .alternateSelectedControlTextColor) }
    return viewed ? .secondary : Color(nsColor: color)
  }

  var body: some View {
    HStack(spacing: 4) {
      if plus > 0 {
        Text("+" + String(plus)).foregroundStyle(tint(.systemGreen))
      }
      if minus > 0 {
        Text("−" + String(minus)).foregroundStyle(tint(.systemRed))
      }
    }.font(.system(size: 11, weight: weight)).monospacedDigit()
      .fixedSize()
      .background {
        if emphasized {
          RoundedRectangle(cornerRadius: 4)
            .fill(Color.black.opacity(contrast == .increased ? 0.56 : 0.4))
            .padding(.horizontal, -4).padding(.vertical, -1.5)
        }
      }
  }
}

struct RepoMenu: View {
  let m: Review
  var body: some View {
    Menu {
      Button("Открыть репозиторий…", action: m.choose)
      if let repo = m.repo {
        Section("Рабочие папки") {
          ForEach(repo.info.trees, id: \.path) { tree in
            Button {
              m.open(tree.path)
            } label: {
              Label(
                tree.name, systemImage: m.path == tree.path ? "checkmark" : "arrow.triangle.branch")
            }.help(tree.path)
          }
        }
      }
      let recent = m.library.value.recent.filter { p in
        !(m.repo?.info.trees.contains { $0.path == p } ?? false)
      }
      if !recent.isEmpty {
        Section("Недавние") {
          ForEach(recent, id: \.self) { path in
            Button((path as NSString).abbreviatingWithTildeInPath) { m.open(path) }
          }
        }
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: "square.stack.3d.up.fill").font(.system(size: 14)).foregroundStyle(
          Color.blue)
        Text(m.name).lineLimit(1).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
      }.contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(
      horizontal: false, vertical: true
    )
    .help(m.path.isEmpty ? String(localized: "Открыть репозиторий") : m.path)
  }
}

private extension FileReviewFilter {
  var title: String {
    switch self {
    case .all: String(localized: "Все файлы")
    case .unreviewed: String(localized: "Непросмотренные")
    case .changed: String(localized: "Изменились после просмотра")
    case .neverReviewed: String(localized: "Без истории просмотра")
    }
  }

  var isSubset: Bool { self == .changed || self == .neverReviewed }
}

struct FileFilterCommands: View {
  let m: Review

  var body: some View {
    Picker("Показать", selection: Binding(get: { m.reviewFilter }, set: m.chooseReviewFilter)) {
      ForEach(FileReviewFilter.allCases, id: \.self) { choice in
        Text((choice.isSubset ? "　" : "") + choice.title + " · " + String(m.count(for: choice)))
          .tag(choice)
      }
    }.pickerStyle(.inline)
  }
}

// Keep all radio buttons in one native group, including the two indented choices.
struct FileFilters: NSViewRepresentable {
  let m: Review

  func makeNSView(context: Context) -> FilterGroup { FilterGroup() }

  func updateNSView(_ group: FilterGroup, context: Context) {
    group.choose = m.chooseReviewFilter
    for row in group.rows {
      let count = String(m.count(for: row.choice))
      row.button.state = m.reviewFilter == row.choice ? .on : .off
      row.button.setAccessibilityLabel(row.choice.title + ", " + count)
      row.count.stringValue = count
    }
    group.needsLayout = true
  }

  final class FilterGroup: NSView {
    let rows = FileReviewFilter.allCases.map { choice in
      (choice: choice, button: NSButton(radioButtonWithTitle: choice.title, target: nil, action: nil),
       count: NSTextField(labelWithString: ""))
    }
    var choose: ((FileReviewFilter) -> Void)?
    private let guide = NSBox()
    private let rowHeight: CGFloat = 30

    override init(frame: NSRect) {
      super.init(frame: frame)
      guide.boxType = .separator
      addSubview(guide)
      for (index, row) in rows.enumerated() {
        row.button.tag = index
        row.button.target = self
        row.button.action = #selector(selectFilter(_:))
        row.count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        row.count.textColor = .secondaryLabelColor
        row.count.setAccessibilityElement(false)
        addSubview(row.button)
        addSubview(row.count)
      }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: rowHeight * CGFloat(rows.count))
    }

    override func layout() {
      super.layout()
      var nested = NSRect.zero
      for (index, row) in rows.enumerated() {
        let line = NSRect(x: 0, y: CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
        let inset: CGFloat = row.choice.isSubset ? 24 : 0
        if row.choice.isSubset { nested = nested.isEmpty ? line : nested.union(line) }
        let size = row.count.intrinsicContentSize
        row.count.frame = NSRect(
          x: line.maxX - size.width, y: line.midY - size.height / 2, width: size.width, height: size.height)
        row.button.frame = NSRect(
          x: inset, y: line.minY, width: max(0, row.count.frame.minX - inset - 6), height: line.height)
      }
      guide.frame = NSRect(x: 8, y: nested.minY + 2, width: 1, height: nested.height - 4)
    }

    @objc private func selectFilter(_ sender: NSButton) {
      choose?(rows[sender.tag].choice)
    }
  }
}

private struct FilterMenu: View {
  let m: Review
  @State private var presented = false

  var body: some View {
    Button { presented.toggle() } label: {
      Image(
        systemName: m.hasFileFilters
          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      )
      .foregroundStyle(m.hasFileFilters ? Color.accentColor : Color.secondary)
      .frame(width: 20, height: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("sidebar.filters")
    .accessibilityLabel("Фильтры файлов")
    .accessibilityValue(m.reviewFilter.title)
    .help(m.hasFileFilters ? m.reviewFilter.title : String(localized: "Фильтры файлов"))
    .disabled(m.repo == nil || m.busy)
    .popover(isPresented: $presented, arrowEdge: .trailing) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Показать").font(.callout.weight(.medium)).foregroundStyle(.secondary)
        FileFilters(m: m)
      }
      .padding(14).frame(width: 326)
    }
  }
}

struct Sidebar: View {
  @Bindable var m: Review
  private enum Focus { case filter, files }
  @FocusState private var focus: Focus?
  private var emptyMessage: String {
    if !m.filter.isEmpty { return String(localized: "Файлы не найдены") }
    switch m.reviewFilter {
    case .changed: return String(localized: "После просмотра файлы не изменились")
    case .neverReviewed: return String(localized: "У всех файлов есть история просмотра")
    case .unreviewed: return String(localized: "Все файлы просмотрены")
    case .all: return String(localized: "Файлы не найдены")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack(spacing: 7) {
          RepoMenu(m: m).frame(maxWidth: .infinity, alignment: .leading)
          Text("\(m.fileCount)").font(.system(size: 11, weight: .medium)).foregroundStyle(
            .secondary
          )
          .monospacedDigit().help("Изменённые файлы")
          if m.diff != nil { Counts(plus: m.totals.added, minus: m.totals.removed) }
        }.frame(height: 34)
        HStack(spacing: 8) {
          HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Найти файл", text: $m.filter).id(m.id).textFieldStyle(.plain)
              .focused($focus, equals: .filter)
              .onExitCommand {
                m.filter = ""
                focus = .files
                m.focusList()
              }
              .onSubmit {
                if let i = m.visible.first {
                  m.select(i)
                  focus = .files
                  m.focusList()
                }
              }
            if !m.filter.isEmpty {
              Button {
                m.filter = ""
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              }.buttonStyle(.plain)
            } else {
              Text("⌘P").foregroundStyle(.tertiary).font(.caption)
            }
          }.font(.system(size: 12)).padding(.horizontal, 9).frame(height: 24)
            .background(.quaternary.opacity(0.7), in: Capsule())
            .overlay(
              Capsule().stroke(
                focus == .filter ? Color.accentColor : Color.clear, lineWidth: 2))
          FilterMenu(m: m).id(m.id)
          Button {
            m.prefs.tree.toggle()
            m.rebuildList()
          } label: {
            Image(systemName: m.prefs.tree ? "list.bullet.indent" : "list.bullet").foregroundStyle(
              .secondary)
          }.buttonStyle(.plain).help("Показать дерево папок или список файлов")
        }
      }.padding(.horizontal, 12).padding(.bottom, 6)
      Divider()
      FileTable(m: m)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focused($focus, equals: .files)
        .onChange(of: m.highlighted) { old, i in
          if old == nil && i != nil && m.filter.isEmpty && !m.finding { focus = .files }
        }
        .overlay {
          if m.rows.isEmpty && !m.files.isEmpty {
            VStack(spacing: 6) {
              Text(emptyMessage).foregroundStyle(.secondary).multilineTextAlignment(.center)
              if !m.filter.isEmpty {
                Button("Очистить поиск") { m.filter = "" }
              } else if m.count(for: .unreviewed) > 0 {
                Button("Показать непросмотренные · \(m.count(for: .unreviewed))") {
                  m.chooseReviewFilter(.unreviewed)
                }
              } else {
                Button("Показать все файлы", action: m.resetFileFilters)
              }
            }
          }
        }
      Divider()
      HStack(spacing: 8) {
        if m.allReviewed {
          Label {
            Text("Все файлы просмотрены").font(.system(size: 11, weight: .semibold))
          } icon: {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 13)).foregroundStyle(Color(nsColor: .systemGreen))
          }
          Spacer(minLength: 0)
        } else {
          Label("Просмотрено", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            .fixedSize()
          ProgressView(value: Double(m.reviewedFileCount), total: Double(max(1, m.fileCount)))
            .controlSize(.mini)
        }
        Text("\(m.reviewedFileCount) из \(m.fileCount)").monospacedDigit().foregroundStyle(
          .secondary)
      }.font(.system(size: 11)).padding(.horizontal, 12).frame(height: 34)
    }
    .task(id: m.focusFiles) {
      guard m.focusFiles else { return }
      await Task.yield()
      guard !Task.isCancelled else { return }
      focus = .filter
      m.focusFiles = false
    }
  }
}

// Fixed row heights and reusable cells avoid measuring every label on each selection.
private struct FileTable: NSViewRepresentable {
  let m: Review
  func makeNSView(context: Context) -> Host { Host() }
  func updateNSView(_ host: Host, context: Context) {
    host.show(m, open: m.tabs?.items ?? [m])
  }

  final class Host: NSView {
    private var lists = [FileList]()
    func show(_ m: Review, open: [Review]) {
      let switched = lists.last?.m !== m
      lists.removeAll { list in !open.contains { $0 === list.m } }
      if switched {
        subviews.first?.removeFromSuperview()
        let list = lists.firstIndex { $0.m === m }.map { lists.remove(at: $0) } ?? FileList(m)
        lists.append(list)
        if lists.count > ReviewTabs.warmTabCount { lists.removeFirst() }
        addSubview(list.scroll)
        needsLayout = true
      }
      lists.last?.update(
        revision: m.listRevision, selection: m.highlighted, folder: m.selectedFolderRow)
    }

    override func layout() {
      super.layout()
      lists.last?.scroll.frame = bounds
      if let table = lists.last?.table, window?.initialFirstResponder !== table {
        window?.initialFirstResponder = table
      }
    }
  }

  @MainActor
  final class FileList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    let m: Review
    let scroll = NSScrollView()
    private var rows = [FileRow]()
    private var rowOfFile = [Int: Int]()
    private var lastRevision = -1
    private var updating = false
    init(_ model: Review) {
      m = model
      super.init()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      model.fileTable = table
      table.headerView = nil
      table.style = .sourceList
      table.backgroundColor = .clear
      table.usesAutomaticRowHeights = false
      table.rowHeight = 24
      table.intercellSpacing = NSSize(width: 0, height: 1)
      table.allowsMultipleSelection = false
      table.allowsEmptySelection = true
      table.setAccessibilityLabel(String(localized: "Изменённые файлы"))
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
      column.resizingMask = .autoresizingMask
      column.minWidth = 40
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.dataSource = self
      table.delegate = self
      scroll.documentView = table
    }

    func update(revision: Int, selection: Int?, folder: Int?) {
      updating = true
      defer { updating = false }
      let reload = revision != lastRevision
      if reload {
        lastRevision = revision
        rows = m.rows
        rowOfFile.removeAll(keepingCapacity: true)
        for (row, item) in rows.enumerated() {
          if let index = item.index {
            for part in m.parts(at: index) { rowOfFile[part] = row }
          }
        }
        table.reloadData()
      }
      let selected = folder ?? selection.flatMap { rowOfFile[$0] } ?? -1
      guard reload || table.selectedRow != selected else { return }
      if selected >= 0 {
        table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
        table.scrollRowToVisible(selected)
      } else {
        table.deselectAll(nil)
      }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !updating, m.isActive, lastRevision == m.listRevision,
        rows.indices.contains(table.selectedRow)
      else { return }
      m.chooseRow(rows[table.selectedRow])
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let id = column?.identifier, rows.indices.contains(row) else { return nil }
      let cell = tableView.makeView(withIdentifier: id, owner: nil) as? SidebarCell ?? SidebarCell()
      cell.identifier = id
      cell.configure(m, row: rows[row])
      return cell
    }
  }
}

// AppKit updates the background style for selection, keyboard focus and window activation.
private final class SidebarCell: NSTableCellView {
  private var host: NSHostingView<SidebarRow>?

  override var backgroundStyle: NSView.BackgroundStyle {
    didSet {
      if oldValue != backgroundStyle { host?.rootView.emphasized = backgroundStyle == .emphasized }
    }
  }

  func configure(_ m: Review, row: FileRow) {
    let view = SidebarRow(m: m, row: row, emphasized: backgroundStyle == .emphasized)
    if let host {
      host.rootView = view
    } else {
      let host = NSHostingView(rootView: view)
      host.sizingOptions = []
      host.frame = bounds
      host.autoresizingMask = [.width, .height]
      addSubview(host)
      self.host = host
    }
  }
}

private struct SidebarRow: View {
  let m: Review
  let row: FileRow
  var emphasized: Bool

  var body: some View {
    if let i = row.index, m.files.indices.contains(i) {
      let parts = m.parts(at: i)
      FileLabel(
        file: m.fileSummary(at: i), viewed: parts.allSatisfy(m.reviewed.contains),
        changed: parts.contains(where: m.changedSinceReview.contains),
        showUnreviewed: m.reviewFilter == .unreviewed, unread: parts.contains { m.hasUnreadReply(at: $0) },
        emphasized: emphasized
      )
      .padding(.leading, CGFloat(row.level) * 14 + 19)
      .frame(height: 22)
      .contextMenu {
        Button("Скопировать относительный путь") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(row.path, forType: .string)
        }
        Button("Показать в Finder") {
          let url = URL(fileURLWithPath: m.path).appendingPathComponent(row.path)
          NSWorkspace.shared.activateFileViewerSelecting([url])
        }
      }
    } else if let title = row.folder {
      let open = m.expanded(row.path)
      let progress = m.progressByFolder[row.path]
      HStack(spacing: 5) {
        Button {
          m.selectFolder(row.path)
          m.toggleSelectedFolder()
        } label: {
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            .foregroundStyle(emphasized ? Color.white : Color.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 14, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? String(localized: "Свернуть \(title)") : String(localized: "Развернуть \(title)"))
        FolderGlyph(emphasized: emphasized)
        Text(title).lineLimit(1).truncationMode(.middle).font(.system(size: 13))
          .foregroundStyle(emphasized ? Color.white : Color.primary)
        Spacer(minLength: 0)
        if !open, let progress {
          HStack(spacing: 3) {
            if progress.viewed == progress.total {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(emphasized ? Color.white : Color(nsColor: .systemGreen))
            }
            Text("\(progress.viewed)/\(progress.total)")
              .foregroundStyle(emphasized ? Color.white : Color.secondary)
          }
          .font(.system(size: 11, weight: .medium)).monospacedDigit().fixedSize()
          .padding(.horizontal, 6).padding(.vertical, 2)
          .background(
            (emphasized ? Color.white : Color.primary).opacity(emphasized ? 0.18 : 0.075),
            in: Capsule())
        }
      }
      .frame(height: 22)
      .padding(.leading, CGFloat(row.level) * 14)
      .help(row.path)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(title)
      .accessibilityValue(progress.map { String(localized: "Просмотрено \($0.viewed) из \($0.total)") } ?? "")
    }
  }
}

struct FolderGlyph: View {
  private static let tint = Color(.displayP3, red: 109 / 255, green: 215 / 255, blue: 1)
  var emphasized = false
  var body: some View {
    Image(systemName: "folder.fill").symbolRenderingMode(.monochrome)
      .foregroundStyle(emphasized ? Color.white : Self.tint)
  }
}

struct FileGlyph: View {
  let path: String
  var emphasized = false
  private var symbol: (name: String, color: Color) {
    switch (path as NSString).pathExtension.lowercased() {
    case "swift": ("swift", Color(red: 0.92, green: 0.52, blue: 0.27))
    case "md", "txt": ("doc.text", .blue)
    case "png", "jpg", "jpeg", "webp", "bmp", "heic", "gif": ("photo", .teal)
    case "json", "yml", "yaml", "plist", "resolved": ("curlybraces", .purple)
    default: ("doc", .secondary)
    }
  }
  var body: some View {
    let glyph = symbol
    Image(systemName: glyph.name).symbolRenderingMode(.monochrome)
      .foregroundStyle(emphasized ? Color.white : glyph.color)
  }
}

private struct FileLabel: View {
  let file: Change
  let viewed: Bool
  let changed: Bool
  let showUnreviewed: Bool
  let unread: Bool
  let emphasized: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let muted = viewed && !emphasized
    let reduceOpacity = muted && contrast == .standard
    let statusOpacity = reduceOpacity ? 0.4 : 1.0
    HStack(spacing: 5) {
      FileGlyph(path: file.path, emphasized: emphasized).frame(width: 16)
        .opacity(muted ? 0.5 : 1)
      let filename = (file.path as NSString).lastPathComponent
      let name = Text(filename.hasSuffix(".swift") ? String(filename.dropLast(6)) : filename)
        .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(muted ? .secondary : .primary)
        .opacity(reduceOpacity ? 0.9 : 1)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 4) {
          name.fixedSize()
          Spacer(minLength: 0)
          Counts(plus: file.added, minus: file.removed, emphasized: emphasized, viewed: viewed)
            .opacity(statusOpacity)
        }
        name
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if unread {
        Circle().fill(emphasized ? Color.white : Color.accentColor).frame(width: 7, height: 7)
          .help("Новый ответ агента")
      }
      if changed || (showUnreviewed && !viewed) {
        Image(systemName: changed ? "arrow.clockwise" : "circle")
          .font(.system(size: changed ? 11 : 9, weight: .medium))
          .foregroundStyle(emphasized ? Color.white : (changed ? Color.orange : Color.secondary))
          .help(changed ? FileReviewFilter.changed.title : FileReviewFilter.neverReviewed.title)
      }
      Group {
        if viewed {
          Image(systemName: "checkmark")
            .foregroundStyle(emphasized ? Color.white : Color.secondary)
            .opacity(statusOpacity)
        } else {
          Text(file.status).font(.system(.caption, design: .monospaced, weight: .semibold))
            .foregroundStyle(.secondary)
        }
      }.frame(width: 14)
    }.contentShape(Rectangle())
      .help("\(file.path)\n+\(file.added)  −\(file.removed)")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(file.path)
      .accessibilityValue(
        [unread ? String(localized: "Новый ответ") : nil, viewed ? String(localized: "Просмотрено") : file.status,
         viewed ? nil : (changed ? FileReviewFilter.changed.title : FileReviewFilter.neverReviewed.title),
         String(localized: "Добавлено строк — \(file.added), удалено — \(file.removed).")]
          .compactMap { $0 }.joined(separator: ". ")
      )
  }
}
