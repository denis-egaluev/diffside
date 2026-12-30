import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
  func editor(_ w: NSWindow) async throws {
    if !m.oneSided && !m.hasPicture {
      try await checkComparisonPicker(in: w, review: m, count: 2)
    }
    func sidebar(in view: NSView) -> NSTableView? {
      if let table = view as? NSTableView, table.tableColumns.first?.identifier.rawValue == "file" {
        return table
      }
      for child in view.subviews { if let table = sidebar(in: child) { return table } }
      return nil
    }
    guard let table = sidebar(in: w.contentView!), let first = m.visible.first,
      let row = m.rows.firstIndex(where: { $0.index == first })
    else { throw Problem("File table missing") }
    try check(
      table.numberOfRows == m.rows.count && table.selectedRow == row,
      "initial native table selection")
    try check(table.tableColumns[0].width > 160, "sidebar width")
    let editing = (w.firstResponder as? NSTextView)?.isEditable ?? false
    try check(!editing, "first responder is search field")
    m.searchFiles()
    try await waitFor { (w.firstResponder as? NSTextView)?.isEditable == true }
    print("List focused on launch, file search command moved focus into the field")
    w.makeFirstResponder(nil)
    if let repo = m.repo, let diff = m.diff, let start = m.selection, m.visible.count >= 3 {
      let next = m.visible[1]
      let last = m.visible[2]
      let canvas = m.navigator.canvas
      let previous = m.revision
      guard let target = m.rows.firstIndex(where: { $0.index == next }) else {
        throw Problem("Missing row")
      }
      table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
      try check(
        m.revision > previous && m.selection == next && m.preview != nil && m.pending == nil,
        "prepared file shown immediately")
      try await waitFor { m.navigator.canvas?.drawnRevision == m.revision }
      try check(canvas === m.navigator.canvas, "editor retained")
      m.advance(-1)
      try await waitFor { m.selection == start && m.navigator.canvas?.drawnRevision == m.revision }
      try check(table.selectedRow == row, "key navigation follows selected file")
      let before = m.preview?.patch
      m.context(10)
      m.advance(1)
      m.advance(1)
      try check(m.highlighted == last && m.pending == last, "rapid navigation")
      try check(
        m.selection == start && m.preview?.patch == before && before != nil,
        "cold switch retains file and header")
      m.mark()
      try check(m.reviewed.isEmpty, "no marking a pending file")
      try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
      let expected = try await Task.detached {
        try repo.preview(diff.files[last], in: diff, context: 10, ignore: false)
      }.value
      try check(
        m.selection == last && m.preview?.patch == expected.patch,
        "latest selection and context win")
      m.select(start)
      m.context(3)
      try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
      try check(m.selection == start && m.preview?.patch == before, "restored original context")
      if let folder = m.rows.first(where: { $0.folder != nil }) {
        m.context(10)
        m.select(next)
        try check(m.pending == next, "cold selection in progress")
        m.chooseRow(folder)
        await pause(250)
        try check(
          m.selectedFolder == folder.path && m.pending == nil && m.selection == start
            && m.preview?.patch == before, "folder cancels late file result")
        m.context(3)
        try await waitFor { m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision }
        try check(
          m.selectedFolder == folder.path && m.selection == start,
          "folder retained across context switch")
        m.chooseRow(m.rows[row])
      }
      print(
        "Warm navigation, editor reuse, cold switch, context invalidation and rapid navigation passed"
      )
    }
    let n = m.revision
    m.mark()
    try check(m.viewed, "viewed")
    if let current = m.current, let index = m.selection {
      let folders = m.rows.filter { $0.folder != nil && current.path.hasPrefix($0.path) }
      if let parent = folders.last {
        let count = m.files.filter { $0.path.hasPrefix(parent.path) }.count
        let view = m.navigator.canvas
        try check(m.navigateFolder(expand: false), "collapse parent")
        try await waitFor {
          table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
        }
        try check(!m.expanded(parent.path) && !m.visible.contains(index), "hidden file")
        try check(
          m.progressByFolder[parent.path]?.viewed == 1
            && m.progressByFolder[parent.path]?.total == count, "parent count")
        try await capture("collapsed", w)
        m.mark()
        try check(m.progressByFolder[parent.path]?.viewed == 0, "unmark while folded")
        m.mark()
        try check(
          folders.allSatisfy { m.progressByFolder[$0.path]?.viewed == 1 }, "ancestor progress")
        if folders.count > 1 {
          try check(m.navigateFolder(expand: false), "collapse ancestor")
          try check(!m.expanded(folders[folders.count - 2].path), "nearest visible ancestor")
          try check(
            m.navigateFolder(expand: true) && !m.expanded(parent.path), "restore nested fold")
        }
        if m.selectedFolder != parent.path {
          try check(
            m.navigateFolder(expand: true) && m.selectedFolder == parent.path,
            "enter first child folder")
        }
        try check(
          m.navigateFolder(expand: true) && m.visible.contains(index), "expand current folder")
        try await waitFor { table.selectedRow == m.selectedFolderRow }
        try check(m.selectedFolder == parent.path && m.highlighted == nil, "folder stays selected")
        try check(m.toggleSelectedFolder() && !m.expanded(parent.path), "Return closes folder")
        try await waitFor { table.numberOfRows == m.rows.count }
        try check(m.toggleSelectedFolder() && m.expanded(parent.path), "Return opens folder")
        try await waitFor {
          table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
        }
        if let other = m.rows.firstIndex(where: {
          $0.folder != nil && !current.path.hasPrefix($0.path)
        }) {
          let path = m.rows[other].path
          table.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
          try check(
            m.selectedFolder == path && m.expanded(path),
            "unrelated folder can be selected without folding")
          try check(
            m.selection == index && m.current?.path == current.path && m.navigator.canvas === view,
            "folder leaves editor untouched")
          try check(
            m.navigateFolder(expand: false) && !m.expanded(path), "collapse selected folder")
          // Observe the collapsed rows before expanding to the same size as before.
          try await waitFor { table.numberOfRows == m.rows.count }
          try check(m.navigateFolder(expand: true) && m.expanded(path), "reopen selected folder")
          try await waitFor {
            table.numberOfRows == m.rows.count && table.selectedRow == m.selectedFolderRow
          }
          try await capture("selected-folder", w)
        }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try await waitFor { table.selectedRow == row && m.selectedFolder == nil }
        try check(m.navigator.canvas === view && m.revision == n, "retained preview")
        m.reviewFilter = .unreviewed
        try check(
          m.progressByFolder[parent.path]?.viewed == 1
            && m.progressByFolder[parent.path]?.total == count, "unfiltered denominator")
        m.reviewFilter = .all
        m.filter = (current.path as NSString).lastPathComponent.uppercased()
        try check(m.visible == [index], "file search ignores case")
        try check(
          m.navigateFolder(expand: false) && !m.visible.contains(index), "fold search result")
        try check(
          m.count(for: .all) == 1 && m.count(for: .unreviewed) == 0,
          "filter counts include folded search results")
        m.filter = ""
        try check(m.visible.contains(index), "normal tree unaffected by search")
        m.prefs.tree = false
        m.rebuildList()
        try check(!m.navigateFolder(expand: false), "flat list ignores arrows")
        m.prefs.tree = true
        m.rebuildList()
        try await waitFor { table.selectedRow == row }
        print("Nested folder counts, collapse, expansion, review, filters and list mode passed")
      }
    }
    m.setSplit(true)
    try await waitFor { m.revision > n }
    try await capture("split", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "split alignment")
    // The Article fixture has both additions and deletions. The final 14 points
    // hold the status or checkmark. The surrounding row isn't in the cell bitmap.
    func matchesFileStatus(_ pixels: NSBitmapImageRep, scale: CGFloat, reviewed: Bool) -> Bool {
      let end = pixels.pixelsWide
      let status = end - Int(14 * scale)
      var plus = false, minus = false
      var countAlpha: CGFloat = 0, markAlpha: CGFloat = 0
      for x in max(0, end - Int(56 * scale))..<end {
        for y in 0..<pixels.pixelsHigh {
          guard let color = pixels.colorAt(x: x, y: y), color.alphaComponent > 0.1 else { continue }
          let (r, g, b) = (color.redComponent, color.greenComponent, color.blueComponent)
          if reviewed && max(r, g, b) - min(r, g, b) > 0.1 { return false }
          if x < status {
            plus = plus || g > r + 0.2
            minus = minus || r > g + 0.2
            countAlpha = max(countAlpha, color.alphaComponent)
          } else {
            markAlpha = max(markAlpha, color.alphaComponent)
          }
        }
      }
      if !reviewed { return plus && minus && markAlpha > 0.1 }
      guard countAlpha > 0.1, markAlpha > 0.1 else { return false }
      return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        || (max(countAlpha, markAlpha) < 0.5 && abs(countAlpha - markAlpha) < 0.1)
    }

    func matchingPixels(_ pixels: NSBitmapImageRep, width: CGFloat, item: FileRow, active: Bool) -> Int {
      let folder = item.folder != nil
      let scale = CGFloat(pixels.pixelsWide) / width
      let reviewed = item.index.map(m.reviewed.contains) ?? false
      if !folder && !active && !matchesFileStatus(pixels, scale: scale, reviewed: reviewed) { return 0 }
      let opacity: CGFloat = reviewed && !active ? 0.5 : 1
      let start = CGFloat(item.level * 14 + 19)
      // Sample only the symbol. Text, disclosure and the accent-colored row are separate.
      let end = min(Int((start + 15) * scale), pixels.pixelsWide)
      var count = 0
      for x in Int(start * scale)..<end {
        for y in 0..<pixels.pixelsHigh {
          guard let color = pixels.colorAt(x: x, y: y) else { continue }
          if color.alphaComponent > opacity + 0.05 { return 0 }
          guard color.alphaComponent > opacity - 0.1 else { continue }
          let (r, g, b) = (color.redComponent, color.greenComponent, color.blueComponent)
          let white = min(r, g, b) > 0.94
          let cyan = r < 0.5 && g > 0.8 && b > 0.94
          let orange = r > 0.8 && g > 0.4 && g < 0.65 && b < 0.45
          if active ? white : (folder ? cyan : orange) { count += 1 }
        }
      }
      return count
    }

    func checkIcon(_ index: Int, active: Bool, line: Int = #line) async throws {
      let item = m.rows[index]
      guard item.folder != nil || item.path.hasSuffix(".swift") else {
        throw Problem("Expected a Swift file or folder for the sidebar color check")
      }
      // AppKit can update the row before SwiftUI has drawn its symbol. Check the
      // focus and the pixels together, including after a test host activation.
      var matches = 0
      var consecutive = 0
      var restored = false
      for _ in 0..<50 {
        if active && (!NSApp.isActive || !w.isKeyWindow) && !restored {
          restored = true
          try await activateTestHost()
          w.makeKeyAndOrderFront(nil)
        }
        let focused = w.isKeyWindow && w.firstResponder === table
        if NSApp.isActive, focused == active, table.selectedRow == index,
          table.rowView(atRow: index, makeIfNecessary: false)?.isEmphasized == active,
          let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false),
          cell.bounds.width > 0, let pixels = cell.bitmapImageRepForCachingDisplay(in: cell.bounds)
        {
          cell.layoutSubtreeIfNeeded()
          cell.displayIfNeeded()
          cell.cacheDisplay(in: cell.bounds, to: pixels)
          let count = matchingPixels(pixels, width: cell.bounds.width, item: item, active: active)
          matches = count
          consecutive = count > 3 ? consecutive + 1 : 0
          if consecutive == 2 {
            print("Sidebar icon", item.path, "active", active, "matching pixels", count)
            return
          }
        } else {
          consecutive = 0
        }
        await pause(40)
      }
      _ = try? await snap("sidebar-icon-failure", w, delay: 0)
      throw Problem(
        "Sidebar icon at line \(line): \(item.path), expected active=\(active), matches=\(matches), "
          + "app=\(NSApp.isActive), key=\(w.isKeyWindow), table=\(w.firstResponder === table), "
          + "row=\(table.selectedRow), expected=\(index)")
    }

    try await activateTestHost()
    w.makeKeyAndOrderFront(nil)
    try await waitFor { NSApp.isActive && w.isKeyWindow }
    try check(w.makeFirstResponder(table), "focus the file tree")
    try await checkIcon(row, active: true)
    w.makeFirstResponder(nil)
    try await checkIcon(row, active: false)
    m.mark()
    try check(!m.viewed, "cleared review mark")
    try await checkIcon(row, active: false)
    m.mark()
    try check(m.viewed, "restored review mark")
    try await checkIcon(row, active: false)
    w.makeFirstResponder(table)
    try await checkIcon(row, active: true)
    let folderRow = m.rows.firstIndex { $0.folder != nil }
    let monitor = ThemeMonitor.shared
    if let menu = NSApp.mainMenu?.items.first?.submenu,
      let idx = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
    {
      menu.performActionForItem(at: idx)
      try await waitFor {
        NSApp.keyWindow != nil && NSApp.keyWindow !== w
      }
      if let panel = NSApp.keyWindow {
        try await checkIcon(row, active: false)
        if let folderRow {
          table.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
          try await checkIcon(folderRow, active: false)
        }
        let items = panel.toolbar?.items ?? []
        print("Settings tabs", items.map(\.label))
        try check(
          items.map(\.label) == (english ? ["General", "Appearance", "Integrations"] : ["Основные", "Оформление", "Интеграции"]), "settings sections")
        // macOS restores the last active pane, including across launches.
        func choosePane(_ tab: NSToolbarItem) async throws {
          guard let action = tab.action, NSApp.sendAction(action, to: tab.target, from: tab)
          else { throw Problem("Settings pane unavailable") }
          try await waitFor {
            panel.toolbar?.selectedItemIdentifier == tab.itemIdentifier || panel.title == tab.label
          }
          try check(
            panel.titleVisibility == .hidden || panel.title == (english ? "Diffside Settings" : "Настройки Diffside"),
            "stable settings title")
        }
        try await choosePane(items[0])
        try await capture("overview", panel)
        try await choosePane(items[2])
        try await capture("integrations", panel, delay: 920)
        try await choosePane(items[1])
        try await waitFor { !monitor.catalog.isEmpty }
        try await capture("preferences", panel)
        monitor.setThemeSync(false)
        monitor.setFontSync(false, scheme: .dark)
        monitor.choices.mode = 0
        await pause(500)
        try await capture("manual", panel)
        try check(
          monitor.catalog.contains(where: { $0.dark })
            && monitor.catalog.contains(where: { !$0.dark }), "theme choices")
        monitor.choices = StyleChoices()
        panel.close()
        try await activateTestHost()
        w.makeKeyAndOrderFront(nil)
        try await waitFor { NSApp.isActive && w.isKeyWindow && w.firstResponder === table }
        if let folderRow {
          try await checkIcon(folderRow, active: true)
          w.makeFirstResponder(nil)
          try await checkIcon(folderRow, active: false)
          w.makeFirstResponder(table)
          try await checkIcon(folderRow, active: true)
          table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          try await checkIcon(row, active: true)
        }
      }
    } else {
      throw Problem("Settings command unavailable")
    }
    try await checkAppearance(m, w)
    await monitor.refresh()
    monitor.setThemeSync(false)
    monitor.choices.mode = 1
    let n2 = m.revision
    m.advance(1)
    try await waitFor { m.revision > n2 && m.navigator.canvas != nil }
    try await waitFor { w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua }
    w.setContentSize(NSSize(width: 1100, height: 680))
    w.center()
    try await capture("light", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "compact layout")
    w.setContentSize(NSSize(width: 930, height: 590))
    try await capture("compact", w)
    try check((m.navigator.canvas?.alignmentError ?? 200) < 1, "minimum window alignment")
    w.setContentSize(NSSize(width: 1100, height: 680))
    m.find()
    m.navigator.query = "let"
    try await capture("find", w)
    m.closeFind()
    m.showBranch = .target
    await pause(400)
    m.showBranch = nil
    let n3 = m.revision
    m.advance(-1)
    try await waitFor { m.revision > n3 }
    let n4 = m.revision
    m.refresh()
    try await waitFor { m.revision > n4 && !m.busy }
    try check(m.viewed, "persistent viewed flag")
    try check(m.includesLocal && m.includesCommits && !m.hasFileFilters, "no active filters")
    m.chooseReviewFilter(.unreviewed)
    try check(m.hasFileFilters && !m.hasSourceFilter, "unreviewed filter keeps both sources")
    try await waitFor { m.pending == nil }
    guard let path = m.current?.path, let next = m.visible.first else {
      throw Problem("Missing unreviewed file")
    }
    try check(m.selection == next && !m.viewed, "filter selects the first remaining file")
    let query = (path as NSString).lastPathComponent
    m.filter = query
    let n5 = m.revision
    m.setScope(.branch)
    try await waitFor { m.revision > n5 }
    try check(m.includesCommits && !m.includesLocal && m.diff?.working == false, "commits only")
    try check(
      m.reviewFilter == .unreviewed && m.filter == query && m.hasSourceFilter,
      "filters compose with search")
    try check(
      m.current?.path == path && m.count(for: .unreviewed) == 1, "source retains matching file")
    m.setScope(.branch)
    try check(m.scope == .branch && !m.busy, "reselecting the same source does not reload")
    m.resetFileFilters()
    try check(
      !m.hasFileFilters && m.scope == .branch && m.filter == query && m.current?.path == path
        && !m.busy && m.pending == nil,
      "filter reset preserves source, search and file")
    m.filter = ""
    let n6 = m.revision
    if let commit = m.diff?.commits.first?.ref {
      m.chooseRef(commit, for: .commit)
      try await waitFor { m.revision > n6 }
      try check(m.diff?.end == commit && !m.hasFileFilters, "commit picker")
      m.setScope(.all)
      try check(!m.canChooseScope && m.scope == .branch && !m.busy, "single commit locks the source")
      m.chooseReviewFilter(.unreviewed)
      m.resetFileFilters()
      try check(m.commit == commit && !m.hasFileFilters && !m.busy, "reset keeps selected commit")
      m.chooseRef("", for: .commit)
      try await waitFor { !m.busy && m.pending == nil }
      try check(m.canChooseScope && m.scope == .branch, "restore commits only after one commit")
    }
    m.setScope(.all)
    try await waitFor { !m.busy }
    try check(
      m.commit.isEmpty && m.includesLocal && m.includesCommits && m.diff?.working == true,
      "both sources again")
    if let commit = m.diff?.commits.first?.ref {
      m.chooseRef(commit, for: .commit)
      try await waitFor { !m.busy }
      try check(
        !m.includesLocal && m.includesCommits && m.diff?.working == false,
        "single commit excludes local changes")
      m.chooseRef("", for: .commit)
      try await waitFor { !m.busy }
      try check(m.includesLocal && m.includesCommits, "restore sources after one commit")
    }
    let prior = m.current?.path
    m.setScope(.local)
    try await waitFor { !m.busy }
    try check(m.includesLocal && !m.includesCommits && m.diff?.working == true, "local only")
    m.chooseReviewFilter(.unreviewed)
    m.chooseReviewFilter(.all)
    try check(
      !m.busy && !m.hasFileFilters && m.scope == .local, "clearing review state keeps local scope")
    print("Comparison sources and single commit passed")
    try await capture("local", w)
    let empty = m.files.isEmpty
    if empty { try check(!m.allReviewed, "empty comparison is not complete") }
    m.setScope(.all)
    try await waitFor { !m.busy && m.pending == nil }
    try check(m.scope == .all && !m.hasFileFilters, "restore both sources")
    if empty { try check(m.current?.path == prior, "empty local result keeps last file") }
    print("Combined file filters, reset, search and selection passed")
    for i in m.files.indices where !m.reviewed.contains(i) {
      try check(!m.allReviewed, "remaining files keep the progress bar")
      m.select(i)
      try await waitFor { m.selection == i && m.pending == nil }
      m.mark()
    }
    try check(m.allReviewed, "last mark completes the comparison")
    try await capture("completed", w)
    m.reviewFilter = .unreviewed
    try check(m.rows.isEmpty && m.allReviewed, "hidden reviewed files still count")
    m.mark()
    try check(!m.allReviewed && m.visible.count == 1, "removing a mark restores progress")
    try await capture("reopened", w)
    print("Review completion, filtering and reopening passed")
    monitor.choices = StyleChoices()
  }
}
