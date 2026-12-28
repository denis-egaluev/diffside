import DiffsideCore
import AppKit
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let tabs = ReviewTabs.shared
    guard tabs.needsExitConfirmation else { return .terminateNow }
    Task { sender.reply(toApplicationShouldTerminate: await tabs.confirmExit()) }
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) { ReviewTabs.shared.save() }

  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.activate()
    #if UI_TEST
      Task { await runTestDriver() }
    #endif
  }
}

@main
struct Diffside: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  private let tabs = ReviewTabs.shared
  private var review: Review { tabs.active }
  private let style = ThemeMonitor.shared
  var body: some Scene {
    Window("Diffside", id: "diffside") {
      @Bindable var current = review
      ZStack {
        // Mount the split view once, underneath the outgoing welcome scene.
        if !review.showingWelcome || review.welcomeExit != nil {
          VStack(spacing: 0) {
            if tabs.items.count > 1 {
              TabStrip(tabs: tabs)
              Divider()
            }
            if review.isBlank && (tabs.items.count > 1 || !review.library.restoreTabs) {
              NewReview(m: review, tabs: tabs)
            } else {
              Workspace(m: review)
            }
          }
          .disabled(review.showingWelcome)
        } else {
          Color.clear
        }
      }
      .overlay {
        if review.showingWelcome { Welcome(m: review) }
      }
      #if TOUR_SHOTS
        .frame(minWidth: 620, minHeight: 290)
      #else
        .frame(minWidth: 910, minHeight: 540)
      #endif
      .preferredColorScheme(
        review.showingWelcome && review.welcomeExit == nil ? .dark : style.scheme
      )
      .background(WindowGuard(tabs: tabs))
      .onAppear { tabs.start() }
      .task { await tabs.watch() }
      .task(id: style.choices.following) { if style.choices.following { await style.observe() } }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        review.discussions.sync()
        tabs.checkGit(soon: true)
        Task { await style.refresh() }
      }
      .onOpenURL { url in tabs.handle(url) }
      .alert(
        review.discussions.deletion?.title ?? String(localized: "Удалить обсуждение?"),
        isPresented: Binding(
          get: { review.discussions.deletion != nil },
          set: { if !$0 { review.discussions.deletion = nil } }),
        presenting: review.discussions.deletion
      ) { request in
        Button("Удалить", role: .destructive) {
          let board = review.discussions
          Task { await board.apply(request.action, to: request.thread) }
        }
        Button("Отмена", role: .cancel) {}
      } message: { request in
        Text(request.detail)
      }
      .sheet(
        isPresented: $current.showingTourHelp
      ) { TourSheet() }
      .alert(
        "Закрыть вкладку без сохранения текста?",
        isPresented: Binding(
          get: { tabs.confirmClose != nil }, set: { if !$0 { tabs.confirmClose = nil } }),
        presenting: tabs.confirmClose
      ) { item in
        Button("Закрыть без сохранения", role: .destructive) { tabs.close(item, discard: true) }
        Button("Отмена", role: .cancel) {}
      } message: { item in
        Text("\(item.tabTitle). Сохранённые черновики и опубликованные комментарии останутся в ревью.")
      }
      .alert(
        "Diffside",
        isPresented: Binding(get: { review.alert != nil }, set: { if !$0 { review.alert = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(review.alert ?? "")
      }
    }
    .windowToolbarStyle(.unified(showsTitle: false))
    .defaultSize(width: 1360, height: 860)
    .defaultLaunchBehavior(.presented)
    .commands { ReviewCommands(tabs: tabs, style: style) }
    Settings {
      TabView {
        Tab("Основные", systemImage: "gearshape") { GeneralPane(tabs: tabs) }
        Tab("Оформление", systemImage: "paintpalette") { AppearancePane(style: style, m: review) }
        Tab("Интеграции", systemImage: "puzzlepiece.extension") { IntegrationsPane() }
      }
      .preferredColorScheme(style.scheme)
    }
    .windowToolbarStyle(.unified(showsTitle: false))
  }
}

struct ReviewCommands: Commands {
  let tabs: ReviewTabs
  private var m: Review { tabs.active }
  let style: ThemeMonitor
  @Environment(\.colorScheme) var colors
  private var themeLabel: String {
    let current = style.theme(for: colors)
    let font = current.codeFont
    let size = font.resolve(offset: CGFloat(m.prefs.size - 13)).pointSize.formatted()
    let prefix = current.approximate ? "≈ " : ""
    return prefix + current.name + " · " + font.name + " " + size
  }
  var body: some Commands {
    @Bindable var m = tabs.active
    CommandGroup(replacing: .appInfo) {
      Button("О приложении Diffside") {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        let channel = info?["DiffsideReleaseChannel"] as? String
        let label = [version, channel].compactMap { $0 }.joined(separator: " ")
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: label])
      }
    }
    CommandGroup(after: .newItem) {
      if !m.showingWelcome {
        Button("Новая вкладка") { tabs.newTab() }.keyboardShortcut("t")
        if tabs.items.count > 1 {
          Button("Закрыть вкладку") { tabs.close(m) }
          Button("Предыдущая вкладка") { tabs.step(-1) }.keyboardShortcut(
            "[", modifiers: [.command, .shift])
          Button("Следующая вкладка") { tabs.step(1) }.keyboardShortcut(
            "]", modifiers: [.command, .shift])
        }
        Divider()
      }
      Button("Открыть репозиторий…", action: m.choose).keyboardShortcut("o")
      if !m.showingWelcome {
        Button("Обновить", action: m.refresh).keyboardShortcut("r")
        Divider()
        Button("Показать в Finder", action: m.reveal).keyboardShortcut(
          "r", modifiers: [.command, .shift])
        Button("Скопировать путь", action: m.copyPath).keyboardShortcut(
          "c", modifiers: [.command, .shift])
      }
    }
    CommandGroup(after: .textEditing) {
      if !m.showingWelcome {
        Button("Найти…", action: m.find).keyboardShortcut("f").disabled(m.hasPicture)
        Button("Перейти к файлу…", action: m.searchFiles).keyboardShortcut("p")
      }
    }
    CommandGroup(after: .toolbar) {
      if !m.showingWelcome {
        Button("Показать или скрыть список файлов") {
          m.columns = m.columns == .detailOnly ? .all : .detailOnly
        }.keyboardShortcut("b")
        Divider()
        if m.hasPicture {
          Button("Выделить область с клавиатуры", action: m.startKeyboardRegion)
            .keyboardShortcut("m", modifiers: [.command, .option, .shift])
            .disabled(m.picture.pair?.new == nil)
          Button("Изображения рядом") { m.imageMode = .sideBySide }.keyboardShortcut("1")
          Button("Подсветить разницу") { m.imageMode = .difference }.keyboardShortcut("2")
          Button("Шторка") { m.imageMode = .wipe }.keyboardShortcut("3")
        } else if !m.oneSided {
          Button("Одна колонка") { m.setSplit(false) }.keyboardShortcut("1")
          Button("Две колонки") { m.setSplit(true) }.keyboardShortcut("2")
        }
        Toggle("Перенос строк", isOn: $m.prefs.wrap).keyboardShortcut("w", modifiers: .option)
        Divider()
        Button(themeLabel) {}.disabled(true)
        Button("Увеличить шрифт") { m.prefs.size = min(24, m.prefs.size + 1) }.keyboardShortcut("=")
        Button("Уменьшить шрифт") { m.prefs.size = max(10, m.prefs.size - 1) }.keyboardShortcut("-")
        Button(style.choices.syncFont ? String(localized: "Размер шрифта из Xcode") : String(localized: "Сбросить масштаб")) {
          m.prefs.size = 13
        }.keyboardShortcut("0")
      }
    }
    CommandGroup(after: .help) {
      Button("Знакомство с Diffside") {
        if m.showingWelcome {
          m.showWelcomePage(.compare)
        } else {
          m.showingTourHelp = true
        }
      }
      .disabled(m.showingTourHelp || m.welcomeExit != nil)
    }
    CommandMenu("Сравнение") {
      if !m.showingWelcome {
        Menu("Фильтры файлов") { FileFilters(m: m) }.disabled(m.repo == nil)
        Divider()
        Button("Показать или скрыть панель ревью") {
          m.discussions.visible.toggle()
        }.keyboardShortcut("r", modifiers: [.command, .option])
        Button("Следующий непрочитанный ответ", action: m.nextReply)
          .keyboardShortcut("j", modifiers: [.option, .command])
          .disabled(m.discussions.unread.isEmpty || m.discussions.hasText)
        Button("Свернуть все обсуждения") { m.discussions.foldAll(true) }
        Button("Развернуть все обсуждения") { m.discussions.foldAll(false) }
        Button("Комментарий к файлу") { m.newComment() }
          .accessibilityIdentifier("review.comment")
          .keyboardShortcut("m", modifiers: [.command, .shift])
          .disabled(m.current == nil || m.pending != nil)
        Divider()
        Button("Следующий файл") { m.advance(1) }.keyboardShortcut("]")
        Button("Предыдущий файл") { m.advance(-1) }.keyboardShortcut("[")
        Button("Поставить или снять отметку «Просмотрено»") { m.mark() }.keyboardShortcut(.return)
          .disabled(
            m.discussions.inline
              || (m.discussions.visible
                && (m.discussions.composing != nil || m.discussions.selected != nil))
          )
        Button("Отметить и открыть следующий файл") { m.mark(advance: true) }.keyboardShortcut(
          .return, modifiers: [.command, .shift])
        Divider()
        Button("Следующий блок изменений") { m.navigator.jump(1) }.keyboardShortcut("g").disabled(
          m.patch.hunks.count < 2)
        Button("Предыдущий блок изменений") { m.navigator.jump(-1) }.keyboardShortcut(
          "g", modifiers: [.command, .shift]
        ).disabled(m.patch.hunks.count < 2)
      }
    }
  }
}

struct Workspace: View {
  @Bindable var m: Review
  var body: some View {
    GeometryReader { area in
      let minimum = m.discussions.visible ? 648.0 : 360.0
      let limit = max(245, min(580, area.size.width - minimum - 1))
      let width = min(m.library.sidebarWidth, limit)
      let sidebar = m.columns != .detailOnly
      HStack(spacing: 0) {
        if sidebar {
          Sidebar(m: m).frame(width: width).background(.bar)
          Divider()
            .overlay { SidebarGrip(library: m.library, width: width, limit: limit).frame(width: 9) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ширина списка файлов")
            .accessibilityValue("\(Int(width))")
            .accessibilityAdjustableAction { direction in
              m.library.sidebarWidth = min(
                limit, max(245, width + (direction == .increment ? 20 : -20)))
              m.library.saveSidebarWidth()
            }
            .zIndex(1)
        }
        Group {
          Detail(m: m)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if m.discussions.visible {
            Divider()
            ReviewInspector(m: m, board: m.discussions).id(m.id)
              .frame(
                width: min(364, max(284, (area.size.width - (sidebar ? width + 1 : 0)) * 0.32)))
          }
        }
      }
      .frame(width: area.size.width, height: area.size.height)
    }
    .navigationTitle(m.name)
    .toolbar { ReviewToolbar(m: m) }
  }
}

private struct SidebarGrip: NSViewRepresentable {
  let library: ReviewLibrary
  let width: CGFloat
  let limit: CGFloat

  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) { view.grip = self }

  final class Handle: NSView {
    var grip: SidebarGrip?
    private var start: CGFloat?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .columnResize) }
    override func mouseDown(with event: NSEvent) {
      guard let grip else { return }
      if event.clickCount == 2 {
        grip.library.sidebarWidth = 355
        grip.library.saveSidebarWidth()
      } else {
        start = grip.width - event.locationInWindow.x
      }
    }
    override func mouseDragged(with event: NSEvent) {
      guard let grip, let start else { return }
      grip.library.sidebarWidth = min(grip.limit, max(245, start + event.locationInWindow.x))
    }
    override func mouseUp(with event: NSEvent) {
      start = nil
      grip?.library.saveSidebarWidth()
    }
  }
}

struct ReviewToolbar: ToolbarContent {
  @Bindable var m: Review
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
      if m.repo != nil {
        if m.scope == .local {
          Label("HEAD  ←  Рабочая папка", systemImage: "folder")
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 12)
        } else {
          HStack(spacing: 2) {
            RefButton(m: m, which: .base, title: m.ref(m.base))
            Image(systemName: "arrow.left").imageScale(.small).foregroundStyle(.secondary)
              .accessibilityHidden(true)
            RefButton(m: m, which: .target, title: m.ref(m.target))
          }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 5)
            .accessibilityElement(children: .contain)
        }
      }
    }
    ToolbarItem(placement: .primaryAction) {
      if m.hasPicture {
        if m.preview?.oldImage != nil && m.preview?.newImage != nil {
          ComparisonPicker(
            title: String(localized: "Режим сравнения изображений"), selection: $m.imageMode,
            modes: [
              (.sideBySide, "rectangle.split.2x1", String(localized: "Рядом"), String(localized: "Рядом  ⌘1")),
              (.difference, "square.on.square", String(localized: "Подсветка различий"), String(localized: "Подсветить различия  ⌘2")),
              (.wipe, "slider.horizontal.below.rectangle", String(localized: "Шторка"), String(localized: "Шторка  ⌘3")),
            ])
            .fixedSize()
        }
      } else if !m.oneSided {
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
    ToolbarItemGroup(placement: .primaryAction) {
      ReviewToggle(board: m.discussions)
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
        Image(systemName: "ellipsis.circle")
      }
      .menuIndicator(.hidden)
      .help("Настройки сравнения и действия с файлом")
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
  @State private var hovered = false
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
      .padding(.horizontal, which == .commit ? 0 : 11)
      .frame(height: which == .commit ? nil : 28)
      .background {
        if which != .commit && (hovered || m.showBranch == which) {
          Capsule().fill(.primary.opacity(0.09))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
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

struct RefPicker: View {
  let m: Review
  let which: RefKind
  @State private var query = ""
  @FocusState private var active: Bool
  private var selected: String {
    which == .base ? m.base : which == .target ? m.target : m.commit
  }
  private var items: [Ref] {
    var all = which == .commit ? m.diff?.commits ?? [] : m.repo?.info.refs ?? []
    if which == .target { all.insert(Ref(name: m.ref("HEAD") + " · HEAD", ref: "HEAD"), at: 0) }
    if which == .commit { all.insert(Ref(name: String(localized: "Все коммиты"), ref: ""), at: 0) }
    return all.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.ref.localizedCaseInsensitiveContains(query)
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      TextField(which == .commit ? String(localized: "Найти коммит") : String(localized: "Найти ветку"), text: $query)
        .textFieldStyle(.roundedBorder).padding(10).focused($active)
        .onSubmit { if let r = items.first { m.chooseRef(r.ref, for: which) } }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(items, id: \.ref) { item in
            ChoiceRow(item: item, selected: item.ref == selected, commit: which == .commit) {
              m.chooseRef(item.ref, for: which)
            }
          }
          if items.isEmpty { Text("Ничего не найдено").foregroundStyle(.secondary).padding() }
        }.padding(6)
      }
    }
    .frame(width: which == .commit ? 505 : 428, height: 380)
    .onAppear { active = true }
  }
}
private struct ChoiceRow: View {
  let item: Ref
  let selected: Bool
  let commit: Bool
  let action: () -> Void
  @State private var over = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if commit && !item.ref.isEmpty {
          Text(item.ref.prefix(8)).font(.system(.caption, design: .monospaced)).foregroundStyle(
            .secondary)
        } else {
          Image(
            systemName: item.ref.hasPrefix("refs/remotes/")
              ? "externaldrive" : "arrow.triangle.branch"
          ).foregroundStyle(.secondary)
        }
        Text(item.name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
        .background(
          over ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).onHover { over = $0 }.help(item.name)
  }
}
