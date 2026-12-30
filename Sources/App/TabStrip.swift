import DiffsideCore
import SwiftUI

extension Review {
  private var standardTitle: String {
    if isBlank { return String(localized: "Новая вкладка") }
    let folder = (rootPath as NSString).lastPathComponent
    guard let saved = savedTab else { return folder }
    let s = saved.scope
    let suffix: String
    if !s.commit.isEmpty {
      suffix = String(s.commit.prefix(8))
    } else if saved.mode == Scope.local.rawValue {
      suffix = String(localized: "\(s.branch) · Локальные изменения")
    } else if s.target != "HEAD" {
      let prefix = ["refs/heads/", "refs/remotes/"].first(where: s.target.hasPrefix) ?? ""
      suffix = String(s.target.dropFirst(prefix.count))
    } else if saved.mode == Scope.branch.rawValue {
      suffix = String(localized: "\(s.branch) · Коммиты")
    } else {
      suffix = s.branch
    }
    return folder + "  ·  " + suffix
  }

  private static func shortRef(_ ref: String) -> String {
    let prefix = ["refs/heads/", "refs/remotes/"].first(where: ref.hasPrefix) ?? ""
    return String(ref.dropFirst(prefix.count))
  }

  var tabTitle: String {
    let title = customTitle ?? standardTitle
    guard !isBlank, let tabs, let saved = savedTab else { return title }
    let peers = tabs.items.filter { ($0.customTitle ?? $0.standardTitle) == title }
    guard peers.count > 1 else { return title }
    let bases = Set(peers.compactMap { $0.savedTab?.scope.base })
    let peersAtBase = peers.filter { $0.savedTab?.scope.base == saved.scope.base }
    let roots = Set(peersAtBase.map(\.rootPath))
    var extra = [String]()
    if bases.count > 1 { extra.append(Self.shortRef(saved.scope.base)) }
    if roots.count > 1 {
      let parent = ((rootPath as NSString).deletingLastPathComponent as NSString).pathComponents
      for n in 1...max(1, parent.count) {
        let short = parent.suffix(n).joined(separator: "/")
        if !roots.contains(where: {
          $0 != rootPath
            && (($0 as NSString).deletingLastPathComponent as NSString).pathComponents.suffix(n)
              .joined(separator: "/") == short
        }) {
          extra.append(short)
          break
        }
      }
    }
    let copies = peersAtBase.filter { $0.rootPath == rootPath }
    if copies.count > 1, let index = copies.firstIndex(where: { $0 === self }) {
      extra.append("№ \(index + 1)")
    }
    return ([title] + extra).joined(separator: " · ")
  }

  var tabHelp: String {
    guard let saved = savedTab else { return tabTitle + "\n" + rootPath }
    let s = saved.scope
    let to = s.target == "HEAD" ? s.branch : Self.shortRef(s.target)
    let target = s.commit.isEmpty ? to : String(s.commit.prefix(8))
    let comparison =
      saved.mode == "local"
      ? (library.includeUnstaged ? String(localized: "HEAD ← Рабочая папка") : String(localized: "Проиндексированные изменения"))
      : Self.shortRef(s.base) + " ← " + target
    return tabTitle + "\n" + comparison + "\n" + rootPath
  }

  func rename(_ name: String) {
    let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(72))
    customTitle = value.isEmpty ? nil : value
    resume?.customTitle = customTitle
    tabs?.save()
  }

  func copyWorktreePath(to pasteboard: NSPasteboard = .general) {
    guard !rootPath.isEmpty else { return }
    pasteboard.clearContents()
    pasteboard.setString(rootPath, forType: .string)
  }
}

struct TabStrip: View {
  let tabs: ReviewTabs
  @Environment(\.colorScheme) private var colorScheme
  @State private var hovered: UUID?
  @State private var renaming: Review?
  @State private var title = ""
  var body: some View {
    HStack(spacing: 0) {
      GeometryReader { area in
        let width = max(188, area.size.width / CGFloat(tabs.items.count))
        let beforeSelection = tabs.items.prefix { $0 !== tabs.active }.last?.id
        ScrollViewReader { reader in
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
              ForEach(tabs.items) { item in
                tab(item, precedesSelection: item.id == beforeSelection)
                  .frame(width: width, height: 32).id(item.id)
              }
            }
          }
          .onAppear { reader.scrollTo(tabs.active.id) }
          .onChange(of: tabs.active.id) { _, id in reader.scrollTo(id) }
        }
      }
      Button {
        tabs.newTab()
      } label: {
        Image(systemName: "plus").frame(width: 34, height: 30).contentShape(Rectangle())
      }.accessibilityIdentifier("tabs.add")
        .accessibilityLabel("Новая вкладка").help("Новая вкладка  ⌘T")
    }
    .buttonStyle(.plain)
    .frame(height: 32)
    .background {
      Color(nsColor: .windowBackgroundColor)
      if colorScheme == .light { Color.black.opacity(0.065) }
    }
    .overlay(alignment: .top) { Divider() }
    .alert(
      "Переименовать вкладку",
      isPresented: Binding(
        get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
    ) { tab in
      TextField("Название вкладки", text: $title)
      Button("Сохранить") { tab.rename(title) }
      Button("Отмена", role: .cancel) {}
    } message: { _ in
      Text("Очистите поле, чтобы вернуть исходное название.")
    }
  }

  private func tab(_ item: Review, precedesSelection: Bool) -> some View {
    let selected = item === tabs.active
    return ZStack(alignment: .leading) {
      Button {
        tabs.activate(item)
      } label: {
        HStack(spacing: 6) {
          if !item.discussions.unread.isEmpty {
            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
          }
          Image(
            systemName: item.hasPicture
              ? "photo" : item.isBlank ? "folder" : "arrow.triangle.branch"
          )
          .foregroundStyle(.secondary)
          Text(item.tabTitle).lineLimit(1).truncationMode(.middle)
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
          if item.discussions.hasUnsentText {
            Image(systemName: "pencil").foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
      }.accessibilityIdentifier(selected ? "tabs.current" : "tabs.inactive")
        .accessibilityLabel(item.tabTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.tabHelp)
      if selected || hovered == item.id {
        Button {
          tabs.close(item)
        } label: {
          Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary).frame(width: 22, height: 24).contentShape(Rectangle())
        }
        #if WINDOW_TESTS
          .background { if selected { TabCloseMarker().allowsHitTesting(false) } }
        #endif
          .padding(.leading, 4)
          .accessibilityIdentifier(selected ? "tabs.closeSelected" : "tabs.close")
          .accessibilityLabel("Закрыть вкладку \(item.tabTitle)")
          .help("Закрыть вкладку  ⌘W")
      }
    }
    // A ShapeStyle background would extend under the unified toolbar.
    .background {
      if selected { Color.white.opacity(colorScheme == .dark ? 0.09 : 1) }
    }
    .overlay(alignment: .trailing) {
      if !selected && !precedesSelection {
        Rectangle().fill(Color(nsColor: .separatorColor))
          .frame(width: 1).padding(.vertical, 5).allowsHitTesting(false)
      }
    }
    .onHover { inside in
      if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
    }
    .contextMenu {
      if !item.rootPath.isEmpty {
        Button("Переименовать…") {
          title = item.customTitle ?? ""
          renaming = item
        }
        if item.customTitle != nil {
          Button("Вернуть исходное название") { item.rename("") }
        }
        Divider()
        Button("Скопировать путь к рабочей папке") { item.copyWorktreePath() }
        Button("Открыть папку в новой вкладке") { tabs.newTab(item.rootPath) }
      }
      Button("Закрыть вкладку") { tabs.close(item) }
    }
  }
}

struct NewReview: View {
  let m: Review
  let tabs: ReviewTabs
  private var folders: [Checkout] {
    var seen = Set<String>()
    let roots = tabs.items.flatMap { $0.repo?.info.trees ?? [] }
    let recent = m.library.value.recent.map { Checkout(path: $0, name: "") }
    return (roots + recent).filter { seen.insert($0.path).inserted }
  }
  var body: some View {
    VStack(spacing: 18) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
      Text("Новая вкладка").font(.largeTitle.bold())
      Button("Открыть репозиторий…", action: m.choose).controlSize(.large).buttonStyle(
        .borderedProminent)
      if !folders.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Рабочие папки и недавние проекты").font(.headline).foregroundStyle(.secondary).padding(
            .leading, 10)
          ScrollView {
            ForEach(folders, id: \.path) { entry in
              Button {
                m.open(entry.path)
              } label: {
                HStack(spacing: 10) {
                  FolderGlyph()
                  VStack(alignment: .leading, spacing: 3) {
                    Text(
                      (entry.path as NSString).lastPathComponent
                        + (entry.name.isEmpty ? "" : " · " + entry.name)
                    )
                    .fontWeight(.medium)
                    Text((entry.path as NSString).abbreviatingWithTildeInPath).font(.caption)
                      .foregroundStyle(.secondary)
                  }.lineLimit(1).truncationMode(.middle)
                  Spacer()
                  Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }.padding(.vertical, 6).padding(.horizontal, 10).contentShape(Rectangle())
              }.buttonStyle(.plain).help(entry.path)
            }
          }
        }.frame(width: 480, height: min(235, CGFloat(folders.count) * 54 + 30))
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .windowBackgroundColor))
  }
}
