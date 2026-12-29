import DiffsideCore
import AppKit
import SwiftUI

struct LineKey: Hashable {
  let old: Bool
  let number: Int
}

enum ReviewFilter: CaseIterable {
  case all, new, waiting, drafts

  var title: String {
    switch self {
    case .all: String(localized: "Все")
    case .new: String(localized: "Новые ответы")
    case .waiting: String(localized: "Жду ответа")
    case .drafts: String(localized: "Черновики")
    }
  }
}

struct ReviewDeletion {
  let thread: ReviewThread
  let message: ReviewMessage?
  var single: Bool { message != nil && thread.messages.count > 1 }
  var title: String {
    if !thread.published { return String(localized: "Удалить черновик?") }
    return single ? String(localized: "Удалить комментарий?") : String(localized: "Удалить обсуждение?")
  }
  var detail: String {
    let subject = String(((message ?? thread.messages.first)?.body ?? "").prefix(120))
    let scope =
      single
      ? String(localized: "Остальные сообщения останутся в обсуждении.")
      : (thread.messages.count > 1
        ? String(localized: "Будут удалены все сообщения в обсуждении (\(thread.messages.count)).")
        : String(localized: "Сообщение будет удалено."))
    return String(localized: "\(thread.anchor.label)\n«\(subject)»\n\n\(scope) Отменить удаление нельзя.")
  }
  var action: ReviewStore.Action {
    if single, let message { return .deleteMessage(message.id) }
    return thread.published ? .deleteThread : .discard
  }
}

@MainActor
@Observable
final class Discussions {
  var reviewer: ReviewerProfile?
  @ObservationIgnored var inBackground = false
  var visible = false
  var selected: String?
  private(set) var inline = false
  private var collapsed = [String: Bool]()
  var panelThread: ReviewThread? { inline ? nil : active }
  var panelAnchor: ReviewAnchor? { inline ? nil : composing }
  var inlineAnchor: ReviewAnchor? { inline ? composing ?? active?.anchor : nil }
  var composing: ReviewAnchor?
  var editing = false
  var text = "" {
    didSet {
      guard !restoring else { return }
      invalidateNavigation()
      editVersion += 1
      autosave?.cancel()
      if !hasText {
        if let editingID { removeDraft(editingID) }
        return
      }
      autosave = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        _ = await self?.flushDraft()
      }
    }
  }
  var notice: String?
  var error: String?
  var showClosed = false
  var showGuide = false
  var deletion: ReviewDeletion?
  private(set) var scope: DiscussionScope?
  private(set) var review: Discussion?
  private(set) var unread = Set<String>()
  @ObservationIgnored private var version: DiscussionStorage.Version?
  @ObservationIgnored private var readID = 0
  @ObservationIgnored private var lastSequence = 0
  @ObservationIgnored private var pendingAttachments = 0
  @ObservationIgnored private var restoringScope = false
  @ObservationIgnored private var pendingReceipts = Set<String>()
  @ObservationIgnored private var autosave: Task<Void, Never>?
  @ObservationIgnored private var restoring = false
  @ObservationIgnored private lazy var storage = DiscussionStorage(location: location)
  @ObservationIgnored private var checkpoint: Task<Bool, Never>?
  @ObservationIgnored private var snapshotTask: Task<Data?, Never>?
  @ObservationIgnored private var transition = 0
  @ObservationIgnored private var editVersion = 0
  @ObservationIgnored private var savedVersion = 0
  private(set) var submitting = false
  var owner = UUID()
  private(set) var editingID: String?
  private(set) var savedDrafts = [EditorDraft]()
  var otherDrafts: [EditorDraft] { savedDrafts.filter { $0.id != editingID } }
  var filter: ReviewFilter = .all
  var hoveredAnchor: ReviewAnchor?
  var focusedThread: String?
  var filteredThreads: [ReviewThread] {
    if showClosed { return threads.filter(\.resolved) }
    return threads.filter { thread in
      guard !thread.resolved else { return false }
      switch filter {
      case .all: return thread.published
      case .waiting: return thread.needsReply
      case .new: return unread.contains(thread.id)
      case .drafts: return !thread.published
      }
    }
  }
  private(set) var unreadPaths = Set<String>()

  var canLeave: Bool { !submitting && saved }

  private var saved: Bool {
    guard hasText else { return true }
    guard editVersion == savedVersion, let draft = savedDrafts.first(where: { $0.id == editingID }) else { return false }
    return draft.text == text && draft.anchor == (composing ?? active?.anchor)
      && draft.scope == scope && draft.thread == selected && draft.editing == editing
      && draft.owner == owner
  }

  func invalidateNavigation() { transition += 1 }

  // Keep the no-draft path synchronous for keyboard and table selection. A
  // second action supersedes a pending one, as does editing the draft again.
  func afterSaving(_ action: @escaping @MainActor () -> Void) {
    guard !submitting else { return }
    invalidateNavigation()
    if saved {
      action()
      return
    }
    let ticket = transition
    Task {
      guard ticket == transition, await flushDraft(), ticket == transition else { return }
      action()
    }
  }

  func prepareSnapshot(_ image: DiffsideCore.PreviewImage?) {
    snapshotTask?.cancel()
    snapshotTask = image.map { frame in
      Task.detached(priority: .userInitiated) { frame.reviewSnapshot() }
    }
  }

  @discardableResult
  func flushDraft(parked: Bool = false) async -> Bool {
    autosave?.cancel()
    autosave = nil
    if !parked && saved { return true }
    guard hasText, let scope, let anchor = composing ?? active?.anchor else { return false }
    let id = editingID ?? UUID().uuidString
    editingID = id
    let version = editVersion
    let body = text
    let thread = selected
    let wasEditing = editing
    let draftOwner = parked ? UUID() : owner
    let picture = snapshotTask
    let existing = draftImage
    let previous = checkpoint
    let task = Task { () -> Bool in
      _ = await previous?.value
      guard version == editVersion else { return false }
      let snapshot = await picture?.value ?? existing
      guard version == editVersion else { return false }
      let item = EditorDraft(
        id: id, owner: draftOwner, scope: scope, anchor: anchor, thread: thread,
        editing: wasEditing, text: body, date: Date(), snapshot: snapshot)
      do {
        try await storage.write { try $0.saveDraft(item) }
        guard version == editVersion, editingID == id, text == body, self.scope == scope,
          (composing ?? active?.anchor) == anchor else { return false }
        savedVersion = version
        savedDrafts.removeAll { $0.id == id }
        savedDrafts.insert(item, at: 0)
        return true
      } catch {
        guard version == editVersion else { return false }
        self.error = String(localized: "Не удалось сохранить черновик. \(error.localizedDescription)")
        visible = true
        return false
      }
    }
    checkpoint = task
    return await task.value
  }

  private func removeDraft(_ id: String) {
    editingID = nil
    let previous = checkpoint
    checkpoint = Task {
      _ = await previous?.value
      do {
        try await storage.write { try $0.removeDraft(id) }
        savedDrafts.removeAll { $0.id == id }
        return true
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }
  }

  func parkDraft() async {
    guard !submitting, hasText else { return }
    submitting = true
    defer { submitting = false }
    invalidateNavigation()
    guard await flushDraft(parked: true) else { return }
    editingID = nil
    reset()
    filter = .drafts
    showClosed = false
    notice = String(localized: "Ответ сохранён в черновиках.")
    visible = true
  }

  func restoreDraft(_ item: EditorDraft) {
    guard !hasText, item.scope == scope else { return }
    reset()
    editingID = item.id
    draftImage = item.snapshot
    if let t = threads.first(where: {
      $0.id == item.thread && !$0.resolved && $0.anchor == item.anchor
        && $0.published != item.editing
    }) {
      selected = t.id
      editing = item.editing
      collapsed[t.id] = false
    } else {
      composing = item.anchor
    }
    restoring = true
    text = item.text
    restoring = false
    savedVersion = editVersion
    visible = true
    notice =
      item.thread != nil && selected == nil
      ? String(localized: "Обсуждение недоступно. Ответ восстановлен как отдельный черновик.")
      : String(localized: "Черновик восстановлен. Его видите только вы.")
  }

  func snapshot(for id: String) async -> Data? { try? await storage.snapshot(for: id) }

  private func updateUnreadPaths() {
    let paths = Set(threads.filter { unread.contains($0.id) }.map { $0.anchor.path })
    if unreadPaths != paths { unreadPaths = paths }
  }

  func foldAll(_ folded: Bool) {
    for thread in threads where !(inline && selected == thread.id) {
      collapsed[thread.id] = folded
    }
  }

  private func markRead(_ thread: ReviewThread) {
    guard let last = thread.messages.last, last.author == .agent,
      pendingReceipts.insert(last.id).inserted else { return }
    unread.remove(thread.id)
    updateUnreadPaths()
    Task {
      defer { pendingReceipts.remove(last.id) }
      do { try await storage.write { try $0.markRead(thread) } }
      catch {
        version = nil
        self.error = error.localizedDescription
      }
    }
  }

  var threads: [ReviewThread] { review?.threads ?? [] }
  var active: ReviewThread? { threads.first { $0.id == selected } }
  var drafts: Int { threads.filter { !$0.published }.count }
  var openCount: Int { threads.filter { $0.published && !$0.resolved }.count }
  var hasUnsentText: Bool { hasText }
  var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  #if UI_TEST
    let location: URL
    init(testLocation: URL? = nil) {
      location =
        testLocation ?? ProcessInfo.processInfo.environment["DIFFSIDE_TEST_DB"].map {
          URL(fileURLWithPath: $0)
        }
        ?? Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent("review-tests-\(UUID().uuidString)/Reviews.sqlite3")
    }
  #else
    let location = ReviewStore.location
  #endif

  func navigation(_ url: URL) async throws -> ReviewTarget? {
    guard url.scheme == ReviewTarget.scheme, url.host == "show",
      let token = UUID(uuidString: url.lastPathComponent)
    else { return nil }
    return try await storage.write { try $0.consume(token.uuidString) }
  }

  func clean(now: Date) async {
    do {
      try await storage.write { try $0.clean(now: now) }
      await sync()
    } catch { self.error = error.localizedDescription }
  }

  // Once a transition is accepted, keep the old editor out of the incoming
  // comparison, even if Git takes a while or the request fails.
  func leaveIfChanging(to next: DiscussionScope) {
    guard scope != next else { return }
    editingID = nil
    reset()
    readID += 1
    version = nil
    scope = nil
    review = nil
    savedDrafts = []
    unread = []
    unreadPaths = []
  }

  func attach(_ next: DiscussionScope) async {
    pendingAttachments += 1
    defer { pendingAttachments -= 1 }
    if next != scope {
      editingID = nil
      reset()
      collapsed.removeAll()
      scope = next
      version = nil
      restoringScope = true
      review = nil
      unread = []
      unreadPaths = []
      showClosed = false
      filter = .all
      focusedThread = nil
      hoveredAnchor = nil
    }
    do { try await reload() }
    catch { self.error = error.localizedDescription }
  }

  func sync() async {
    guard !submitting, pendingAttachments == 0 else { return }
    do { try await reload(onlyChanges: true) }
    catch { self.error = error.localizedDescription }
  }

  private func reload(onlyChanges: Bool = false) async throws {
    guard let scope else { return }
    // A poll for the same scope does not supersede a caller already awaiting
    // fresh data. Reject late snapshots in storage order, not request order.
    if !onlyChanges { readID += 1 }
    let request = readID
    let snapshot: DiscussionStorage.Snapshot?
    do {
      snapshot = try await storage.load(scope, after: onlyChanges ? version : nil)
    } catch {
      guard request == readID, scope == self.scope else { return }
      throw error
    }
    guard request == readID, scope == self.scope, let snapshot, snapshot.sequence > lastSequence
    else { return }
    lastSequence = snapshot.sequence
    let prior = active
    if snapshot.review != review { review = snapshot.review }
    if savedDrafts != snapshot.drafts { savedDrafts = snapshot.drafts }
    let receipts = snapshot.receipts
    var next = Set<String>()
    for t in threads where t.published && !t.resolved && t.messages.last?.author == .agent {
      guard let last = t.messages.last, receipts[t.id] != last.id, !pendingReceipts.contains(last.id) else { continue }
      if !inBackground && (visible || inline) && selected == t.id {
        markRead(t)
      } else {
        next.insert(t.id)
      }
    }
    if unread != next { unread = next }
    updateUnreadPaths()
    if selected != nil && active == nil {
      if hasText, let prior {
        composing = prior.anchor
        selected = nil
        editing = false
        inline = false
        visible = true
        notice = String(localized: "Обсуждение удалено. Ответ остался в черновиках.")
        Task { await flushDraft() }
      } else {
        reset()
      }
    }
    version = snapshot.version
    error = nil
    if restoringScope {
      restoringScope = false
      if let draft = savedDrafts.first(where: { $0.owner == owner }) { restoreDraft(draft) }
    }
  }

  private func perform(
    consumesEditor: Bool, _ action: @escaping @Sendable (ReviewStore) throws -> Void,
    committed: () -> Void
  ) async {
    guard !submitting else { return }
    submitting = true
    defer { submitting = false }
    invalidateNavigation()
    readID += 1
    if consumesEditor { autosave?.cancel() }
    _ = await checkpoint?.value
    do {
      try await storage.write(action)
      committed()
      try await reload()
    } catch {
      try? await reload()
      visible = true
      self.error = error.localizedDescription
    }
  }

  func isCollapsed(_ thread: ReviewThread) -> Bool {
    collapsed[thread.id] ?? thread.resolved
  }

  func toggle(_ thread: ReviewThread) {
    if selected == thread.id && inline {
      guard !hasText else {
        protectText()
        return
      }
      reset()
    }
    collapsed[thread.id] = !isCollapsed(thread)
    markRead(thread)
  }

  fileprivate func protectText() {
    visible = true
    error = String(localized: "Сначала сохраните черновик или нажмите «Отмена».")
  }

  func start(_ anchor: ReviewAnchor) {
    if composing == anchor {
      if !inline { visible = true }
      return
    }
    guard !hasText else {
      protectText()
      return
    }
    reset()
    composing = anchor
    inline = anchor.line != nil
    if !inline { visible = true }
  }

  func reset() {
    text = ""
    composing = nil
    snapshotTask?.cancel()
    snapshotTask = nil
    draftImage = nil
    selected = nil
    focusedThread = nil
    editing = false
    inline = false
    notice = nil
    error = nil
  }

  func show(_ thread: ReviewThread, inPlace: Bool = false) {
    guard !hasText || selected == thread.id else {
      protectText()
      return
    }
    if selected != thread.id {
      reset()
      selected = thread.id
    }
    inline = inPlace
    if !inPlace { visible = true }
    collapsed[thread.id] = false
    focusedThread = thread.id
    markRead(thread)
  }

  func focusCode(_ thread: ReviewThread) {
    guard !hasText, !editing else { return }
    reset()
    focusedThread = thread.id
    collapsed[thread.id] = false
    markRead(thread)
  }

  func editDraft(_ thread: ReviewThread, inPlace: Bool = false) {
    guard !thread.published && !hasText else {
      protectText()
      return
    }
    show(thread, inPlace: inPlace)
    text = thread.messages.first?.body ?? ""
    editing = true
  }

  // The text should remain reachable when the user changes files, context or filters.
  func checkEditor(in patch: Patch, version: String?) {
    guard let anchor = inlineAnchor else { return }
    guard anchor.version == version && anchor.matchedSpan(in: patch) != nil else {
      if hasText {
        inline = false
        visible = true
      } else {
        reset()
      }
      return
    }
  }

  private var draftImage: Data?
  func save(asDraft: Bool = false) async {
    guard let scope, let anchor = composing, hasText else { return }
    let body = text
    let snapshot = await snapshotTask?.value ?? draftImage
    let id = editingID
    guard !submitting, text == body, composing == anchor, self.scope == scope else { return }
    await perform(consumesEditor: true) { db in
      try db.create(
        in: scope, anchor: anchor, body: body, published: !asDraft,
        draftID: id, snapshot: snapshot)
    } committed: {
      editingID = nil
      reset()
      showClosed = false
      filter = asDraft ? .drafts : .all
    }
  }

  func apply(_ action: ReviewStore.Action, to thread: ReviewThread) async {
    guard let review else { return }
    if selected == thread.id && hasText {
      switch action {
      case .reply, .edit: break
      default:
        protectText()
        return
      }
    }
    let id = selected == thread.id ? editingID : nil
    await perform(consumesEditor: selected == thread.id) { db in
      try db.change(thread, in: review.id, action: action, draftID: id)
    } committed: {
      if selected == thread.id {
        editingID = nil
        text = ""
        editing = false
        if inline { reset() }
      }
      switch action {
      case .publish, .reply: filter = .all
      case .resolve(let closed):
        collapsed[thread.id] = closed
        unread.remove(thread.id)
        if selected == thread.id { selected = nil }
        showClosed = !closed
      case .deleteMessage:
        unread.remove(thread.id)
      case .deleteThread, .discard:
        if selected == thread.id { selected = nil }
        collapsed.removeValue(forKey: thread.id)
      default: break
      }
    }
  }

  func markers(version: String?) -> [LineKey: ReviewThread] {
    guard let version else { return [:] }
    var items = [LineKey: ReviewThread]()
    for t in threads.reversed() where t.anchor.version == version {
      if let n = t.anchor.line {
        let key = LineKey(old: t.anchor.side == .old, number: n)
        if items[key] == nil || !t.resolved { items[key] = t }
      }
    }
    return items
  }
}

extension Review {
  func startKeyboardRegion() {
    beginImageComment()
    if picture.placing { picture.move(0, resizing: false, step: 0) }
  }

  func beginImageComment() {
    guard !busy, pending == nil, picture.pair?.new != nil else { return }
    guard !discussions.hasText else {
      discussions.protectText()
      return
    }
    discussions.reset()
    picture.hidePins = false
    picture.placing = true
  }

  func newComment(_ span: LineSpan? = nil, extending: Bool = false, at point: ImagePoint? = nil) {
    guard let current, let diff, let version = currentVersion, !busy, pending == nil else { return }
    if let point {
      guard span == nil, let new = picture.pair?.new, point.belongs(to: new) else { return }
    }
    picture.placing = false
    let anchor = ReviewAnchor.make(
      file: current, diff: diff, version: version, span: span, imagePoint: point)
    if extending, let existing = discussions.composing, existing.version == version,
      existing.side == anchor.side
    {
      discussions.composing = anchor
    } else {
      discussions.start(anchor)
      if discussions.composing == anchor, hasPicture {
        discussions.prepareSnapshot(picture.pair?.new ?? picture.pair?.old)
        if point != nil { revealImagePoint() }
      }
    }
  }

  func nextReply() {
    guard !discussions.hasText,
      let next = discussions.threads.last(where: { discussions.unread.contains($0.id) })
    else { return }
    discussions.showClosed = false
    discussions.filter = .all
    discussions.visible = true
    openThread(next)
  }

  func openThread(_ thread: ReviewThread) {
    picture.placing = false
    discussions.show(thread)
    guard discussions.selected == thread.id, !busy,
      let index = files.firstIndex(where: { $0.path == thread.anchor.path })
    else { return }
    if index == selection && pending == nil && selectedFolder == nil {
      jumpToComment(thread.anchor)
    } else {
      select(index)
    }
  }

  func jumpToComment(_ anchor: ReviewAnchor) {
    if anchor.imagePoint != nil {
      picture.hidePins = false
      revealImagePoint()
      return
    }
    guard anchor.line != nil, anchor.version == currentVersion, pending == nil else { return }
    guard anchor.path == current?.path else { return }
    if let thread = discussions.active, thread.anchor == anchor,
      anchor.matchedSpan(in: patch) != nil
    {
      if discussions.hasText {
        discussions.show(thread, inPlace: true)
      } else {
        discussions.focusCode(thread)
      }
    }
    let expected = revision
    let focused = discussions.focusedThread
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, revision == expected, discussions.focusedThread == focused,
        let canvas = navigator.canvas, let scroll = canvas.enclosingScrollView as? CodeScroll
      else { return }
      scroll.layoutSubtreeIfNeeded()
      if !canvas.showComment(anchor) {
        discussions.notice =
          String(localized: "Строка изменилась или скрыта. Нажмите ⌘R или увеличьте число строк вокруг изменений в меню «…».")
      }
    }
  }

  func revealImagePoint() {
    guard imageMode == .wipe, let pair = picture.pair, pair.both, let new = pair.new,
      let anchor = discussions.panelAnchor ?? discussions.panelThread?.anchor,
      matchesCurrentImage(anchor), let point = anchor.imagePoint,
      let position = new.position(
        of: point, in: CGSize(width: new.image.width, height: new.image.height))
    else { return }
    let fraction = position.x / CGFloat(pair.width)
    if fraction < dividerPosition + 0.04 { dividerPosition = max(0, fraction - 0.07) }
  }
}
