import DiffsideReview
import DiffsideCore
import AppKit
import SwiftUI

final class CodeCanvas: NSView {
  override var isFlipped: Bool { true }
  private var panes = [CodePane]()
  private var patch = Patch("", split: false)
  private var colors = CodePalette(theme: EditorTheme(name: "Diffside", dark: false), zoom: 0)
  private var fontSize: CGFloat = 13
  private var wrap = true
  private var numberWidth: CGFloat = 40
  var hoveredRange: ReviewAnchor? {
    didSet { if oldValue != hoveredRange { needsDisplay = true } }
  }

  private func rangeMark(_ key: LineKey) -> InlineLayout.RangeMark? {
    guard let anchor = hoveredRange, let last = anchor.line else {
      return discussions.highlights[key]
    }
    let first = anchor.startLine ?? last
    guard key.old == (anchor.side == .old), (first...last).contains(key.number) else { return nil }
    return InlineLayout.RangeMark(
      writing: true, open: true, first: first == key.number, last: last == key.number)
  }

  private var block: CGFloat = 0
  private var gutter: CGFloat = 0
  private(set) var positions = [CGFloat]()
  private var matches = [TextMatch]()
  private var searchTask: Task<Void, Never>?
  private weak var navigator: Navigator?
  private weak var model: Review?
  private var scrollID = 0
  let discussions = InlineLayout()
  private let commentWidth: CGFloat = 20
  private var tracking: NSTrackingArea?
  private var hovered: LineKey?
  private var hoveredRow: Int?
  private struct Drag {
    let first: Int
    var last: Int
    let old: Bool
    let extending: Bool
    let bounds: ClosedRange<Int>
    var rows: ClosedRange<Int> { min(first, last)...max(first, last) }
  }
  private var drag: Drag?
  private var destination: LineSpan?
  private var markers = [LineKey: ReviewThread]()
  #if UI_TEST
    var configuredRevision = -1
    var drawnRevision = -1
    var renderedFonts: [NSFont] {
      panes.compactMap { pane in
        guard let i = patch.rows.firstIndex(where: { $0.first?.kind != .hunk }),
          pane.ranges.indices.contains(i)
        else { return nil }
        return pane.storage.attribute(.font, at: pane.ranges[i].location, effectiveRange: nil)
          as? NSFont
      }
    }
    var renderedBackground: NSColor { colors.paper }
  #endif
  var alignmentError: CGFloat {
    guard panes.count == 2 else { return 0 }
    return zip(panes[0].positions(), panes[1].positions()).map { abs($0 - $1) }.max() ?? 0
  }

  private func row(at y: CGFloat) -> Int {
    var low = 0
    var high = patch.rows.count
    while low < high {
      let mid = low + (high - low) / 2
      if positions[mid + 1] <= y { low = mid + 1 } else { high = mid }
    }
    return min(low, max(0, patch.rows.count - 1))
  }

  func bookmark(at point: NSPoint) -> ReadingPosition? {
    guard !patch.rows.isEmpty, positions.count == patch.rows.count + 1 else { return nil }
    let i = row(at: max(0, point.y))
    let line = patch.rows[i]
    return ReadingPosition(
      row: i, old: line.first?.old, new: line.last?.new,
      offset: max(0, point.y - positions[i]), x: max(0, point.x))
  }

  func origin(for mark: ReadingPosition) -> NSPoint {
    guard !patch.rows.isEmpty, positions.count == patch.rows.count + 1 else { return .zero }
    var i = max(0, min(mark.row, patch.rows.count - 1))
    if let number = mark.new, patch.rows[i].last?.new != number {
      i = patch.rows.firstIndex { $0.last?.new == number } ?? i
    } else if mark.new == nil, let number = mark.old, patch.rows[i].first?.old != number {
      i = patch.rows.firstIndex { $0.first?.old == number } ?? i
    }
    let offset = min(mark.offset, max(0, positions[i + 1] - positions[i] - 1))
    return NSPoint(x: mark.x, y: positions[i] + offset)
  }

  func configure(_ review: Review, palette: CodePalette, restyle: Bool, restoring: Bool) {
    let selections = restyle ? panes.map { $0.view.selectedRange() } : []
    let activeMatch = restyle ? review.navigator.match : 0
    model = review
    #if UI_TEST
      configuredRevision = review.revision
    #endif
    patch = review.patch
    colors = palette
    fontSize = colors.font().pointSize
    wrap = review.prefs.wrap
    scrollID += 1
    positions = []
    searchTask?.cancel()
    matches = []
    navigator = review.navigator
    navigator?.canvas = self
    let count = patch.rows.first?.count ?? 1
    let digits = String(repeating: "0", count: max(2, String(patch.maxNumber).count)) as NSString
    numberWidth = ceil(digits.size(withAttributes: [.font: colors.font(adjust: -1)]).width + 16)
    hovered = nil
    hoveredRow = nil
    drag = nil
    destination = nil
    gutter = commentWidth + numberWidth * (count == 1 ? 2 : 1) + 24
    while panes.count > count { panes.removeLast().view.removeFromSuperview() }
    while panes.count < count {
      let pane = CodePane()
      addSubview(pane.view, positioned: .below, relativeTo: nil)
      panes.append(pane)
    }
    for (column, pane) in panes.enumerated() {
      pane.view.setSelectedRange(NSRange(location: 0, length: 0))
      pane.fill(patch.rows.map { $0[column] }, size: fontSize, palette: colors)
      pane.view.setAccessibilityLabel(
        count == 1 ? String(localized: "Изменения в файле") : column == 0 ? String(localized: "До изменений") : String(localized: "После изменений"))
      if selections.indices.contains(column), NSMaxRange(selections[column]) <= pane.storage.length
      {
        pane.view.setSelectedRange(selections[column])
      }
    }
    if !review.navigator.query.isEmpty {
      let revision = review.revision
      Task { @MainActor [weak self] in
        guard let self, let nav = self.navigator, nav.canvas === self,
          self.model?.revision == revision
        else { return }
        self.search(nav.query, restoring: activeMatch, keepPosition: restoring)
      }
    }
  }
  func arrange(width: CGFloat) {
    if panes.isEmpty { return }
    block = floor(width / CGFloat(panes.count))
    var textWidth = max(40, block - gutter - 10)
    for pane in panes {
      pane.clearPadding()
      pane.prepare(wrap ? textWidth : 5_000_000)
      if !wrap {
        textWidth = max(textWidth, ceil(pane.layout.usedRect(for: pane.container).width) + 4)
      }
    }
    if !wrap {
      block = textWidth + gutter + 10
      for pane in panes { pane.prepare(textWidth) }
    }
    if panes.count == 2 {
      let a = panes[0].positions()
      let b = panes[1].positions()
      for i in patch.rows.indices {
        let d = (a[i + 1] - a[i]) - (b[i + 1] - b[i])
        if abs(d) > 0.01 { panes[d > 0 ? 1 : 0].padding[i] = abs(d) }
      }
    }
    if let model {
      discussions.arrange(
        in: self, board: model.discussions, patch: patch, width: width, dark: colors.dark)
      for (row, gap) in discussions.gaps {
        for pane in panes { pane.padding[row, default: 0] += gap }
      }
    }
    for pane in panes where !pane.padding.isEmpty { pane.pad(pane.padding) }
    positions = panes[0].positions()
    let h = ceil(positions.last ?? 0) + 4
    for (i, pane) in panes.enumerated() {
      pane.view.frame = NSRect(x: CGFloat(i) * block + gutter, y: 0, width: textWidth, height: h)
    }
    setFrameSize(NSSize(width: max(width, block * CGFloat(panes.count)), height: h))
    discussions.place(positions: positions, x: visibleRect.minX)
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    guard positions.count == patch.rows.count + 1 else { return }
    #if UI_TEST
      drawnRevision = configuredRevision
    #endif
    let font = colors.font(adjust: -1)
    let signFont = colors.font()
    for row in row(at: dirtyRect.minY)..<patch.rows.count {
      if positions[row] > dirtyRect.maxY { break }
      let y = positions[row]
      let h = positions[row + 1] - y - (discussions.gaps[row] ?? 0)
      if let gap = discussions.gaps[row], gap > 0 {
        for (i, cell) in patch.rows[row].enumerated() {
          let keys = [
            i == 0 ? cell.old.map { LineKey(old: true, number: $0) } : nil,
            i == panes.count - 1 ? cell.new.map { LineKey(old: false, number: $0) } : nil,
          ].compactMap { $0 }
          if let key = keys.first(where: { rangeMark($0)?.last == false }) {
            let color = rangeMark(key)?.open == true ? NSColor.controlAccentColor : colors.gutter
            color.withAlphaComponent(0.65).setFill()
            let x = CGFloat(i) * block + 1.5
            let top = y + h
            let bottom = top + gap
            if i == 1 && !discussions.pairedRows.contains(row) {
              let edge = visibleRect.maxX - 7
              let path = NSBezierPath()
              path.move(to: NSPoint(x: x, y: top))
              path.line(to: NSPoint(x: x, y: top + 3))
              path.line(to: NSPoint(x: edge, y: top + 3))
              path.line(to: NSPoint(x: edge, y: bottom - 3))
              path.line(to: NSPoint(x: x, y: bottom - 3))
              path.line(to: NSPoint(x: x, y: bottom))
              path.lineWidth = 1.5
              color.withAlphaComponent(hoveredRange == nil ? 0.45 : 0.95).setStroke()
              path.stroke()
            } else {
              NSRect(x: x, y: top, width: 1.5, height: gap).fill()
            }
          }
        }
      }
      if y + h < dirtyRect.minY { continue }
      for (i, line) in patch.rows[row].enumerated() {
        let x = CGFloat(i) * block
        if let color = colors.background(line.kind) {
          color.setFill()
          NSRect(x: x, y: y, width: block, height: h).fill()
        }
        if line.kind == .hunk {
          colors.rule.setFill()
          NSRect(x: x, y: y + h - 0.5, width: block, height: 0.5).fill()
        }
        let edited = line.kind == .addition || line.kind == .deletion
        let accent = line.kind == .addition ? colors.insertion : colors.deletion
        if edited {
          accent.setFill()
          NSRect(x: x + gutter - 22, y: y, width: 2.5, height: h).fill()
        }
        let before = i == 0 ? line.old.map { LineKey(old: true, number: $0) } : nil
        let after = i == panes.count - 1 ? line.new.map { LineKey(old: false, number: $0) } : nil
        let over = hovered != nil && (hovered == before || hovered == after)
        let left = before.flatMap { rangeMark($0) }
        let right = after.flatMap { rangeMark($0) }
        let dragging =
          drag.map { $0.rows.contains(row) && ($0.old ? before : after) != nil } ?? false
        let focused =
          hoveredRange == nil
          && (destination.map { $0.rows.contains(row) && ($0.old ? before : after) != nil } ?? false)
        if dragging || focused || left != nil || right != nil {
          let active = dragging || focused || left?.writing == true || right?.writing == true
          let muted = !active && left?.open != true && right?.open != true
          if !muted {
            NSColor.controlAccentColor.withAlphaComponent(active ? 0.18 : 0.095).setFill()
            NSRect(x: x, y: y, width: block, height: h).fill()
          }
          (muted ? colors.gutter : NSColor.controlAccentColor.withAlphaComponent(0.85)).setFill()
          NSRect(x: x, y: y, width: 2.5, height: h).fill()
          if left?.first == true || right?.first == true {
            NSRect(x: x, y: y, width: 10, height: 2).fill()
          }
          if left?.last == true || right?.last == true {
            NSRect(x: x, y: y + h - 2, width: 10, height: 2).fill()
          }
        }
        if over && drag == nil {
          (colors.dark ? NSColor.white : NSColor.black).withAlphaComponent(
            colors.dark ? 0.075 : 0.055
          ).setFill()
          NSRect(x: x, y: y, width: block, height: h).fill()
        }
        drawMarker(line: line, old: before, new: after, over: over, x: x, y: y, height: h)
        let numbers = panes.count == 1 ? [line.old, line.new] : [i == 0 ? line.old : line.new]
        for (col, n) in numbers.enumerated() {
          let end = x + commentWidth + CGFloat(col + 1) * numberWidth
          guard let n else { continue }
          let mark = (panes.count == 1 ? col : i) == 0 ? left : right
          if let mark {
            (mark.open
              ? NSColor.controlAccentColor.withAlphaComponent(0.23)
              : colors.primary.withAlphaComponent(0.10)).setFill()
            NSRect(x: end - numberWidth, y: y, width: numberWidth - 2, height: h).fill()
          }
          let str = String(n) as NSString
          let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: mark != nil ? colors.primary : edited ? accent : colors.gutter,
          ]
          let width = str.size(withAttributes: attrs).width
          str.draw(
            at: NSPoint(x: end - width - 6, y: y + max(1, round(fontSize * 0.12))),
            withAttributes: attrs)
        }
        let mark =
          line.kind == .addition
          ? "+" : line.kind == .deletion ? "−" : line.kind == .hunk ? "↕" : ""
        if !mark.isEmpty {
          let color: NSColor =
            edited ? accent : colors.hunkText
          (mark as NSString).draw(
            at: NSPoint(x: x + gutter - 15, y: y + (edited ? 1 : 2)),
            withAttributes: [.font: signFont, .foregroundColor: color])
        }
      }
    }
    if panes.count == 2 {
      NSColor.separatorColor.setFill()
      NSRect(x: block, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
      colors.paper.setFill()
      for (index, gap) in discussions.gaps {
        NSRect(x: block, y: positions[index + 1] - gap, width: 1, height: gap).fill()
      }
    }
  }
  func updateMarkers(_ next: [LineKey: ReviewThread]) {
    guard markers != next else { return }
    markers = next
    needsDisplay = true
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // A working file may have been reread before a full comparison refresh.
  private func marker(_ key: LineKey, for line: PatchLine) -> ReviewThread? {
    guard let thread = markers[key],
      (thread.anchor.endExcerpt ?? thread.anchor.excerpt) == String(line.text.prefix(500))
    else { return nil }
    return thread
  }

  private func location(_ p: NSPoint) -> (PatchLine, LineKey)? {
    guard block > 0, !patch.rows.isEmpty, positions.count == patch.rows.count + 1,
      p.x >= 0, p.y >= 0, p.y < positions.last ?? 0
    else { return nil }
    let column = Int(p.x / block)
    let index = row(at: p.y)
    guard p.y < positions[index + 1] - (discussions.gaps[index] ?? 0) else { return nil }
    let line = patch.rows[index]
    guard line.indices.contains(column) else { return nil }
    let cell = line[column]
    let old: Bool
    if line.count == 2 {
      old = column == 0
    } else if let before = cell.old, let after = cell.new {
      let inOldNumber = p.x >= commentWidth && p.x < commentWidth + numberWidth
      let hasOld = marker(LineKey(old: true, number: before), for: cell) != nil
      let hasNew = marker(LineKey(old: false, number: after), for: cell) != nil
      old = inOldNumber || (p.x < commentWidth && hasOld && !hasNew)
    } else {
      old = cell.old != nil
    }
    guard let number = old ? cell.old : cell.new else { return nil }
    return (cell, LineKey(old: old, number: number))
  }

  #if UI_TEST
    func hoverForTest(_ key: LineKey?) {
      let i = key.flatMap { key in
        patch.rows.firstIndex(where: { (key.old ? $0.first?.old : $0.last?.new) == key.number })
      }
      hover(key, at: i)
    }
  #endif

  private func invalidate(_ rows: ClosedRange<Int>) {
    guard positions.indices.contains(rows.upperBound + 1) else { return }
    setNeedsDisplay(
      NSRect(
        x: visibleRect.minX, y: positions[rows.lowerBound], width: visibleRect.width,
        height: positions[rows.upperBound + 1] - positions[rows.lowerBound]))
  }

  private func hover(_ key: LineKey?, at index: Int? = nil) {
    guard key != hovered || hoveredRow != index else { return }
    if let previous = hoveredRow { invalidate(previous...previous) }
    hovered = key
    hoveredRow = index
    if let index { invalidate(index...index) }
  }

  override func mouseMoved(with event: NSEvent) {
    guard drag == nil else { return }
    let p = convert(event.locationInWindow, from: nil)
    if let (_, key) = location(p) { hover(key, at: row(at: p.y)) } else { hover(nil) }
  }

  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseExited(with event: NSEvent) { hover(nil) }

  private func drawMarker(
    line: PatchLine, old: LineKey?, new: LineKey?, over: Bool, x: CGFloat, y: CGFloat,
    height: CGFloat
  ) {
    guard over || !markers.isEmpty else { return }
    let thread = new.flatMap { marker($0, for: line) } ?? old.flatMap { marker($0, for: line) }
    guard thread != nil || over else { return }
    let origin = NSPoint(x: x + 3, y: y + max(0, min(height, fontSize * 1.4) / 2 - 7))
    let rect = NSRect(origin: origin, size: NSSize(width: 14, height: 14))
    let color: NSColor =
      thread?.resolved == true
      ? .systemGreen
      : thread?.published == false ? .systemOrange : .controlAccentColor
    color.setFill()
    NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
    NSColor.white.setFill()
    // Draw around the geometric center; a font's plus sign sits below its line box center.
    if thread == nil {
      NSRect(x: rect.midX - 4, y: rect.midY - 1, width: 8, height: 2).fill()
      NSRect(x: rect.midX - 1, y: rect.midY - 4, width: 2, height: 8).fill()
    } else {
      for dx in [-3, 0, 3] {
        NSBezierPath(
          ovalIn: NSRect(x: rect.midX + CGFloat(dx) - 1, y: rect.midY - 1, width: 2, height: 2)
        ).fill()
      }
    }
  }

  func revealDestination() {
    guard let model, let anchor = model.requestedAnchor, model.pending == nil else { return }
    model.requestedAnchor = nil
    guard anchor.version == model.currentVersion, anchor.line != nil else { return }
    if !showComment(anchor, highlight: true) {
      Task { @MainActor [weak model] in
        model?.alert = String(localized: "Нужные строки больше не видны. Нажмите ⌘R, чтобы обновить сравнение.")
      }
    }
  }

  func showComment(_ anchor: ReviewAnchor, highlight: Bool = false) -> Bool {
    guard positions.count == patch.rows.count + 1, let span = anchor.matchedSpan(in: patch) else {
      return false
    }
    if highlight {
      destination = span
      needsDisplay = true
    }
    let x = anchor.side == .new && panes.count == 2 ? block : 0
    let y = positions[span.rows.lowerBound]
    scrollToVisible(
      NSRect(
        x: x, y: y, width: min(visibleRect.width, block),
        height: min(visibleRect.height, positions[span.rows.upperBound + 1] - y)))
    return true
  }

  func beginComment(at p: NSPoint, extending: Bool = false) -> Bool {
    guard let model, model.pending == nil, !model.busy, let (_, key) = location(p),
      p.x.truncatingRemainder(dividingBy: block) < gutter
    else { return false }
    let index = row(at: p.y)
    let lower = (patch.hunks.last(where: { $0 < index }) ?? -1) + 1
    let upper = (patch.hunks.first(where: { $0 > index }) ?? patch.rows.count) - 1
    let bounds = lower...upper
    var first = index
    if extending, let anchor = model.discussions.composing, anchor.version == model.currentVersion,
      anchor.side == (key.old ? .old : .new), let span = anchor.matchedSpan(in: patch),
      bounds.contains(span.rows.lowerBound)
    {
      first = span.rows.lowerBound
    }
    if destination != nil {
      destination = nil
      needsDisplay = true
    }
    drag = Drag(first: first, last: index, old: key.old, extending: first != index, bounds: bounds)
    hover(nil)
    invalidate(min(first, index)...max(first, index))
    return true
  }

  func dragComment(to p: NSPoint) {
    guard var selection = drag, positions.count == patch.rows.count + 1 else { return }
    var next = min(selection.bounds.upperBound, max(selection.bounds.lowerBound, row(at: p.y)))
    while next != selection.first {
      let cells = patch.rows[next]
      if (selection.old ? cells.first?.old : cells.last?.new) != nil { break }
      next += next > selection.first ? -1 : 1
    }
    guard next != selection.last else { return }
    invalidate(min(selection.last, next)...max(selection.last, next))
    selection.last = next
    drag = selection
  }

  func endComment() {
    guard let selection = drag else { return }
    drag = nil
    invalidate(selection.rows)
    guard let model, model.pending == nil, !model.busy,
      let span = LineSpan(patch: patch, old: selection.old, rows: selection.rows)
    else { return }
    let cells = patch.rows[selection.first]
    let key = LineKey(old: span.old, number: span.first)
    if selection.first == selection.last, let cell = span.old ? cells.first : cells.last,
      let thread = marker(key, for: cell)
    {
      model.discussions.toggle(thread)
    } else {
      model.newComment(span, extending: selection.extending)
    }
  }

  #if UI_TEST
    func comment(at point: NSPoint) -> Bool {
      guard beginComment(at: point) else { return false }
      endComment()
      return true
    }
  #endif

  override func mouseDragged(with event: NSEvent) {
    guard drag != nil else {
      super.mouseDragged(with: event)
      return
    }
    _ = autoscroll(with: event)
    dragComment(to: convert(event.locationInWindow, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    guard drag != nil else {
      super.mouseUp(with: event)
      return
    }
    dragComment(to: convert(event.locationInWindow, from: nil))
    endComment()
  }

  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    if beginComment(at: p, extending: event.modifierFlags.contains(.shift)) { return }
    if let m = model,
      let i = patch.hunks.last(where: { $0 + 1 < positions.count && positions[$0] <= p.y }),
      positions[i + 1] > p.y
    {
      m.context([3, 10, 30, 1_000_000].first(where: { $0 > m.contextSize }) ?? 3)
    } else {
      super.mouseDown(with: event)
    }
  }
  func noteScroll() {
    discussions.scrollHorizontally(to: visibleRect.minX)
    hover(nil)
    guard !positions.isEmpty, let nav = navigator, nav.canvas === self else { return }
    let y = visibleRect.minY + 30
    let index = patch.hunks.lastIndex(where: { $0 < positions.count && positions[$0] <= y }) ?? 0
    scrollID += 1
    let request = scrollID
    Task { @MainActor [weak self] in
      if let self, self.scrollID == request, nav.canvas === self, nav.fragment != index {
        nav.fragment = index
      }
    }
  }
  func jump(_ step: Int) {
    guard let nav = navigator, !patch.hunks.isEmpty, !positions.isEmpty else { return }
    let i = (nav.fragment + step + patch.hunks.count) % patch.hunks.count
    scroll(NSPoint(x: visibleRect.minX, y: positions[patch.hunks[i]]))
    scrollID += 1
    nav.fragment = i
  }
  func search(_ needle: String, restoring match: Int = 0, keepPosition: Bool = false) {
    guard let nav = navigator else { return }
    searchTask?.cancel()
    matches = []
    nav.total = 0
    nav.match = 0
    for pane in panes {
      pane.layout.removeTemporaryAttribute(
        .backgroundColor, forCharacterRange: NSRange(location: 0, length: pane.storage.length))
      pane.view.setSelectedRange(NSRange(location: 0, length: 0))
    }
    guard !needle.isEmpty else { return }
    // Snapshot value types on the main actor. Never send text storage or a
    // layout manager to the worker. A new search or file invalidates both phases.
    let columns = panes.map { $0.storage.string }
    searchTask = Task { [weak self, weak nav] in
      guard !Task.isCancelled else { return }
      let scan = Task.detached(priority: .userInitiated) { TextMatch.find(needle, in: columns) }
      let hits = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
      guard !Task.isCancelled, let self, let nav, nav.canvas === self, nav.query == needle else { return }
      matches = hits
      nav.total = hits.count
      nav.match = max(0, min(match, hits.count) - 1)
      if !hits.isEmpty { find(1, reveal: !keepPosition) }
      let tint = NSColor.systemYellow.withAlphaComponent(0.4)
      for (index, hit) in hits.enumerated() {
        if index > 0 && index.isMultiple(of: 256) {
          await Task.yield()
          guard !Task.isCancelled, nav.canvas === self else { return }
        }
        panes[hit.column].layout.addTemporaryAttribute(
          .backgroundColor, value: tint, forCharacterRange: hit.range)
      }
    }
  }

  func find(_ step: Int, reveal: Bool = true) {
    guard let nav = navigator, !matches.isEmpty else { return }
    let index = (nav.match - 1 + step + matches.count) % matches.count
    nav.match = index + 1
    for pane in panes { pane.view.setSelectedRange(NSRange(location: 0, length: 0)) }
    let pane = panes[matches[index].column]
    let range = matches[index].range
    pane.view.setSelectedRange(range)
    if reveal { pane.view.scrollRangeToVisible(range) }
  }
}
