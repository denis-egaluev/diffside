import DiffsideReview
import DiffsideCore
import AppKit
import SwiftUI

// Share the history of file versions. View options belong to each individual comparison.
@MainActor @Observable
final class ReviewLibrary {
  let defaults: UserDefaults?
  #if UI_TEST
    // Tabs in one test share the same database, just as they do in the app.
    let database = ProcessInfo.processInfo.environment["DIFFSIDE_TEST_DB"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.temporaryDirectory.appendingPathComponent("Diffside-\(UUID())/Reviews.sqlite3")
  #endif
  @ObservationIgnored private let photos = NSMapTable<NSString, ReviewerPhoto>.strongToWeakObjects()

  func profile(for identity: GitIdentity?) -> ReviewerProfile? {
    guard let identity else { return nil }
    let key = identity.photoKey as NSString
    let photo = photos.object(forKey: key) ?? ReviewerPhoto(key: identity.photoKey, defaults: defaults)
    photos.setObject(photo, forKey: key)
    return ReviewerProfile(identity: identity, photo: photo)
  }

  static let intervals = [5, 15, 30, 60]
  var refreshSeconds: Int {
    didSet { defaults?.set(refreshSeconds, forKey: "refreshSeconds") }
  }
  var restoreTabs: Bool {
    didSet { defaults?.set(restoreTabs, forKey: "restoreTabs") }
  }
  var advanceAfterMark: Bool {
    didSet { defaults?.set(advanceAfterMark, forKey: "advanceAfterMark") }
  }
  var includeUnstaged: Bool {
    didSet { defaults?.set(includeUnstaged, forKey: "includeUnstaged") }
  }
  private static let widthKey = "fileSidebarWidth"
  var sidebarWidth: CGFloat
  func saveSidebarWidth() { defaults?.set(Double(sidebarWidth), forKey: Self.widthKey) }
  var value: Preferences {
    didSet {
      if let defaults, let bytes = try? JSONEncoder().encode(value) {
        defaults.set(String(decoding: bytes, as: UTF8.self), forKey: "settings")
      }
    }
  }

  var showingWelcome = true
  var welcomeExit: Review.WelcomeExit?
  var tourPage: TourPage?

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    let seconds = defaults?.object(forKey: "refreshSeconds") as? Int ?? 15
    refreshSeconds = seconds == 0 || Self.intervals.contains(seconds) ? seconds : 15
    restoreTabs = defaults?.object(forKey: "restoreTabs") as? Bool ?? true
    advanceAfterMark = defaults?.bool(forKey: "advanceAfterMark") ?? false
    includeUnstaged = defaults?.object(forKey: "includeUnstaged") as? Bool ?? true
    let previousFrame = defaults?.stringArray(
      forKey: "NSSplitView Subview Frames diffside, SidebarNavigationSplitView"
    )?.first?.components(separatedBy: ", ")
    let oldWidth = previousFrame.flatMap { $0.count > 2 ? Double($0[2]) : nil }
    let width = defaults?.object(forKey: Self.widthKey) as? Double ?? oldWidth ?? 355
    sidebarWidth = (245...580).contains(width) ? width : 355
    let previous = defaults?.string(forKey: "settings")
    var initial =
      previous.flatMap { try? JSONDecoder().decode(Preferences.self, from: Data($0.utf8)) }
      ?? Preferences()
    initial.cleanHistory(now: Date())
    value = initial
  }
  func persistOptions(_ options: ViewOptions) {
    var p = value
    p.split = options.split
    p.wrap = options.wrap
    p.size = options.size
    p.tree = options.tree
    p.context = options.context
    value = p
  }
}

struct ViewOptions: Codable {
  var split: Bool
  var wrap: Bool
  var tree: Bool
  var size: Int
  var context: Int

  init(_ p: Preferences) {
    split = p.split
    wrap = p.wrap
    tree = p.tree
    size = p.size
    context = p.context
  }
}

struct SavedTab: Codable {
  var scope: DiscussionScope
  var mode: String
  var ignore: Bool
  var file: String?
  var fileUntracked: Bool?
  var fileLayer: Change.Layer?
  var options: ViewOptions
  var imageMode: PictureMode
  var visited: Date
  var bookmark: ReadingPosition?
  var version: String?
  var dividerPosition: Double?
  var editorOwner: UUID?
  var customTitle: String?
  var reviewFilter: FileReviewFilter?
}

struct TabSession: Codable {
  var tabs: [SavedTab]
  var selected: Int
}

@MainActor @Observable
final class ReviewTabs {
  #if UI_TEST
    static let shared = ReviewTabs(defaults: nil)

    func resetForChecks(welcome: Bool) {
      items.forEach { $0.stop() }
      recent.removeAll()
      waitingToRestore.removeAll()
      confirmClose = nil
      library.value = Preferences()
      library.showingWelcome = welcome
      library.welcomeExit = nil
      library.tourPage = nil
      active = makeTab()
      items = [active]
    }
  #else
    static let shared = ReviewTabs(defaults: .standard)
  #endif
  private static let key = "tabSession.v1"
  private static let welcomeKey = "welcomeShown"
  static let warmTabCount = 3
  private let library: ReviewLibrary
  private(set) var items: [Review]
  private(set) var active: Review
  var confirmClose: Review?
  @ObservationIgnored private var started = false
  @ObservationIgnored private var recent = [Review]()
  @ObservationIgnored private var waitingToRestore = [UUID]()
  @ObservationIgnored private var monitor: Any?

  init(defaults: UserDefaults?) {
    let source = ReviewLibrary(defaults: defaults)
    // Older builds saved preferences and tabs without recording the welcome screen.
    if let defaults {
      source.showingWelcome = !defaults.bool(forKey: Self.welcomeKey)
        && defaults.object(forKey: "settings") == nil && defaults.object(forKey: Self.key) == nil
      if !defaults.bool(forKey: Self.welcomeKey) {
        defaults.set(true, forKey: Self.welcomeKey)
      }
    }
    library = source
    let first = Review(library: source)
    active = first
    items = [first]
    first.tabs = self
  }

  func start() {
    guard !started else { return }
    started = true
    let defaults = library.defaults
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let window = NSApp.keyWindow, window === NSApp.mainWindow,
        window.identifier?.rawValue == "diffside", window.attachedSheet == nil,
        self.active.showBranch == nil
      else { return event }
      let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if !self.active.showingWelcome, self.items.count > 1 {
        if event.keyCode == 13 && mods == .command {
          if !event.isARepeat { self.close(self.active) }
          return nil
        }
        if event.keyCode == 48 && (mods == [.control] || mods == [.control, .shift]) {
          self.step(mods.contains(.shift) ? -1 : 1)
          return nil
        }
      }
      return self.active.handleKey(event, window: window)
    }
    guard active.repo == nil && !active.busy else { return }
    if let arg = CommandLine.arguments.dropFirst().first, !arg.hasPrefix("-") {
      active.open(URL(fileURLWithPath: arg).standardizedFileURL.path)
    } else if !library.restoreTabs {
      return
    } else if let data = defaults?.data(forKey: Self.key),
      let session = try? JSONDecoder().decode(TabSession.self, from: data),
      restore(session)
    {
      return
    } else if let last = library.value.recent.first {
      active.open(last)
    }
  }

  @discardableResult
  func restore(_ session: TabSession) -> Bool {
    let now = Date()
    let candidates = session.tabs.enumerated().filter {
      now.timeIntervalSince($0.element.visited) < Preferences.historyLifetime
        && $0.element.scope.worktree.hasPrefix("/")
        && FileManager.default.fileExists(atPath: $0.element.scope.worktree)
    }
    guard let focus = candidates.first(where: { $0.offset == session.selected }) ?? candidates.first
    else { return false }
    let initial = active
    items = candidates.map { entry in
      let tab = entry.offset == focus.offset ? initial : makeTab()
      tab.discussions.inBackground = tab !== initial
      tab.resume = entry.element
      tab.discussions.owner = entry.element.editorOwner ?? UUID()
      tab.customTitle = entry.element.customTitle
      tab.visited = tab === initial ? now : entry.element.visited
      return tab
    }
    waitingToRestore = items.filter { $0 !== initial }
      .sorted { $0.visited > $1.visited }
      .prefix(Self.warmTabCount - 1).map(\.id)
    initial.open(focus.element.scope.worktree, restoring: focus.element)
    return true
  }

  func session() -> TabSession {
    let saved = items.compactMap { tab in tab.savedTab.map { (tab, $0) } }
    let index =
      saved.firstIndex { $0.0 === active } ?? saved.indices.max {
        saved[$0].1.visited < saved[$1].1.visited
      } ?? 0
    return TabSession(tabs: saved.map { $0.1 }, selected: index)
  }

  @ObservationIgnored private var exiting = false

  @ObservationIgnored private var confirmingExit = false

  var needsExitConfirmation: Bool {
    !exiting && items.contains { $0.discussions.hasText || $0.discussions.submitting }
  }

  func confirmExit() async -> Bool {
    guard !confirmingExit else { return false }
    confirmingExit = true
    defer { confirmingExit = false }
    let prompt = NSAlert()
    for tab in items {
      tab.discussions.invalidateNavigation()
      guard !tab.discussions.submitting else { return false }
      if await tab.discussions.flushDraft() { continue }
      prompt.messageText = String(localized: "Не удалось сохранить черновик")
      prompt.informativeText = String(localized: "Повторите попытку. Если черновик не удастся сохранить, скопируйте текст перед выходом.")
      prompt.runModal()
      return false
    }
    guard items.allSatisfy({ $0.discussions.canLeave }) else { return false }
    save()
    prompt.messageText = String(localized: "Выйти из Diffside?")
    prompt.informativeText =
      String(localized: "Черновики сохранены на этом Mac. Откройте то же сравнение, чтобы продолжить. Агент не видит черновики.")
    prompt.addButton(withTitle: String(localized: "Выйти"))
    prompt.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\u{1b}"
    exiting = prompt.runModal() == .alertFirstButtonReturn
    return exiting
  }

  func save() {
    guard started, let defaults = library.defaults else { return }
    active.rememberPosition()
    let state = session()
    if state.tabs.isEmpty {
      defaults.removeObject(forKey: Self.key)
    } else if let data = try? JSONEncoder().encode(state) {
      defaults.set(data, forKey: Self.key)
    }
  }

  private func makeTab() -> Review {
    let item = Review(library: library)
    item.tabs = self
    return item
  }

  func newTab(_ path: String? = nil) {
    active.discussions.afterSaving { [self] in
      let tab = appendTab()
      if let path { tab.open(path) }
    }
  }

  private func appendTab() -> Review {
    let tab = makeTab()
    items.append(tab)
    select(tab)
    return tab
  }

  func activate(_ tab: Review, then action: @escaping @MainActor () -> Void = {}) {
    guard items.contains(where: { $0 === tab }) else { return }
    if tab === active {
      active.discussions.invalidateNavigation()
      action()
      return
    }
    active.discussions.afterSaving { [self] in
      guard items.contains(where: { $0 === tab }) else { return }
      select(tab)
      action()
    }
  }

  private func select(_ tab: Review, load: Bool = true) {
    active.discussions.invalidateNavigation()
    active.suspend()
    active.discussions.inBackground = true
    recent.removeAll { $0 === tab }
    recent.append(active)
    if recent.count >= Self.warmTabCount { recent.removeFirst().releaseRenderCache() }
    active = tab
    tab.discussions.inBackground = false
    tab.visited = Date()
    if load, let saved = tab.resume, !tab.busy && tab.repo == nil {
      tab.open(saved.scope.worktree, restoring: saved)
    } else {
      tab.syncMarks()
      Task { await tab.discussions.sync() }
      checkGit(soon: true)
    }
    save()
  }

  func close(_ tab: Review, discard: Bool = false) {
    guard let index = items.firstIndex(where: { $0 === tab }), items.count > 1 else { return }
    guard !tab.discussions.submitting else { return }
    if !discard && tab.discussions.hasUnsentText {
      confirmClose = tab
      return
    }
    if discard { tab.discussions.reset() }
    if active === tab { activate(items[index + 1 < items.count ? index + 1 : index - 1]) }
    guard active !== tab else { return }
    items.remove(at: index)
    recent.removeAll { $0 === tab }
    tab.stop()
    save()
  }

  func step(_ delta: Int) {
    guard let i = items.firstIndex(where: { $0 === active }) else { return }
    activate(items[(i + items.count + delta) % items.count])
  }

  func setIncludeUnstaged(_ enabled: Bool) {
    guard library.includeUnstaged != enabled else { return }
    library.includeUnstaged = enabled
    for tab in items { tab.applyUnstagedPreference() }
  }

  func handle(_ url: URL) {
    if url.isFileURL {
      let path = url.standardizedFileURL.resolvingSymlinksInPath().path
      if active.rootPath == path { return }
      if let tab = items.first(where: { $0.rootPath == path }) {
        activate(tab)
      } else if active.isBlank {
        active.open(path)
      } else {
        newTab(path)
      }
      return
    }
    // Only acknowledge the one-time token after the editor can be left safely.
    let tab = active
    tab.discussions.afterSaving { [self] in
      Task {
        do {
          guard let request = try await tab.discussions.navigation(url) else { return }
          show(request)
        } catch { tab.alert = error.localizedDescription }
      }
    }
  }

  func show(_ request: ReviewTarget) {
    active.discussions.afterSaving { [self] in showSaved(request) }
  }

  private func showSaved(_ request: ReviewTarget) {
    active.showingTourHelp = false
    // A follow-up should focus its own comparison. An unsent editor takes precedence.
    let match = ([active] + items).first { tab in
      guard !tab.discussions.hasUnsentText, let saved = tab.savedTab else { return false }
      return saved.scope == request.scope && saved.mode == request.mode
    }
    let tab: Review
    if let match {
      tab = match
      if tab !== active { select(tab, load: false) }
    } else if active.isBlank {
      tab = active
    } else {
      tab = appendTab()
    }
    tab.discussions.reset()
    tab.open(request.scope.worktree, request: request)
  }

  func prepareNextTab() {
    guard !waitingToRestore.isEmpty, items.allSatisfy({ !$0.busy && $0.pending == nil })
    else { return }
    while !waitingToRestore.isEmpty {
      let id = waitingToRestore.removeFirst()
      guard let tab = items.first(where: { $0.id == id }), tab !== active, tab.repo == nil,
        let saved = tab.resume, tab.problem == nil
      else { continue }
      tab.open(saved.scope.worktree, restoring: saved)
      break
    }
  }

  @ObservationIgnored private var checkingGit = false
  @ObservationIgnored private var lastCheck = Date.distantPast
  @ObservationIgnored private var lastCheckedTab: UUID?

  func checkGit(soon: Bool = false) {
    guard library.defaults != nil, library.refreshSeconds > 0, !checkingGit,
      active.canRefreshInBackground
    else { return }
    let wait = soon || lastCheckedTab != active.id ? 2 : library.refreshSeconds
    guard Date().timeIntervalSince(lastCheck) >= Double(wait) else { return }
    checkingGit = true
    lastCheckedTab = active.id
    Task { [active] in
      await active.checkForChanges()
      lastCheck = Date()
      checkingGit = false
    }
  }

  func watch() async {
    var cleanup = Date.distantPast
    while !Task.isCancelled {
      let now = Date()
      if now.timeIntervalSince(cleanup) >= 86400 {
        if cleanup != .distantPast {
          library.value.cleanHistory(now: now, revisited: Set(items.flatMap { $0.viewedVersions }))
          active.syncMarks()
          save()
        }
        await active.discussions.clean(now: now)
        cleanup = now
      }
      checkGit()
      if NSApp.isActive {
        prepareNextTab()
        for tab in items { await tab.discussions.sync() }
      }
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
    }
  }
}
