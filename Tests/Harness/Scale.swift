import DiffsideCore
import AppKit

@MainActor
func runScale() async {
  let m = Review.shared
  m.showingWelcome = false
  let env = ProcessInfo.processInfo.environment
  let full = env["FULL_RUN"] == "1"
  func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
  func peak() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss) / 1_048_576
  }
  func expect(_ ok: Bool, _ why: String) throws { if !ok { throw Problem(why) } }
  func wait(_ label: String, _ predicate: () -> Bool) async throws {
    let end = now() + 20000
    while !predicate() {
      if now() > end {
        throw Problem("Timeout: \(label) \(m.problem ?? "") \(m.preview?.note ?? "")")
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
  func ready(_ index: Int) -> Bool {
    m.selection == index && m.pending == nil && m.navigator.canvas?.drawnRevision == m.revision
  }
  func show(_ index: Int) async throws {
    m.select(index)
    try await wait("render \(index)") { ready(index) }
  }
  func scroll() throws -> CodeScroll {
    guard let view = m.navigator.canvas?.enclosingScrollView as? CodeScroll else {
      throw Problem("Missing editor")
    }
    return view
  }
  func move(_ y: CGFloat, x: CGFloat = 0) throws {
    let v = try scroll()
    v.contentView.scroll(to: NSPoint(x: x, y: y))
    v.reflectScrolledClipView(v.contentView)
    try at(y, x: x)
  }
  func at(_ y: CGFloat, x: CGFloat = 0) throws {
    let point = try scroll().contentView.bounds.origin
    try expect(
      abs(point.y - y) < 1 && abs(point.x - x) < 1,
      "Expected \(x)/\(y), got \(point) at \(m.current?.path ?? "")")
  }
  func changed(_ action: () -> Void) async throws {
    let rev = m.revision
    action()
    try await wait("layout change") {
      m.revision > rev && m.navigator.canvas?.drawnRevision == m.revision
    }
  }
  func summary(_ label: String, _ samples: [Double]) {
    let times = samples.sorted()
    print(
      label, samples.count, "p50", Int(times[(times.count - 1) / 2]), "p95",
      Int(times[(times.count - 1) * 95 / 100]), "max", Int(times.last!), "ms, peak RSS", peak(),
      "MiB")
  }
  do {
    let start = now()
    try await wait("initial diff") { m.navigator.canvas?.drawnRevision == m.revision && !m.busy }
    let indices = m.visible.filter { m.files[$0].path.hasPrefix("Feature") }
    print(
      "first draw from app delegate", Int(now() - start), "ms", m.files.count, m.totals, "peak MiB",
      peak())
    try expect(indices.count == 1000 && m.files.count == 1004, "Wrong scale fixture")
    try expect(m.totals.added == 106121 && m.totals.removed == 64000, "Wrong totals")
    try await Task.sleep(for: .milliseconds(250))
    try move(1723)
    let unchanged = m.revision
    let polling = now()
    await m.checkForChanges()
    try expect(m.revision == unchanged && m.refreshIssue == nil, "stable background refresh")
    try at(1723)
    print("Background check on unchanged diff", Int(now() - polling), "ms, same editor revision")
    var times = [Double]()
    var instant = 0
    var blank = 0
    for (n, i) in indices.prefix(full ? 1000 : 61).enumerated() where n > 0 {
      let started = now()
      m.select(i)
      if m.pending == nil { instant += 1 }
      if m.preview == nil { blank += 1 }
      try await wait("file \(i)") { ready(i) }
      times.append(now() - started)
      try expect(
        m.patch.rows.count == 257 && m.preview?.patch.contains("+let source\(n)Line3 = ") == true,
        "Incorrect file \(i)")
      try expect(m.cacheCost <= PreviewCache.budget && m.cachedCount <= 512, "cache overflow")
      if n == 1 {
        try at(0)
        try move(589)
      }
      if n == 60 || n % 250 == 0 { summary("sequential", times) }
    }
    summary("total", times)
    print("Blank previews on selection", blank)
    try expect(blank == 0, "blank view")
    print("cache hits", instant, "retained", m.cachedCount, m.cacheCost, "bytes")
    var jumps = [Double]()
    for k in 1...24 {
      let i = indices[(k * 163) % indices.count]
      let started = now()
      try await show(i)
      jumps.append(now() - started)
    }
    summary("random", jumps)
    try await show(indices[0])
    try at(1723)
    try await show(indices[1])
    try at(589)
    try await show(indices[2])
    try at(0)
    try await show(indices[0])
    try at(1723)
    let binary = m.files.firstIndex { $0.path == "Binary.bin" }!
    m.select(binary)
    try await wait("binary") { m.selection == binary && m.preview?.note != nil }
    try await Task.sleep(for: .milliseconds(75))
    try await show(indices[1])
    try at(589)
    try await changed { m.setSplit(true) }
    try move(1373)
    try await show(indices[0])
    try await show(indices[1])
    try at(1373)
    try await changed { m.setSplit(false) }
    let wide = m.files.firstIndex { $0.path == "Wide.txt" }!
    m.prefs.wrap = false
    try await show(wide)
    try move(617, x: 305)
    try await show(indices[2])
    try at(0)
    try await show(wide)
    try at(617, x: 305)
    try await changed { m.refresh() }
    try at(617, x: 305)
    m.prefs.wrap = true
    try await show(indices[0])
    m.navigator.query = "feature"
    try await Task.sleep(for: .milliseconds(100))
    try move(2155)
    try await show(indices[1])
    try await show(indices[0])
    try await Task.sleep(for: .milliseconds(100))
    try at(2155)
    m.navigator.query = ""
    print("Scroll checks passed, including binary, split, search, horizontal and reload")
    for n in 0..<500 { m.select(indices[(n * 37) % indices.count]) }
    try await wait("burst navigation") { ready(indices[(499 * 37) % indices.count]) }
    try expect(m.preview?.patch.contains("+let source463Line3 = ") == true, "Latest file wins")
    print("Rapid navigation passed")
    m.filter = "Source0678"
    try expect(m.visible == [indices[678]], "filter on large list")
    m.advance(1)
    try await wait("filtered file") { ready(indices[678]) }
    try move(833)
    m.mark()
    m.chooseReviewFilter(.unreviewed)
    try expect(m.visible.isEmpty && m.count(for: .all) == 1, "reviewed search result is hidden")
    m.clearFilter()
    try expect(m.visible.count == 1004, "restored list")
    try await show(indices[88])
    try await show(indices[678])
    try at(833)
    m.mark()
    try expect(!m.viewed, "unmark after navigation")
    print("Filter, marks and position after list rebuild passed")
    if full {
      let large = m.files.firstIndex { $0.path == "Large.swift" }!
      let started = now()
      try await show(large)
      print("Large file", m.patch.rows.count, "rows", Int(now() - started), "ms", peak(), "MiB")
      try expect(m.patch.rows.count == 12001, "large text")
      var searchTimes = [Double]()
      for query in ["l", "la", "largeLine1", "largeLine11999"] {
        let start = now()
        m.navigator.query = query
        searchTimes.append(now() - start)
      }
      try await wait("latest large search") { m.navigator.total == 1 && m.navigator.match == 1 }
      let startedSearch = now()
      m.navigator.query = "largeLine"
      searchTimes.append(now() - startedSearch)
      try await wait("all matches") { m.navigator.total == 12000 }
      print("Large file match count ready", Int(now() - startedSearch), "ms")
      let cleared = now()
      m.navigator.query = ""
      searchTimes.append(now() - cleared)
      try expect(m.navigator.total == 0, "clear large search")
      summary("search input on main thread", searchTimes)
      m.navigator.query = "largeLine"
      try await show(indices[0])
      try await wait("discard stale matches") { m.navigator.total == 0 }
      m.navigator.query = ""
      let huge = m.files.firstIndex { $0.path == "OverLimit.txt" }!
      m.select(huge)
      try await wait("size guard") { m.selection == huge && m.preview?.note != nil }
      try await show(indices[0])
      try at(2155)
      m.filter = "Source0000"
      m.chooseReviewFilter(.unreviewed)
      try await changed { m.setScope(.branch) }
      try expect(m.visible == [indices[0]] && m.hasSourceFilter && m.reviewFilter == .unreviewed, "combined filters")
      try at(2155)
      let beforeReset = m.revision
      m.chooseReviewFilter(.all)
      try expect(
        !m.hasFileFilters && m.scope == .branch && m.filter == "Source0000"
          && m.visible == [indices[0]] && !m.busy && m.revision == beforeReset && ready(indices[0]),
        "reset preserves the comparison, file search and rendered preview")
      try at(2155)
      try await changed { m.setScope(.all) }
      try expect(m.visible == [indices[0]] && !m.hasSourceFilter, "restore both sources with search")
      try at(2155)
      var filterTimes = [Double]()
      for query in ["S", "Sou", "Source00", "Source0000", "Source", ""] {
        let start = now()
        m.filter = query
        filterTimes.append(now() - start)
      }
      try await wait("cleared filter") { m.visible.count == 1004 && ready(indices[0]) }
      summary("file filter", filterTimes)
      print("Combined filters and scroll restoration passed. Peak app RSS", peak(), "MiB")
    }
    print("Scale checks passed")
    exit(0)
  } catch {
    print("Scale error", error.localizedDescription)
    exit(1)
  }
}
