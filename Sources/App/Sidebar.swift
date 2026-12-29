import DiffsideReview
import DiffsideCore
import SwiftUI

struct Counts: View {
  let plus: Int
  let minus: Int
  var emphasized = false
  @Environment(\.colorSchemeContrast) private var contrast
  var body: some View {
    HStack(spacing: 4) {
      if plus > 0 {
        Text("+" + String(plus)).foregroundStyle(
          Color(nsColor: emphasized ? .alternateSelectedControlTextColor : .systemGreen))
      }
      if minus > 0 {
        Text("−" + String(minus)).foregroundStyle(
          Color(nsColor: emphasized ? .alternateSelectedControlTextColor : .systemRed))
      }
    }.font(.system(size: 11, weight: emphasized ? .semibold : .medium)).monospacedDigit()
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
    case .unreviewed: String(localized: "Просмотренные файлы скрыты")
    case .changed: String(localized: "Изменились после просмотра")
    case .neverReviewed: String(localized: "Ещё не просмотрены")
    }
  }
}

struct FileFilters: View {
  let m: Review

  private func selected(_ filter: FileReviewFilter) -> Binding<Bool> {
    Binding(get: { m.reviewFilter == filter }, set: { m.reviewFilter = $0 ? filter : .all })
  }

  private var commitsHint: String {
    if m.repo?.info.head.isEmpty == true { return String(localized: "В репозитории пока нет коммитов") }
    if !m.canToggleCommits {
      return String(localized: "Чтобы отключить коммиты, выберите HEAD и включите локальные изменения")
    }
    return String(localized: "Изменения с момента, когда выбранная ветка разошлась с базовой")
  }
  private var localHint: String {
    if m.target != "HEAD" { return String(localized: "Чтобы увидеть локальные изменения, выберите текущую ветку (HEAD)") }
    if !m.canToggleLocal { return String(localized: "Нужен хотя бы один источник изменений") }
    if !m.commit.isEmpty { return String(localized: "Вернуться ко всем коммитам и показать локальные изменения") }
    return String(localized: "Изменения в рабочей папке, включая новые файлы и изменения в индексе")
  }
  var body: some View {
    Toggle("Коммиты ветки", isOn: Binding(get: { m.includesCommits }, set: m.setCommits))
      .disabled(!m.canToggleCommits || m.busy).help(commitsHint)
    Toggle("Локальные изменения", isOn: Binding(get: { m.includesLocal }, set: m.setLocal))
      .disabled(!m.canToggleLocal || m.busy).help(localHint)
    Divider()
    Toggle("Скрыть просмотренные", isOn: selected(.unreviewed))
    Toggle(FileReviewFilter.changed.title, isOn: selected(.changed))
    Toggle(FileReviewFilter.neverReviewed.title, isOn: selected(.neverReviewed))
    Divider()
    Button("Сбросить фильтры", action: m.resetFileFilters)
      .disabled(!m.hasFileFilters || m.busy)
  }
}

private struct FilterMenu: View {
  let m: Review

  private var summary: String {
    var filters = [String]()
    if m.hasSourceFilter {
      filters.append(m.includesCommits ? String(localized: "Только коммиты ветки") : String(localized: "Только локальные изменения"))
    }
    if m.reviewFilter != .all { filters.append(m.reviewFilter.title) }
    return filters.isEmpty ? String(localized: "Фильтры файлов") : filters.joined(separator: " · ")
  }

  var body: some View {
    Menu {
      FileFilters(m: m)
    } label: {
      Image(
        systemName: m.hasFileFilters
          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      )
      .foregroundStyle(m.hasFileFilters ? Color.accentColor : Color.secondary)
      .frame(width: 18, height: 22)
      .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("Фильтры файлов")
    .accessibilityValue(m.hasFileFilters ? summary : String(localized: "Все файлы"))
    .help(summary)
    .disabled(m.repo == nil)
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
    case .neverReviewed: return String(localized: "Вы уже просматривали все файлы")
    case .unreviewed: return String(localized: "Все файлы просмотрены и скрыты")
    case .all: return String(localized: "Файлы не найдены")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        HStack(spacing: 7) {
          RepoMenu(m: m).frame(maxWidth: .infinity, alignment: .leading)
          Text("\(m.files.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(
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
          FilterMenu(m: m)
          Button {
            m.prefs.tree.toggle()
            m.rebuildList()
          } label: {
            Image(systemName: m.prefs.tree ? "list.bullet.indent" : "list.bullet").foregroundStyle(
              .secondary)
          }.buttonStyle(.plain).help("Показать дерево папок или список файлов")
        }
        if m.reviewFilter == .changed || m.reviewFilter == .neverReviewed {
          HStack {
            Text(m.reviewFilter.title).font(.callout.weight(.medium))
            Spacer(minLength: 4)
            Button { m.reviewFilter = .all } label: {
              Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("Сбросить фильтр просмотра").help("Сбросить фильтр просмотра")
          }.padding(.top, 6)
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
              Button("Сбросить поиск и фильтры") {
                m.filter = ""
                m.resetFileFilters()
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
          ProgressView(value: Double(m.reviewed.count), total: Double(max(1, m.files.count)))
            .controlSize(.mini)
        }
        Text("\(m.reviewed.count) из \(m.files.count)").monospacedDigit().foregroundStyle(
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
          if let index = item.index { rowOfFile[index] = row }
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
      FileLabel(
        file: m.files[i], viewed: m.reviewed.contains(i),
        unread: m.discussions.unreadPaths.contains(row.path),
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
  let unread: Bool
  let emphasized: Bool
  var body: some View {
    HStack(spacing: 5) {
      FileGlyph(path: file.path, emphasized: emphasized).frame(width: 16)
      let filename = (file.path as NSString).lastPathComponent
      let name = Text(filename.hasSuffix(".swift") ? String(filename.dropLast(6)) : filename)
        .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(viewed && !emphasized ? .secondary : .primary)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 4) {
          name.fixedSize()
          Spacer(minLength: 0)
          Counts(plus: file.added, minus: file.removed, emphasized: emphasized)
        }
        name
      }.frame(maxWidth: .infinity, alignment: .leading)
      if unread {
        Circle().fill(emphasized ? Color.white : Color.accentColor).frame(width: 7, height: 7)
          .help("Новый ответ агента")
      }
      Group {
        if viewed {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(
            emphasized ? Color.white : Color.green)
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
         String(localized: "Добавлено строк — \(file.added), удалено — \(file.removed).")]
          .compactMap { $0 }.joined(separator: ". ")
      )
  }
}
