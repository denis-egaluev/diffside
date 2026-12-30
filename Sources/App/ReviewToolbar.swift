import DiffsideCore
import AppKit
import SwiftUI

struct ReviewToolbar: ToolbarContent {
  @Bindable var m: Review

  private var showsComparisonPicker: Bool {
    if m.hasPicture { return m.preview?.oldImage != nil && m.preview?.newImage != nil }
    return !m.oneSided
  }

  var body: some ToolbarContent {
    ToolbarItemGroup(placement: .navigation) {
      Button {
        m.columns = m.columns == .detailOnly ? .all : .detailOnly
      } label: {
        Image(systemName: "sidebar.left")
      }
      .accessibilityLabel(
        m.columns == .detailOnly ? String(localized: "Показать список файлов") : String(localized: "Скрыть список файлов")
      )
      .help("Показать или скрыть список файлов  ⌘B")
      if m.tabs?.items.count == 1 {
        Button {
          m.tabs?.newTab()
        } label: {
          Image(systemName: "plus")
        }
        .accessibilityIdentifier("toolbar.newTab")
        .help("Новая вкладка  ⌘T").accessibilityLabel("Новая вкладка")
      }
      Button(action: m.choose) { Image(systemName: "folder.badge.plus") }
        .help("Открыть репозиторий…  ⌘O")
    }
    ToolbarItem(placement: .principal) {
      if let repo = m.repo {
        let unborn = repo.info.head.isEmpty && m.target == "HEAD"
        HStack(spacing: 2) {
          if m.scope == .local && !m.library.includeUnstaged {
            Label(unborn ? String(localized: "Индекс") : String(localized: "HEAD ← Индекс"), systemImage: "square.stack")
              .labelStyle(.titleAndIcon).padding(.horizontal, 8)
          } else if unborn {
            Label("Рабочая папка", systemImage: "folder")
              .labelStyle(.titleAndIcon).padding(.horizontal, 8)
              .help("В репозитории пока нет коммитов")
          } else if m.scope == .local {
            Label("HEAD ← Рабочая папка", systemImage: "folder")
              .labelStyle(.titleAndIcon).padding(.horizontal, 8)
          } else {
            RefButton(m: m, which: .base, title: m.ref(m.base))
            Image(systemName: "arrow.left").imageScale(.small).foregroundStyle(.secondary)
              .accessibilityHidden(true)
            RefButton(m: m, which: .target, title: m.ref(m.target))
          }
          if !unborn {
            Divider().frame(height: 14)
            SourcePicker(m: m)
          }
        }.font(.system(size: 12.5, weight: .medium))
          .accessibilityElement(children: .contain)
      }
    }
    if showsComparisonPicker {
      if #available(macOS 26, *) {
        // The toolbar's interactive glass flashes across the whole picker on mouse down.
        // Let NSSegmentedControl handle hover and selection inside a static capsule.
        ToolbarItem(placement: .primaryAction) {
          comparisonPicker.glassEffect(.regular, in: .capsule)
        }
        .sharedBackgroundVisibility(.hidden)
      } else {
        ToolbarItem(placement: .primaryAction) { comparisonPicker }
      }
    }
    ToolbarItemGroup(placement: .primaryAction) {
      Button {
        if m.hasPicture { m.searchFiles() } else { m.find() }
      } label: {
        Image(systemName: "magnifyingglass")
      }.help(m.hasPicture ? String(localized: "Перейти к файлу…  ⌘P") : String(localized: "Найти…  ⌘F"))
      Button(action: m.refresh) {
        Image(
          systemName: m.refreshIssue == nil
            ? "arrow.clockwise" : "exclamationmark.arrow.triangle.2.circlepath")
      }.help(m.refreshHelp).accessibilityLabel("Обновить сравнение")
        .disabled(m.busy)
      Menu {
        if !m.hasPicture {
          Picker("Строки вокруг изменений", selection: Binding(get: { m.contextSize }, set: m.context)) {
            ForEach([0, 3, 10, 30, 1_000_000], id: \.self) { n in
              Text(n == 1_000_000 ? String(localized: "Весь файл") : String(localized: "Строк до и после · \(n)")).tag(n)
            }
          }.pickerStyle(.inline)
          Divider()
          Toggle("Перенос строк", isOn: $m.prefs.wrap)
          Toggle(
            "Не учитывать пробелы",
            isOn: Binding(get: { m.ignore }, set: m.setIgnoreWhitespace))
          Divider()
        }
        Button("Скопировать относительный путь", action: m.copyPath)
        Button("Показать в Finder", action: m.reveal)
        Divider()
        SettingsLink { Label("Настройки…", systemImage: "gearshape") }
      } label: {
        Image(systemName: "ellipsis")
      }
      .menuIndicator(.hidden)
      .help("Настройки сравнения и действия с файлом")
    }
    if #available(macOS 26, *) {
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }
    ToolbarItem(placement: .primaryAction) {
      ReviewToggle(board: m.discussions)
    }
  }

  @ViewBuilder
  private var comparisonPicker: some View {
    if m.hasPicture {
      ComparisonPicker(
        title: String(localized: "Режим сравнения изображений"), selection: $m.imageMode,
        modes: [
          (.sideBySide, "rectangle.split.2x1", String(localized: "Рядом"), String(localized: "Рядом  ⌘1")),
          (.difference, "square.on.square", String(localized: "Подсветка различий"), String(localized: "Подсветить различия  ⌘2")),
          (.wipe, "slider.horizontal.below.rectangle", String(localized: "Шторка"), String(localized: "Шторка  ⌘3")),
        ])
        .fixedSize()
    } else {
      ComparisonPicker(
        title: String(localized: "Режим сравнения изменений"),
        selection: Binding(get: { m.prefs.split }, set: m.setSplit),
        modes: [
          (false, "rectangle", String(localized: "Одна колонка"), String(localized: "Одна колонка  ⌘1")),
          (true, "rectangle.split.2x1", String(localized: "Две колонки"), String(localized: "Две колонки  ⌘2")),
        ])
        .fixedSize().help("Показать изменения в одной или двух колонках")
    }
  }
}

private extension Scope {
  var sourceTitle: String {
    switch self {
    case .all: String(localized: "Коммиты и локальные правки")
    case .branch: String(localized: "Только коммиты ветки")
    case .local: String(localized: "Только локальные правки")
    }
  }

  var compactSourceTitle: String {
    switch self {
    case .all: String(localized: "Все изменения")
    case .branch: String(localized: "Коммиты ветки")
    case .local: String(localized: "Локальные изменения")
    }
  }
}

@MainActor @ViewBuilder
func comparisonSources(_ m: Review) -> some View {
  if !m.commit.isEmpty {
    Button("Все коммиты") { m.chooseRef("", for: .commit) }
  } else if m.canChooseScope {
    Picker("Состав сравнения", selection: Binding(get: { m.scope }, set: m.setScope)) {
      Text(Scope.all.sourceTitle).tag(Scope.all)
      Text(Scope.branch.sourceTitle).tag(Scope.branch)
      Text(Scope.local.sourceTitle).tag(Scope.local)
    }.pickerStyle(.inline)
  }
}

private struct SourcePicker: View {
  let m: Review
  @State private var anchor = MenuAnchor.Position()
  @State private var presented = false

  var body: some View {
    if !m.commit.isEmpty {
      menu(String(localized: "Коммит \(String(m.commit.prefix(8)))"))
    } else if m.canChooseScope {
      menu(m.scope.compactSourceTitle)
    } else {
      Text(Scope.branch.compactSourceTitle).foregroundStyle(.secondary).fixedSize()
        .padding(.horizontal, 8)
        .help("Чтобы увидеть локальные изменения, выберите текущую ветку (HEAD)")
    }
  }

  private func menu(_ title: String) -> some View {
    Button {
      guard let view = anchor.view, view.window != nil else { return }
      let menu = NSHostingMenu(rootView: comparisonSources(m).labelsHidden())
      presented = true
      defer { presented = false }
      let bottom = view.isFlipped ? view.bounds.maxY + 7 : view.bounds.minY - 7
      menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: bottom), in: view)
    } label: {
      HStack(spacing: 5) {
        Text(title)
        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      .fixedSize()
      .modifier(ComparisonLabel(active: presented))
      .background { MenuAnchor(position: anchor).allowsHitTesting(false) }
    }
    .buttonStyle(.plain)
    .disabled(m.busy)
    .accessibilityIdentifier("comparison.sources")
    .accessibilityLabel("Состав сравнения")
    .accessibilityValue(m.commit.isEmpty ? m.scope.sourceTitle : title)
    .help(m.commit.isEmpty ? m.scope.sourceTitle : String(localized: "Все коммиты"))
  }
}

// Anchor NSMenu to the label in its own coordinate space, including after a toolbar resize.
private struct MenuAnchor: NSViewRepresentable {
  final class Position { weak var view: NSView? }
  let position: Position

  func makeNSView(context: Context) -> NSView { NSView() }
  func updateNSView(_ view: NSView, context: Context) { position.view = view }
}

private struct ComparisonLabel: ViewModifier {
  let active: Bool
  var compact = false
  @State private var hovered = false
  @Environment(\.isEnabled) private var enabled

  func body(content: Content) -> some View {
    if compact {
      content.contentShape(Rectangle())
    } else {
      content.padding(.horizontal, 8).frame(height: 28)
        .background {
          if enabled && (hovered || active) { Capsule().fill(.primary.opacity(0.09)) }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
  }
}

// AppKit selects the segment during the click. Only mirror external changes (shortcuts,
// restored tabs) back into the control, without reselecting it as a preview finishes.
private struct ComparisonPicker<Mode: Equatable>: NSViewRepresentable {
  let title: String
  @Binding var selection: Mode
  let modes: [(value: Mode, symbol: String, label: String, hint: String)]

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl()
    control.trackingMode = .selectOne
    control.segmentCount = modes.count
    control.target = context.coordinator
    control.action = #selector(Coordinator.choose(_:))
    control.setAccessibilityLabel(title)
    for (i, mode) in modes.enumerated() {
      if let image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: mode.label) {
        control.setImage(image, forSegment: i)
        control.setWidth(34, forSegment: i)
      } else {
        control.setLabel(mode.label, forSegment: i)
      }
      control.setToolTip(mode.hint, forSegment: i)
    }
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.picker = self
    if let index = modes.firstIndex(where: { $0.value == selection }),
      control.selectedSegment != index
    {
      control.selectedSegment = index
    }
  }

  @MainActor final class Coordinator: NSObject {
    var picker: ComparisonPicker
    init(_ picker: ComparisonPicker) { self.picker = picker }
    @objc func choose(_ control: NSSegmentedControl) {
      let i = control.selectedSegment
      guard picker.modes.indices.contains(i) else { return }
      let mode = picker.modes[i].value
      if picker.selection != mode { picker.selection = mode }
    }
  }
}

struct RefButton: View {
  let m: Review
  let which: RefKind
  let title: String
  var spokenTitle: String {
    which == .commit ? title : (which == .base ? String(localized: "Базовая ветка, \(title)") : String(localized: "Сравниваемая ветка, \(title)"))
  }
  var body: some View {
    Button {
      m.showBranch = which
    } label: {
      HStack(spacing: 5) {
        Image(systemName: which == .commit ? "clock.arrow.circlepath" : "arrow.triangle.branch")
        Text(title).lineLimit(1).truncationMode(.middle)
          .layoutPriority(which == .base ? 1 : 0)
        if which == .commit {
          Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(
            .secondary)
        }
      }
      .modifier(ComparisonLabel(active: m.showBranch == which, compact: which == .commit))
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { m.showBranch = which }
    .accessibilityIdentifier("ref." + which.rawValue)
    .accessibilityLabel(spokenTitle)
    .help(
      which == .commit
        ? String(localized: "Показать изменения одного коммита или всей ветки")
        : (which == .base ? String(localized: "Базовая ветка · \(title)") : String(localized: "Сравниваемая ветка · \(title)"))
          + ((which == .base ? m.base : m.target).hasPrefix("refs/remotes/")
            ? String(localized: " · локальная копия удалённой ветки") : "")
    )
    .popover(
      isPresented: Binding(
        get: { m.showBranch == which },
        set: { if !$0 && m.showBranch == which { m.showBranch = nil } })
    ) {
      RefPicker(m: m, which: which)
    }
  }
}
