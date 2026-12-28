import DiffsideCore
import AppKit
import SwiftUI

enum RefKind: String { case base, target, commit }

enum Scope: String {
  case all, branch, local
}

// Count every changed descendant, even with reviewed files hidden.
struct FolderProgress {
  var total = 0
  var viewed = 0

  static func parents(of path: String) -> [String] {
    path.indices.compactMap { path[$0] == "/" ? String(path[...$0]) : nil }
  }
  static func counts(for files: [Change], reviewed: Set<Int>) -> [String: FolderProgress] {
    var counts = [String: FolderProgress]()
    for (index, file) in files.enumerated() {
      for parent in parents(of: file.path) {
        counts[parent, default: FolderProgress()].total += 1
        if reviewed.contains(index) { counts[parent]?.viewed += 1 }
      }
    }
    return counts
  }
}

struct FileRow {
  let path: String
  let level: Int
  let folder: String?
  let index: Int?
}

@MainActor
@Observable
final class Review: Identifiable {
  static var shared: Review { ReviewTabs.shared.active }
  let id = UUID()
  let library: ReviewLibrary
  @ObservationIgnored weak var tabs: ReviewTabs?
  var prefs: ViewOptions { didSet { if isActive { library.persistOptions(prefs) } } }
  var imageMode: PictureMode = .sideBySide
  var dividerPosition: Double = 0.5
  var highlightOpacity: Double = 0.78
  var picture = PicturePresentation()
  @ObservationIgnored var retainedEditor: CodeScroll?
  var customTitle: String?
  var resume: SavedTab?
  var openingPath: String?
  var visited = Date()
  var rootPath: String { openingPath ?? repo?.info.path ?? resume?.scope.worktree ?? "" }
  var isBlank: Bool { rootPath.isEmpty && !busy && problem == nil }
  var isActive: Bool { tabs == nil || tabs?.active === self }
  var hasPicture: Bool { preview?.oldImage != nil || preview?.newImage != nil }
  var savedTab: SavedTab? {
    guard let repo, openingPath == nil else { return resume }
    let scope = DiscussionScope(
      worktree: path, branch: repo.info.branch, base: base, target: target, commit: commit)
    let file = requestedFile.flatMap { files.indices.contains($0) ? files[$0].path : nil }
    let bookmark = pending == nil ? readingPosition : nil
    return SavedTab(
      scope: scope, mode: self.scope.rawValue, ignore: ignore, file: file ?? lastFilePath,
      options: prefs, imageMode: imageMode, visited: visited, bookmark: bookmark,
      version: bookmark == nil ? nil : positionKey, dividerPosition: dividerPosition,
      editorOwner: discussions.owner, customTitle: customTitle)
  }
  var repo: Repository?
  var diff: Comparison? {
    didSet {
      indexByPath.removeAll(keepingCapacity: true)
      if let diff {
        for (index, change) in diff.files.enumerated() { indexByPath[change.path] = index }
      }
    }
  }
  var preview: DiffsideCore.Preview?
  var patch = Patch("", split: false)
  var selection: Int?
  private(set) var pending: Int?
  // A folder is a sidebar selection only. The editor still owns its last file.
  private(set) var selectedFolder: String?
  private var requestedFile: Int? { pending ?? selection }
  var highlighted: Int? { selectedFolder == nil ? requestedFile : nil }
  var selectedFolderRow: Int? {
    guard let selectedFolder else { return nil }
    return rows.firstIndex { $0.folder != nil && $0.path == selectedFolder }
  }
  enum WelcomeExit { case proceed, skip, chooseFolder }
  var showingWelcome: Bool {
    get { library.showingWelcome }
    set { library.showingWelcome = newValue }
  }
  var welcomeExit: WelcomeExit? { library.welcomeExit }
  var tourPage: TourPage? { library.tourPage }
  var showingTourHelp = false

  var needsFolder: Bool { repo == nil && !busy && problem == nil }

  func showWelcomePage(_ page: TourPage?) {
    guard showingWelcome, welcomeExit == nil else { return }
    library.tourPage = page
  }

  func advanceWelcome() {
    guard showingWelcome, welcomeExit == nil else { return }
    if let tourPage {
      if let next = tourPage.next {
        showWelcomePage(next)
      } else {
        enterWorkspace()
      }
    } else {
      showWelcomePage(.compare)
    }
  }

  func enterWorkspace() {
    leaveWelcome(needsFolder ? .chooseFolder : .proceed)
  }

  func leaveWelcome(_ exit: WelcomeExit) {
    guard showingWelcome, welcomeExit == nil else { return }
    library.welcomeExit = exit
  }

  func finishWelcome() {
    guard let exit = welcomeExit else { return }
    showingWelcome = false
    library.welcomeExit = nil
    library.tourPage = nil
    if exit == .chooseFolder { choose() }
  }

  var busy = false
  var problem: String?
  var alert: String?
  private(set) var scope = Scope.all
  var includesCommits: Bool { scope != .local }
  var includesLocal: Bool { scope != .branch && commit.isEmpty && target == "HEAD" }
  var canToggleCommits: Bool { includesLocal && repo?.info.head.isEmpty == false }
  var canToggleLocal: Bool { includesCommits && target == "HEAD" }

  // A single commit, a different branch or an unborn HEAD restricts the available sources.
  var hasSourceFilter: Bool {
    scope != .all && target == "HEAD" && commit.isEmpty && repo?.info.head.isEmpty == false
  }
  var hasFileFilters: Bool { hasSourceFilter || unseen }

  func resetFileFilters() {
    guard hasSourceFilter else { unseen = false; return }
    switchScope(.all, clearUnseen: true)
  }

  func setCommits(_ enabled: Bool) {
    guard canToggleCommits, enabled != includesCommits else { return }
    switchScope(enabled ? .all : .local)
  }
  func setLocal(_ enabled: Bool) {
    guard canToggleLocal, enabled != includesLocal else { return }
    switchScope(enabled ? .all : .branch)
  }
  var target = "HEAD"
  var base = ""
  var commit = ""
  var filter = "" {
    didSet {
      if filter != oldValue {
        foldedSearchResults.removeAll()
        rebuildList()
      }
    }
  }
  var ignore = false
  var unseen = false { didSet { if unseen != oldValue { rebuildList() } } }
  private(set) var listRevision = 0
  var rows = [FileRow]() {
    didSet {
      visible = rows.compactMap(\.index)
      listRevision += 1
    }
  }
  var reviewed = Set<Int>()
  private(set) var progressByFolder = [String: FolderProgress]()
  var columns = NavigationSplitViewVisibility.all
  var finding = false
  @ObservationIgnored weak var fileTable: NSTableView?
  func focusList() {
    guard isActive, let table = fileTable, let window = table.window else { return }
    window.makeFirstResponder(table)
  }
  var focusFiles = false
  var focusFind = 0
  var revision = 0
  var showBranch: RefKind?
  let navigator = Navigator()
  let discussions: Discussions
  var currentVersion: String? { positionKey }
  func matchesCurrentImage(_ anchor: ReviewAnchor) -> Bool {
    guard let selection, current?.path == anchor.path, keys.indices.contains(selection) else {
      return false
    }
    return matches(anchor, at: selection)
  }

  func matches(_ anchor: ReviewAnchor) -> Bool {
    guard diff != nil, let i = indexByPath[anchor.path], keys.indices.contains(i)
    else {
      return false
    }
    return matches(anchor, at: i)
  }

  private func matches(_ anchor: ReviewAnchor, at index: Int) -> Bool {
    if keys[index] == anchor.version { return true }
    let file = files[index]
    return file.binary && anchor.imageScope != nil
      && file.reviewVersion(root: path, ignore: !ignore) == anchor.version
  }

  var viewedKeys: [String] {
    reviewed.compactMap { keys.indices.contains($0) ? keys[$0] : nil }
  }
  func syncMarks() {
    guard !files.isEmpty else { return }
    let marks = Set(library.value.seen)
    let next = Set(keys.indices.filter { marks.contains(keys[$0]) })
    guard next != reviewed else { return }
    reviewed = next
    progressByFolder = FolderProgress.counts(for: files, reviewed: next)
    if unseen { rebuildList() }
  }
  func suspend() {
    rememberPosition()
    retainedEditor = navigator.canvas?.enclosingScrollView as? CodeScroll
    showBranch = nil
    prefetch?.cancel()
    preparedArea.removeAll()
  }
  func releaseRenderCache() {
    retainedEditor = nil
    picture = PicturePresentation()
    cache = PreviewCache()
  }
  func stop() {
    discussions.invalidateNavigation()
    generation += 1
    clearPreviews()
    tabs = nil
  }

  @ObservationIgnored private var keys = [String]()
  @ObservationIgnored private var indexByPath = [String: Int]()
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var positions = [String: ReadingPosition]()
  @ObservationIgnored private var lastFilePath: String?
  @ObservationIgnored private var cache = PreviewCache()
  private let reader = PreviewReader()
  private let warmer = PreviewReader()
  @ObservationIgnored private var preparedArea = Set<Int>()
  #if UI_TEST
    var cachedCount: Int { cache.count }
    var cacheCost: Int { cache.cost }
  #endif
  @ObservationIgnored private var prefetch: Task<Void, Never>?
  @ObservationIgnored private var loading: Task<Void, Never>?
  private var folded = Set<String>()
  private var foldedSearchResults = Set<String>()
  private(set) var visible = [Int]()
  var files: [Change] { diff?.files ?? [] }
  var current: Change? {
    guard let selection, files.indices.contains(selection) else { return nil }
    return files[selection]
  }
  var path: String { repo?.info.path ?? "" }
  var name: String { path.isEmpty ? "Diffside" : (path as NSString).lastPathComponent }
  var hasNext: Bool {
    guard let selection, let last = visible.last else { return false }
    return last != selection
  }
  var viewed: Bool { selection.map(reviewed.contains) ?? false }
  var allReviewed: Bool { !files.isEmpty && reviewed.count == files.count }
  var totals = (added: 0, removed: 0)

  init(library: ReviewLibrary = ReviewLibrary(defaults: nil)) {
    self.library = library
    #if UI_TEST
      discussions = Discussions(testLocation: library.database)
    #else
      discussions = Discussions()
    #endif
    self.prefs = ViewOptions(library.value)
  }

  func handleKey(_ event: NSEvent, window: NSWindow) -> NSEvent? {
    if picture.placing && event.modifierFlags.intersection([.command, .control]).isEmpty {
      if (123...126).contains(event.keyCode) {
        picture.move(
          event.keyCode, resizing: event.modifierFlags.contains(.shift),
          step: event.modifierFlags.contains(.option) ? 10 : 1)
        return nil
      }
      if [36, 76].contains(event.keyCode), let point = picture.cursor {
        newComment(at: point)
        return nil
      }
      if event.keyCode == 53 {
        picture.placing = false
        return nil
      }
      return event
    }
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
      return event
    }
    if self.showingWelcome {
      guard window.identifier?.rawValue == "diffside" else { return event }
      switch event.keyCode {
      case 53: self.leaveWelcome(.skip)
      case 36, 76:
        if !event.isARepeat { self.advanceWelcome() }
      case 123:
        if !event.isARepeat { self.showWelcomePage(self.tourPage?.previous) }
      case 124:
        if !event.isARepeat && (self.tourPage == nil || self.tourPage?.next != nil) {
          self.advanceWelcome()
        }
      default: return event
      }
      return nil
    }
    guard self.repo != nil else { return event }
    if event.keyCode == 53 {
      if picture.placing {
        picture.placing = false
        return nil
      }
      if let editor = window.firstResponder as? NSTextView, editor.isEditable,
        self.discussions.visible
      {
        return event
      }
      if self.finding {
        self.closeFind()
        return nil
      }
      if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
      if !self.filter.isEmpty {
        self.filter = ""
        return nil
      }
    }
    if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
    switch event.keyCode {
    case 36, 76:
      guard !event.modifierFlags.contains(.shift), window.identifier?.rawValue == "diffside",
        self.toggleSelectedFolder()
      else { return event }
    case 123, 124:
      guard !event.modifierFlags.contains(.shift), window.identifier?.rawValue == "diffside",
        self.navigateFolder(expand: event.keyCode == 124)
      else { return event }
    case 38: self.advance(1)
    case 40: self.advance(-1)
    case 45, 35:
      guard self.patch.hunks.count > 1 else { return event }
      self.navigator.jump(event.keyCode == 45 ? 1 : -1)
    case 9: self.mark(advance: event.modifierFlags.contains(.shift))
    case 44: self.searchFiles()
    default: return event
    }
    return nil
  }

  func choose() {
    if showingWelcome {
      leaveWelcome(.chooseFolder)
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = String(localized: "Открыть")
    panel.message = String(localized: "Выберите папку репозитория Git или worktree.")
    guard let window = NSApp.mainWindow else { return }
    panel.beginSheetModal(for: window) { response in
      if response == .OK, let url = panel.url { self.open(url.path) }
    }
  }

  private var positionKey: String? {
    guard let selection, keys.indices.contains(selection) else { return nil }
    return keys[selection]
  }
  var readingPosition: ReadingPosition? {
    positionKey.flatMap { positions[$0] }
  }
  func rememberPosition() {
    guard let key = positionKey, let scroll = navigator.canvas?.enclosingScrollView as? CodeScroll,
      let position = scroll.position(for: revision)
    else { return }
    positions[key] = position
  }

  @ObservationIgnored var requestedAnchor: ReviewAnchor?
  private var navigationContext: Int?
  var contextSize: Int { navigationContext ?? prefs.context }

  func open(
    _ location: String, refresh: Bool = false, request: ReviewTarget? = nil,
    restoring: SavedTab? = nil
  ) {
    discussions.afterSaving { [self] in
      beginOpening(location, refresh: refresh, request: request, restoring: restoring)
    }
  }

  private func beginOpening(
    _ location: String, refresh: Bool, request: ReviewTarget?, restoring: SavedTab?
  ) {
    rememberPosition()
    if let current = savedTab { resume = current }
    openingPath = location
    generation += 1
    let ticket = generation
    busy = true
    problem = nil
    Task {
      do {
        let (new, identity) = try await Task.detached(priority: .userInitiated) {
          let repository = try Repository(path: location)
          return (repository, GitIdentity.read(repository.git))
        }.value
        guard ticket == generation else { return }
        guard await discussions.flushDraft() else {
          if ticket == generation { openingPath = nil; busy = false }
          return
        }
        guard ticket == generation else { return }
        if let request, request.scope.branch != new.info.branch {
          throw Problem(String(localized: "Текущая ветка изменилась. Попросите агента снова открыть сравнение."))
        }
        openingPath = nil
        resume = nil
        let keep = refresh && new.info.path == path && new.info.branch == repo?.info.branch
        repo = new
        discussions.reviewer = library.profile(for: identity)
        if !keep {
          if isActive { NSApp.mainWindow?.makeFirstResponder(nil) }
          base = library.value.bases[path] ?? new.info.base
          scope = new.info.head.isEmpty ? .local : .all
          commit = ""
          target = "HEAD"
          closeFind()
        }
        let restore = restoring.flatMap { $0.scope.branch == new.info.branch ? $0 : nil }
        if let restore, let savedMode = Scope(rawValue: restore.mode) {
          prefs = restore.options
          imageMode = restore.imageMode
          dividerPosition = min(1, max(0, restore.dividerPosition ?? 0.5))
          base = restore.scope.base
          target = restore.scope.target
          commit = restore.scope.commit
          scope = new.info.head.isEmpty ? .local : savedMode
          ignore = restore.ignore
        }
        if !new.info.refs.contains(where: { $0.ref == base }) { base = new.info.base }
        if target != "HEAD" && !new.info.refs.contains(where: { $0.ref == target }) {
          target = "HEAD"
          commit = ""
          scope = new.info.head.isEmpty ? .local : .all
        }
        if let request, let mode = Scope(rawValue: request.mode) {
          scope = mode
          base = request.scope.base
          target = request.scope.target
          commit = request.scope.commit
          ignore = false
        }
        if isActive { library.value.visit(path) }
        compare(keep: keep, request: request, restoring: restore)
      } catch {
        guard ticket == generation else { return }
        openingPath = nil
        busy = false
        if repo == nil {
          problem = error.localizedDescription
        } else {
          alert = error.localizedDescription
        }
      }
    }
  }

  func refresh() { if !path.isEmpty { open(path, refresh: true) } }
  private(set) var refreshIssue: String?
  private(set) var checkedAt: Date?
  private var lastUpdate: String?
  @ObservationIgnored private var clearUpdate: Task<Void, Never>?

  private func reportUpdate(_ message: String) {
    lastUpdate = message
    clearUpdate?.cancel()
    clearUpdate = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(8)) } catch { return }
      self?.lastUpdate = nil
    }
  }

  var refreshStatus: String? {
    if refreshIssue != nil { return String(localized: "Не удалось обновить сравнение") }
    if library.refreshSeconds > 0 {
      if discussions.hasText || discussions.composing != nil || discussions.editing
        || discussions.inline
      {
        return String(localized: "Проверка на паузе · комментарий")
      }
      if picture.placing { return String(localized: "Проверка на паузе · выделение области") }
      if showBranch != nil { return String(localized: "Проверка на паузе · выбор ветки") }
    }
    if let lastUpdate { return lastUpdate }
    if let remote = [target, base].first(where: { $0.hasPrefix("refs/remotes/") }) {
      return String(localized: "Локальная копия \(ref(remote))")
    }
    return nil
  }
  var refreshHelp: String {
    let seconds = library.refreshSeconds
    let status =
      seconds == 0
      ? String(localized: "Только вручную")
      : (refreshIssue
        ?? (canRefreshInBackground ? String(localized: "Автоматически каждые \(seconds) с") : String(localized: "Автопроверка приостановлена")))
    let when =
      checkedAt.map {
        String(localized: "\nПоследняя проверка · \($0.formatted(date: .abbreviated, time: .standard))")
      } ?? ""
    return String(localized: "Обновить сравнение  ⌘R\n\(status)\(when)\nТолько локальные данные, без обращения к серверу")
  }
  var canRefreshInBackground: Bool {
    library.refreshSeconds > 0 && isActive && !showingWelcome && !busy && diff != nil
      && pending == nil && showBranch == nil && !picture.placing && !discussions.hasText
      && discussions.composing == nil && !discussions.inline && !discussions.editing
      && discussions.deletion == nil && !showingTourHelp
  }

  func checkForChanges() async {
    guard canRefreshInBackground, let old = repo, let previous = diff else { return }
    let ticket = generation
    let source = scope.rawValue
    let (b, t, c, w) = (base, target, commit, ignore)
    func valid() -> Bool { ticket == generation && canRefreshInBackground && !Task.isCancelled }
    do {
      let (updated, result, identity) = try await Task.detached(priority: .utility) {
        let fresh = try Repository(path: old.info.path)
        guard fresh.info.path == old.info.path, fresh.info.branch == old.info.branch,
          fresh.info.head.isEmpty == old.info.head.isEmpty,
          b == "HEAD" || fresh.info.refs.contains(where: { $0.ref == b }),
          t == "HEAD" || fresh.info.refs.contains(where: { $0.ref == t })
        else { return (fresh, nil as Comparison?, nil as GitIdentity?) }
        let next = try fresh.compare(
          base: b, target: t, mode: source, commit: c, ignore: w, previous: previous)
        return (fresh, next, GitIdentity.read(fresh.git))
      }.value
      guard valid() else { return }
      guard let result else {
        if updated.info.branch != old.info.branch {
          reportUpdate(String(localized: "Текущая ветка · \(updated.info.branch)"))
        }
        refresh()
        return
      }
      refreshIssue = nil
      checkedAt = Date()
      if identity != discussions.reviewer?.identity {
        discussions.reviewer = library.profile(for: identity)
      }
      if result == previous {
        if updated.info != old.info { repo = updated }
        return
      }

      let originalRevision = revision
      let path = current?.path ?? lastFilePath
      let retained = result.files.firstIndex { $0.path == path }
      let unchanged = retained.map { result.files[$0] == current && preview != nil } ?? false
      let stamps = await Task.detached(priority: .utility) {
        result.files.map { $0.reviewVersion(root: updated.info.path, ignore: w) }
      }.value
      var prepared: PreparedPreview?
      if !unchanged, let retained {
        let file = result.files[retained]
        let key = PreviewSource(file, root: updated.git.root, working: result.working)
        do {
          prepared = try await reader.load(
            file, repo: updated, diff: result, context: contextSize,
            ignore: w, split: prefs.split && !file.oneSided, source: key, cached: nil)
        } catch {
          prepared = PreparedPreview(
            DiffsideCore.Preview(note: error.localizedDescription), split: prefs.split && !file.oneSided,
            source: nil)
        }
      }
      guard valid(), originalRevision == revision else { return }
      let changed = Set(stamps).subtracting(keys).count
      let removed = Set(previous.files.map(\.path)).subtracting(result.files.map(\.path)).count
      reportUpdate(
        changed + removed == 0
          ? String(localized: "История Git обновлена") : String(localized: "Изменено файлов с прошлой проверки · \(changed + removed)"))
      rememberPosition()
      let position = readingPosition
      let folder = selectedFolder
      generation += 1
      prefetch?.cancel()
      cache = PreviewCache()
      repo = updated
      diff = result
      totals = result.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
      keys = stamps
      let currentKeys = Set(stamps)
      positions = positions.filter { currentKeys.contains($0.key) }
      let seen = Set(library.value.seen)
      reviewed = Set(stamps.indices.filter { seen.contains(stamps[$0]) })
      progressByFolder = FolderProgress.counts(for: result.files, reviewed: reviewed)
      rebuildList()
      if let retained, unchanged {
        selection = retained
        prepareFiles(near: retained, in: result, repo: updated)
      } else {
        selection = nil
        navigator.reset()
        if let retained, let prepared {
          if let position { positions[stamps[retained]] = position }
          cache.put(prepared, at: retained)
          display(prepared, at: retained)
          prepareFiles(near: retained, in: result, repo: updated)
        } else {
          lastFilePath = path
          preview = nil
          picture = PicturePresentation()
          patch = Patch("", split: false)
          if let next = visible.first ?? files.indices.first { loadPreview(next) }
        }
      }
      if let folder { selectFolder(folder) }
      tabs?.save()
    } catch {
      if valid() { refreshIssue = String(localized: "Не удалось обновить сравнение. \(error.localizedDescription)") }
    }
  }
  var oneSided: Bool { current?.oneSided == true && !hasPicture }

  func ref(_ id: String) -> String {
    if id == "HEAD" { return repo?.info.branch ?? "HEAD" }
    return repo?.info.refs.first { $0.ref == id }?.name ?? id
  }
  private func switchScope(_ value: Scope, clearUnseen: Bool = false) {
    guard repo != nil else { return }
    discussions.afterSaving { [self] in
      if clearUnseen { unseen = false }
      scope = value
      commit = ""
      if value != .branch { target = "HEAD" }
      compare(keep: true)
    }
  }

  func chooseRef(_ value: String, for which: RefKind) {
    showBranch = nil
    guard repo != nil else { return }
    discussions.afterSaving { [self] in
      switch which {
      case .commit: commit = value
      case .base:
        commit = ""
        base = value
        library.value.bases[path] = value
      case .target:
        commit = ""
        target = value
        scope = value == "HEAD" ? .all : .branch
      }
      compare()
    }
  }

  func clearFilter() {
    folded.removeAll()
    if !unseen && filter.isEmpty { rebuildList() }
    unseen = false
    filter = ""
  }

  private func compare(keep: Bool = false, request: ReviewTarget? = nil, restoring: SavedTab? = nil) {
    guard let repo else { return }
    refreshIssue = nil
    generation += 1
    if keep {
      rememberPosition()
      // A filter can temporarily leave the comparison empty.
      if let requestedFile { lastFilePath = files[requestedFile].path }
    } else {
      positions.removeAll()
      lastFilePath = nil
    }
    requestedAnchor = nil
    // A link may refer to a context row. Keep the saved context preference untouched.
    navigationContext = request?.anchor?.line != nil && prefs.context == 0 ? 3 : nil
    let previous = request?.anchor?.path ?? restoring?.file ?? lastFilePath
    let previousFolder = keep ? selectedFolder : nil
    selectedFolder = nil
    clearPreviews()
    let ticket = generation
    let b = base
    let t = target
    let c = commit
    let m = scope.rawValue
    let w = ignore
    let destination = DiscussionScope(
      worktree: repo.info.path, branch: repo.info.branch, base: b, target: t, commit: c)
    discussions.leaveIfChanging(to: destination)
    busy = true
    problem = nil
    selection = nil
    diff = nil
    preview = nil
    patch = Patch("", split: false)
    navigator.reset()
    reviewed = []
    progressByFolder = [:]
    rows = []
    if !keep { clearFilter() }
    let savedMarks = Set(library.value.seen)
    Task {
      do {
        let (result, stamps, counts, marked, progress) = try await Task.detached(
          priority: .userInitiated
        ) {
          let result = try repo.compare(base: b, target: t, mode: m, commit: c, ignore: w)
          let counts = result.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
          let stamps = result.files.map { $0.reviewVersion(root: repo.info.path, ignore: w) }
          let marked = Set(stamps.indices.filter { savedMarks.contains(stamps[$0]) })
          let progress = FolderProgress.counts(for: result.files, reviewed: marked)
          return (result, stamps, counts, marked, progress)
        }.value
        guard ticket == generation else { return }
        diff = result
        checkedAt = Date()
        discussions.attach(destination)
        totals = counts
        keys = stamps
        if !positions.isEmpty && !files.isEmpty {
          let currentKeys = Set(keys)
          positions = positions.filter { currentKeys.contains($0.key) }
        }
        reviewed = marked
        if !marked.isEmpty {
          library.value.cleanHistory(now: Date(), revisited: Set(marked.map { stamps[$0] }))
        }
        progressByFolder = progress
        if savedMarks != Set(library.value.seen) { syncMarks() }
        rebuildList()
        busy = false
        let prior = files.firstIndex { $0.path == previous }
        if let prior, let mark = restoring?.bookmark, restoring?.version == keys[prior] {
          positions[keys[prior]] = mark
        }
        if let request {
          if request.start != result.start || request.end != result.end
            || (request.anchor != nil && prior.map({ stamps[$0] }) != request.anchor?.version)
          {
            alert = String(localized: "После запроса сравнение изменилось. Файл открыт без перехода к указанной строке.")
          } else {
            requestedAnchor = request.anchor
          }
        }
        let retained = prior.flatMap { visible.contains($0) || previousFolder != nil ? $0 : nil }
        if files.isEmpty {
          discussions.checkEditor(in: patch, version: nil)
          tabs?.save()
        }
        if let i = retained ?? visible.first ?? prior ?? files.indices.first {
          loadPreview(i)
          if let previousFolder { selectFolder(previousFolder) }
        }
      } catch {
        guard ticket == generation else { return }
        problem = error.localizedDescription
        busy = false
      }
    }
  }

  private func clearPreviews() {
    loading?.cancel()
    prefetch?.cancel()
    preparedArea.removeAll()
    pending = nil
    releaseRenderCache()
  }

  private func prepareFiles(near index: Int, in diff: Comparison, repo: Repository) {
    guard contextSize <= 30, visible.count > 1, !preparedArea.contains(index),
      let center = visible.firstIndex(of: index)
    else { return }
    prefetch?.cancel()
    let small = visible.count <= 128 && totals.added + totals.removed <= 8000
    // Do not start a new process per keystroke. Refill before reaching the edge.
    func window(_ before: Int, _ after: Int) -> ArraySlice<Int> {
      visible[max(0, center - before)..<min(visible.count, center + after + 1)]
    }
    preparedArea = Set(small ? visible[...] : window(4, 12))
    let neighbors = (small ? visible[...] : window(10, 24)).filter {
      $0 != index && !cache.contains($0)
    }
    guard !neighbors.isEmpty else { return }
    let context = contextSize
    let split = prefs.split
    let ignore = ignore
    prefetch = Task.detached(priority: .utility) { [warmer] in
      do {
        if !small { try await Task.sleep(for: .milliseconds(45)) }
        let batch = try await warmer.neighbors(
          neighbors, repo: repo, diff: diff, context: context, ignore: ignore, split: split)
        await self.store(batch)
      } catch {
        // A missing or oversized batch is harmless. Individual reads still report errors.
      }
    }
  }

  private func store(_ batch: [Int: PreparedPreview]) {
    guard !Task.isCancelled else { return }
    cache.merge(batch)
  }

  func select(_ index: Int) {
    guard files.indices.contains(index) else { return }
    selectedFolder = nil
    loadPreview(index)
  }

  private func loadPreview(_ index: Int) {
    guard let repo, let diff, files.indices.contains(index) else { return }
    loading?.cancel()
    if isActive { prepareFiles(near: index, in: diff, repo: repo) }
    let file = files[index]
    let context = contextSize
    let ignore = ignore
    let split = prefs.split && !file.oneSided
    let source = PreviewSource(file, root: repo.git.root, working: diff.working)
    let cached = cache.get(index, source: source)
    if let cached, cached.split == split {
      display(cached, at: index)
      return
    }

    // Highlight the destination immediately. Keep the previous header and text
    // together until we can replace both in a single SwiftUI update.
    pending = index
    if preview == nil { selection = index }
    loading = Task.detached(priority: .userInitiated) { [reader] in
      do {
        let prepared = try await reader.load(
          file, repo: repo, diff: diff, context: context, ignore: ignore,
          split: split, source: source, cached: cached?.data)
        await self.finish(prepared, at: index)
      } catch {
        let message = DiffsideCore.Preview(note: error.localizedDescription)
        await self.finish(PreparedPreview(message, split: split, source: nil), at: index)
      }
    }
  }

  private func finish(_ item: PreparedPreview, at index: Int) {
    guard !Task.isCancelled, pending == index else { return }
    cache.put(item, at: index)
    display(item, at: index)
  }

  private func display(_ item: PreparedPreview, at index: Int) {
    rememberPosition()
    if selection != index {
      navigator.reset()
      selection = index
    }
    if pending != nil { pending = nil }
    patch = item.layout
    if hasPicture || item.data.oldImage != nil || item.data.newImage != nil {
      picture = PicturePresentation()
    }
    preview = item.data
    if hasPicture { finding = false }
    revision += 1
    tabs?.save()
    discussions.checkEditor(in: patch, version: currentVersion)
    if requestedAnchor == nil, discussions.visible, let anchor = discussions.panelThread?.anchor {
      jumpToComment(anchor)
    }
  }

  func revealMatch(_ range: ClosedRange<Int>, anchor: ReviewAnchor) {
    guard anchor.path == current?.path, let current, let version = currentVersion, let diff,
      let index = selection, pending == nil
    else { return }
    var relocated = ReviewAnchor(
      path: current.path, before: current.before, side: anchor.side,
      line: range.upperBound, excerpt: anchor.excerpt, start: diff.start, end: diff.end,
      working: diff.working, version: version)
    relocated.startLine = range.count == 1 ? nil : range.lowerBound
    relocated.endExcerpt = anchor.endExcerpt
    if let canvas = navigator.canvas, canvas.showComment(relocated, highlight: true) { return }
    requestedAnchor = relocated
    navigationContext = 1_000_000
    clearPreviews()
    loadPreview(index)
  }

  func setSplit(_ split: Bool) {
    guard !oneSided, split != prefs.split else { return }
    prefs.split = split
    if let requestedFile { loadPreview(requestedFile) }
  }
  func context(_ n: Int) {
    guard n != contextSize || navigationContext != nil else { return }
    navigationContext = nil
    let index = requestedFile
    clearPreviews()
    prefs.context = n
    if let index { loadPreview(index) }
  }
  func setIgnoreWhitespace(_ enabled: Bool) {
    guard repo != nil, ignore != enabled else { return }
    discussions.afterSaving { [self] in
      ignore = enabled
      compare(keep: true)
    }
  }

  func toggleWhitespace() { setIgnoreWhitespace(!ignore) }
  func fold(_ path: String) {
    if filter.isEmpty {
      if !folded.insert(path).inserted { folded.remove(path) }
    } else {
      if !foldedSearchResults.insert(path).inserted { foldedSearchResults.remove(path) }
    }
    rebuildList()
  }
  func expanded(_ path: String) -> Bool {
    !(filter.isEmpty ? folded : foldedSearchResults).contains(path)
  }

  func selectFolder(_ path: String) {
    guard prefs.tree, rows.contains(where: { $0.folder != nil && $0.path == path }) else { return }
    if let pending, pending != selection, preview != nil {
      loading?.cancel()
      self.pending = nil
    }
    selectedFolder = path
  }

  func chooseRow(_ row: FileRow) {
    if let i = row.index {
      guard highlighted != i else { return }
      if i == selection && pending == nil && preview != nil {
        selectedFolder = nil
      } else {
        select(i)
      }
    } else {
      selectFolder(row.path)
    }
  }

  @discardableResult
  func toggleSelectedFolder() -> Bool {
    guard prefs.tree, columns != .detailOnly, let selectedFolder else { return false }
    fold(selectedFolder)
    return true
  }

  // A displayed row may represent several nested folders.
  @discardableResult
  func navigateFolder(expand: Bool) -> Bool {
    guard prefs.tree, columns != .detailOnly else { return false }
    let path: String
    if let selectedFolder, let row = selectedFolderRow {
      if expand && expanded(selectedFolder) {
        let next = row + 1
        guard rows.indices.contains(next), rows[next].path.hasPrefix(selectedFolder) else {
          return false
        }
        chooseRow(rows[next])
        return true
      }
      if expand || expanded(selectedFolder) { return toggleSelectedFolder() }
      path = selectedFolder
    } else if let file = highlighted, visible.contains(file) {
      guard !expand else { return false }
      path = files[file].path
    } else {
      return false
    }
    guard
      let parent = rows.last(where: {
        $0.folder != nil && $0.path != path && path.hasPrefix($0.path)
      })
    else { return false }
    selectFolder(parent.path)
    fold(parent.path)
    return true
  }

  func rebuildList() {
    preparedArea.removeAll()
    let list = files
    let indexes = list.indices.filter {
      (!unseen || !reviewed.contains($0))
        && (filter.isEmpty || list[$0].path.localizedCaseInsensitiveContains(filter))
    }
    var result = [FileRow]()
    func group(_ items: [Int], _ prefix: String, _ depth: Int) {
      var groups = [String: [Int]]()
      var order = [String]()
      var plain = [Int]()
      for i in items {
        let rest = list[i].path.dropFirst(prefix.count)
        if prefs.tree, let slash = rest.firstIndex(of: "/") {
          let part = String(rest[...slash])
          if groups[part] == nil { order.append(part) }
          groups[part, default: []].append(i)
        } else {
          plain.append(i)
        }
      }
      for part in order {
        guard let kids = groups[part], let first = kids.first else { continue }
        var path = prefix + part
        while true {
          let rest = list[first].path.dropFirst(path.count)
          guard let end = rest.firstIndex(of: "/") else { break }
          let candidate = path + String(rest[...end])
          if !kids.allSatisfy({ list[$0].path.hasPrefix(candidate) }) { break }
          path = candidate
        }
        result.append(
          FileRow(
            path: path, level: depth, folder: String(path.dropFirst(prefix.count).dropLast()),
            index: nil))
        if expanded(path) { group(kids, path, min(depth + 1, 5)) }
      }
      for i in plain {
        result.append(FileRow(path: list[i].path, level: depth, folder: nil, index: i))
      }
    }
    group(indexes, "", 0)
    rows = result
    if selectedFolder != nil && selectedFolderRow == nil { selectedFolder = nil }
  }
  func mark(advance: Bool = false) {
    guard pending == nil, let i = selection, keys.indices.contains(i), preview != nil else {
      return
    }
    guard files[i].canMarkReviewed else {
      alert = String(localized: "Не удалось проверить содержимое файла. Файл останется непросмотренным.")
      return
    }
    let pos = visible.firstIndex(of: i) ?? 0
    let key = keys[i]
    let wasViewed = viewed
    if viewed && !advance {
      reviewed.remove(i)
      library.value.mark(key, viewed: false)
    } else if !viewed {
      reviewed.insert(i)
      library.value.mark(key, viewed: true)
    }
    if wasViewed != viewed {
      for folder in FolderProgress.parents(of: files[i].path) {
        progressByFolder[folder]?.viewed += viewed ? 1 : -1
      }
    }
    if unseen { rebuildList() }
    if unseen && !visible.isEmpty && !visible.contains(i) {
      select(visible[pos % visible.count])
    } else if advance || (!wasViewed && library.advanceAfterMark) {
      self.advance(1)
    }
  }
  func advance(_ direction: Int) {
    let list = visible
    if list.isEmpty { return }
    if let index = highlighted, let pos = list.firstIndex(of: index) {
      select(list[(pos + direction + list.count) % list.count])
    } else if let folder = selectedFolderRow {
      let before = rows[..<folder].lazy.compactMap(\.index).count
      select(list[(before + (direction > 0 ? 0 : -1) + list.count) % list.count])
    } else {
      select(list[direction > 0 ? 0 : list.count - 1])
    }
  }
  func searchFiles() {
    if columns != .all { columns = .all }
    focusFiles = true
  }
  func find() {
    finding = true
    focusFind += 1
  }
  func closeFind() {
    finding = false
    navigator.query = ""
    if isActive { NSApp.mainWindow?.makeFirstResponder(nil) }
  }
  func copyPath() {
    guard let current else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(current.path, forType: .string)
  }
  func reveal() {
    guard let current, let repo else { return }
    let url = repo.git.root.appendingPathComponent(current.path)
    if FileManager.default.fileExists(atPath: url.path) {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } else {
      alert = String(localized: "В текущей рабочей папке этого файла нет.")
    }
  }
}
