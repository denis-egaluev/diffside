import DiffsideReview
import DiffsideCore
import AppKit
import SwiftUI

enum RefKind: String { case base, target, commit }

enum Scope: String {
  case all, branch, local
}

// Prefer the same version of a partially staged path. If it disappears,
// follow the path as edits move between the working tree and the index.
private struct SelectedFile {
  let path: String
  let untracked: Bool
  let layer: Change.Layer?

  func index(in files: [Change]) -> Int? {
    guard let first = files.firstIndex(where: { $0.path == path }) else { return nil }
    if files[first].untracked == untracked && files[first].layer == layer { return first }
    return files.firstIndex { $0.path == path && $0.untracked == untracked && $0.layer == layer }
      ?? files.firstIndex { $0.path == path && $0.untracked == untracked } ?? first
  }
}

// Build both identities off the main thread, from the same Git comparison.
private struct FileVersions: Sendable {
  let keys: [String]
  let versions: [ReviewVersion]
  let progress: ReviewProgress
  let folders: [String: FolderProgress]

  init(_ files: [Change], scope: DiscussionScope, mode: String, ignore: Bool, marks: [ReviewMark]) {
    (keys, versions) = ReviewVersion.identify(files, scope: scope, mode: mode, ignore: ignore)
    progress = ReviewProgress(versions, marks: marks, keys: keys)
    folders = FolderProgress.counts(for: files.lazy.map(\.path), reviewed: progress.reviewed)
  }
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
    let file = selectedFile
    let bookmark = pending == nil ? readingPosition : nil
    return SavedTab(
      scope: scope, mode: self.scope.rawValue, ignore: ignore, file: file?.path,
      fileUntracked: file?.untracked, fileLayer: file?.layer,
      options: prefs, imageMode: imageMode, visited: visited, bookmark: bookmark,
      version: bookmark == nil ? nil : positionKey, dividerPosition: dividerPosition,
      editorOwner: discussions.owner, customTitle: customTitle, reviewFilter: reviewFilter)
  }
  var repo: Repository?
  var diff: Comparison? {
    didSet {
      updateSearch()
      indexByPath.removeAll(keepingCapacity: true)
      if let diff {
        for (index, change) in diff.files.enumerated() {
          indexByPath[change.path, default: []].append(index)
        }
      }
    }
  }
  var preview: DiffsideCore.Preview?
  private var previewFailed = false
  var canReviewPreview: Bool { !busy && pending == nil && preview != nil && !previewFailed }
  var patch = Patch("", split: false)
  var selection: Int?
  private(set) var pending: Int?
  // A folder is a sidebar selection only. The editor still owns its last file.
  private(set) var selectedFolder: String?
  private var requestedFile: Int? { pending ?? selection }
  private var selectedFile: SelectedFile? {
    guard let index = requestedFile, files.indices.contains(index) else { return lastFile }
    let file = files[index]
    return SelectedFile(path: file.path, untracked: file.untracked, layer: file.layer)
  }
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
  // The comparison source and the visible subset of its files are independent.
  var canChooseScope: Bool {
    target == "HEAD" && commit.isEmpty && repo?.info.head.isEmpty == false
  }
  var hasSourceFilter: Bool { canChooseScope && scope != .all }
  var hasFileFilters: Bool { reviewFilter != .all }

  func resetFileFilters() { reviewFilter = .all }

  func setScope(_ value: Scope) {
    guard !busy, canChooseScope, scope != value else { return }
    discussions.afterSaving { [self] in
      compare(keep: true, switchingTo: value)
    }
  }

  func applyUnstagedPreference() {
    guard repo != nil, includesLocal, !busy else { return }
    // The discussion board and draft owner stay the same. A preference
    // change must not depend on a pending checkpoint or submission.
    compare(keep: true)
  }

  var target = "HEAD"
  var base = ""
  var commit = ""
  var filter = "" {
    didSet {
      if filter != oldValue {
        updateSearch()
        foldedSearchResults.removeAll()
        rebuildList()
      }
    }
  }
  private var searchMatches: IndexSet?
  private func updateSearch() {
    let list = files
    let query = filter
    searchMatches = query.isEmpty ? nil : IndexSet(list.indices.filter {
      list[$0].path.localizedCaseInsensitiveContains(query)
    })
  }

  // Count matches before folding folders. The progress bar still covers the full comparison.
  func count(for choice: FileReviewFilter) -> Int {
    if fileCount < files.count {
      return indexByPath.values.count { parts in
        guard let first = parts.first, searchMatches?.contains(first) != false else { return false }
        switch choice {
        case .all: return true
        case .unreviewed: return !parts.allSatisfy(reviewed.contains)
        case .changed: return parts.contains(where: changedSinceReview.contains)
        case .neverReviewed:
          return !parts.contains(where: changedSinceReview.contains) && !parts.allSatisfy(reviewed.contains)
        }
      }
    }
    let total = searchMatches?.count ?? files.count
    if choice == .all { return total }
    let done = searchMatches.map { reviewed.intersection($0).count } ?? reviewed.count
    if choice == .unreviewed { return total - done }
    let changed = searchMatches.map { changedSinceReview.intersection($0).count } ?? changedSinceReview.count
    return choice == .changed ? changed : total - done - changed
  }

  func chooseReviewFilter(_ value: FileReviewFilter) {
    guard value != reviewFilter else { return }
    reviewFilter = value
    if let first = visible.first, let selected = requestedFile, !visible.contains(selected),
      selectedFolder == nil
    {
      select(first)
    }
  }

  var ignore = false
  var reviewFilter = FileReviewFilter.all {
    didSet {
      guard reviewFilter != oldValue else { return }
      rebuildList()
      if !busy { tabs?.save() }
    }
  }
  private(set) var listRevision = 0
  private(set) var rows = [FileRow]() {
    didSet { listRevision += 1 }
  }
  private(set) var reviewedFileCount = 0
  private(set) var reviewed = Set<Int>()
  private(set) var changedSinceReview = Set<Int>()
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
    indexByPath[anchor.path]?.contains { matches(anchor, at: $0) } == true
  }

  func fileIndex(for anchor: ReviewAnchor) -> Int? {
    guard let candidates = indexByPath[anchor.path] else { return nil }
    if let exact = candidates.first(where: { matches(anchor, at: $0) }) { return exact }
    if let layer = anchor.layer { return candidates.first { files[$0].layer == layer } }
    if includesLocal && !library.includeUnstaged && anchor.working { return nil }
    return candidates.first { files[$0].layer == nil } ?? candidates.first
  }

  var fileCount: Int {
    // Observe the comparison even though the path lookup is a private cache.
    diff == nil ? 0 : indexByPath.count
  }

  private func countReviewedFiles() -> Int {
    if fileCount == files.count { return reviewed.count }
    return indexByPath.values.count { $0.allSatisfy(reviewed.contains) }
  }

  // Review and keyboard navigation operate on individual diffs. The sidebar
  // groups the parts left by the file filters, including their line counts.
  func parts(at index: Int) -> [Int] {
    guard files.indices.contains(index), let parts = indexByPath[files[index].path],
      parts.count > 1 else { return [index] }
    switch reviewFilter {
    case .all: return parts
    case .changed: return parts.filter { changedSinceReview.contains($0) || $0 == index }
    case .unreviewed, .neverReviewed: return parts.filter { !reviewed.contains($0) || $0 == index }
    }
  }

  func fileSummary(at index: Int) -> Change {
    var file = files[index]
    for other in parts(at: index) where other != index {
      file.added += files[other].added
      file.removed += files[other].removed
      if file.status == "D" || files[other].status == "D" { file.status = "M" }
    }
    return file
  }

  func hasUnreadReply(at index: Int) -> Bool {
    let path = files[index].path
    guard discussions.unreadPaths.contains(path) else { return false }
    return discussions.threads.contains {
      discussions.unread.contains($0.id) && $0.anchor.path == path && fileIndex(for: $0.anchor) == index
    }
  }

  private func matches(_ anchor: ReviewAnchor, at index: Int) -> Bool {
    if keys[index] == anchor.version { return true }
    let file = files[index]
    return file.binary && anchor.imageScope != nil
      && file.reviewVersion(root: path, ignore: !ignore) == anchor.version
  }

  var viewedVersions: [ReviewVersion] { reviewed.map { versions[$0] } }

  private func apply(_ snapshot: FileVersions, marks: [ReviewMark], opening: Bool = false) {
    keys = snapshot.keys
    versions = snapshot.versions
    // A different tab may have marked a file while Git or the preview was loading.
    let current = marks == library.value.marks
    let progress = current
      ? snapshot.progress : ReviewProgress(versions, marks: library.value.marks, keys: keys)
    reviewed = progress.reviewed
    reviewedFileCount = countReviewedFiles()
    changedSinceReview = progress.changed
    progressByFolder = current
      ? snapshot.folders : FolderProgress.counts(for: files.lazy.map(\.path), reviewed: reviewed)
    if (opening && !reviewed.isEmpty) || !progress.migrations.isEmpty {
      let count = library.value.marks.count
      library.value.cleanHistory(
        now: Date(), revisited: Set(viewedVersions), migrations: progress.migrations)
      if library.value.marks.count < count { syncMarks() }
    }
    rebuildList()
  }

  func syncMarks() {
    guard !files.isEmpty else { return }
    let next = ReviewProgress(versions, marks: library.value.marks, keys: keys)
    guard next.reviewed != reviewed || next.changed != changedSinceReview else { return }
    reviewed = next.reviewed
    reviewedFileCount = countReviewedFiles()
    changedSinceReview = next.changed
    progressByFolder = FolderProgress.counts(for: files.lazy.map(\.path), reviewed: reviewed)
    if reviewFilter != .all { rebuildList() }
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
  @ObservationIgnored private var versions = [ReviewVersion]()
  @ObservationIgnored private var indexByPath = [String: [Int]]()
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var positions = [String: ReadingPosition]()
  @ObservationIgnored private var sourcePlaces = [Scope: (file: SelectedFile?, bookmarks: Set<String>)]()
  @ObservationIgnored private var lastFile: SelectedFile?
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

  // Keep one position per version, even if several sources share the diff.
  // A refresh may discard old versions only when no other source needs them.
  private func prunePositions() {
    guard !positions.isEmpty else { return }
    var retained = Set(keys)
    for place in sourcePlaces.values { retained.formUnion(place.bookmarks) }
    positions = positions.filter { retained.contains($0.key) }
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
    if includesCommits, let remote = [target, base].first(where: { $0.hasPrefix("refs/remotes/") }) {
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
    let includeUnstaged = library.includeUnstaged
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
          base: b, target: t, mode: source, commit: c, ignore: w, includeUnstaged: includeUnstaged,
          previous: previous)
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
      let previousFile = selectedFile
      let retained = previousFile?.index(in: result.files)
      let unchanged = retained.map { result.files[$0] == current && canReviewPreview } ?? false
      let destination = DiscussionScope(
        worktree: updated.info.path, branch: updated.info.branch, base: b, target: t, commit: c)
      let marks = library.value.marks
      let snapshot = await Task.detached(priority: .utility) {
        FileVersions(result.files, scope: destination, mode: source, ignore: w, marks: marks)
      }.value
      let stamps = snapshot.keys
      var prepared: PreparedPreview?
      var failed = false
      if !unchanged, let retained {
        let file = result.files[retained]
        let key = PreviewSource(file, root: updated.git.root, working: file.working(in: result))
        do {
          prepared = try await reader.load(
            file, repo: updated, diff: result, context: contextSize,
            ignore: w, split: prefs.split && !file.oneSided, source: key, cached: nil)
        } catch {
          failed = true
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
          ? String(localized: "История Git обновлена") : String(localized: "Изменено с прошлого обновления · \(changed + removed)"))
      rememberPosition()
      let position = readingPosition
      let folder = selectedFolder
      generation += 1
      prefetch?.cancel()
      cache = PreviewCache()
      repo = updated
      diff = result
      totals = result.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
      apply(snapshot, marks: marks)
      prunePositions()
      if let retained, unchanged {
        selection = retained
        prepareFiles(near: retained, in: result, repo: updated)
      } else {
        selection = nil
        navigator.reset()
        if let retained, let prepared {
          if let position { positions[stamps[retained]] = position }
          cache.put(prepared, at: retained)
          display(prepared, at: retained, failed: failed)
          prepareFiles(near: retained, in: result, repo: updated)
        } else {
          lastFile = previousFile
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
    if reviewFilter == .all && filter.isEmpty { rebuildList() }
    reviewFilter = .all
    filter = ""
  }

  private func compare(
    keep: Bool = false, request: ReviewTarget? = nil, restoring: SavedTab? = nil,
    switchingTo next: Scope? = nil
  ) {
    guard let repo else { return }
    refreshIssue = nil
    generation += 1
    if keep {
      rememberPosition()
      // A filter can temporarily leave the comparison empty.
      lastFile = selectedFile
    } else {
      positions.removeAll()
      sourcePlaces.removeAll()
      lastFile = nil
    }
    // Follow a partially staged path across sources. Identical diffs share
    // the latest position. Different versions keep their own bookmarks.
    var fallback: SelectedFile?
    if let next {
      let bookmarks = positions.isEmpty ? Set<String>() : Set(positions.keys).intersection(keys)
      sourcePlaces[scope] = (lastFile, bookmarks)
      fallback = sourcePlaces.removeValue(forKey: next)?.file
      scope = next
    }
    requestedAnchor = nil
    // A link may refer to a context row. Keep the saved context preference untouched.
    navigationContext = request?.anchor?.line != nil && prefs.context == 0 ? 3 : nil
    let previous = restoring?.file.map {
      SelectedFile(path: $0, untracked: restoring?.fileUntracked == true, layer: restoring?.fileLayer)
    } ?? lastFile
    let previousFolder = keep ? selectedFolder : nil
    selectedFolder = nil
    clearPreviews()
    let ticket = generation
    let b = base
    let t = target
    let c = commit
    let m = scope.rawValue
    let includeUnstaged = library.includeUnstaged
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
    reviewedFileCount = 0
    changedSinceReview = []
    progressByFolder = [:]
    visible = []
    rows = []
    if !keep {
      clearFilter()
      reviewFilter = restoring?.reviewFilter ?? .all
    }
    let savedMarks = library.value.marks
    Task {
      do {
        let (result, snapshot, counts) = try await Task.detached(
          priority: .userInitiated
        ) {
          let result = try repo.compare(
            base: b, target: t, mode: m, commit: c, ignore: w, includeUnstaged: includeUnstaged)
          let counts = result.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
          let snapshot = FileVersions(
            result.files, scope: destination, mode: m, ignore: w, marks: savedMarks)
          return (result, snapshot, counts)
        }.value
        guard ticket == generation else { return }
        await discussions.attach(destination)
        guard ticket == generation else { return }
        if includesLocal && includeUnstaged != library.includeUnstaged {
          compare(keep: true, request: request, restoring: restoring)
          return
        }
        diff = result
        checkedAt = Date()
        totals = counts
        apply(snapshot, marks: savedMarks, opening: true)
        if !files.isEmpty { prunePositions() }
        busy = false
        let prior: Int?
        if let anchor = request?.anchor {
          prior = fileIndex(for: anchor)
        } else {
          prior = previous?.index(in: files) ?? fallback?.index(in: files)
        }
        if let prior, let mark = restoring?.bookmark, restoring?.version == keys[prior] {
          positions[keys[prior]] = mark
        }
        if let request {
          if request.start != result.start || request.end != result.end
            || (request.anchor != nil && prior.map({ keys[$0] }) != request.anchor?.version)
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
    let source = PreviewSource(file, root: repo.git.root, working: file.working(in: diff))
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
        await self.finish(PreparedPreview(message, split: split, source: nil), at: index, failed: true)
      }
    }
  }

  private func finish(_ item: PreparedPreview, at index: Int, failed: Bool = false) {
    guard !Task.isCancelled, pending == index else { return }
    cache.put(item, at: index)
    display(item, at: index, failed: failed)
  }

  private func display(_ item: PreparedPreview, at index: Int, failed: Bool = false) {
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
    previewFailed = failed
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
      working: current.working(in: diff), version: version)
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
    if let first = row.index {
      let i = parts(at: first).first { !reviewed.contains($0) } ?? first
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
    // Keep the two queues disjoint. Only a previously reviewed part
    // belongs in Changed. Offer its new siblings after that part is done.
    var changed = changedSinceReview
    if fileCount < files.count && reviewFilter == .neverReviewed {
      for index in changedSinceReview {
        for other in indexByPath[files[index].path] ?? [] where !reviewed.contains(other) {
          changed.insert(other)
        }
      }
    }
    let matches = FileRow.build(
      paths: files.map(\.path), tree: prefs.tree, matches: searchMatches, reviewed: reviewed,
      changed: changed, reviewFilter: reviewFilter,
      folded: filter.isEmpty ? folded : foldedSearchResults)
    visible = matches.compactMap(\.index)
    if fileCount < files.count {
      var included = Set<String>()
      rows = matches.filter { $0.index == nil || included.insert($0.path).inserted }
    } else {
      rows = matches
    }
    if selectedFolder != nil && selectedFolderRow == nil { selectedFolder = nil }
  }
  func mark(advance: Bool = false) {
    guard canReviewPreview, let i = selection, keys.indices.contains(i) else {
      return
    }
    guard files[i].canMarkReviewed else {
      alert = String(localized: "Не удалось проверить содержимое файла. Файл останется непросмотренным.")
      return
    }
    let pos = visible.firstIndex(of: i) ?? 0
    let key = versions[i]
    let parts = indexByPath[files[i].path] ?? [i]
    let wasComplete = parts.allSatisfy(reviewed.contains)
    let wasViewed = viewed
    var evicted = false
    if viewed && !advance {
      reviewed.remove(i)
      library.value.mark(key, viewed: false)
    } else if !viewed {
      reviewed.insert(i)
      changedSinceReview.remove(i)
      evicted = library.value.mark(key, viewed: true)
    }
    let complete = parts.allSatisfy(reviewed.contains)
    if wasComplete != complete {
      let delta = complete ? 1 : -1
      reviewedFileCount += delta
      for folder in FolderProgress.parents(of: files[i].path) {
        progressByFolder[folder]?.viewed += delta
      }
    }
    if evicted { syncMarks() }
    if reviewFilter != .all { rebuildList() }
    if reviewFilter != .all && !visible.isEmpty && !visible.contains(i) {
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
      let before = rows[..<folder].compactMap(\.index).reduce(0) { $0 + parts(at: $1).count }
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
