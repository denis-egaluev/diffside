import DiffsideCore
import AppKit
import SwiftUI

@MainActor
@Observable
final class Navigator {
  var query = "" { didSet { if query != oldValue { canvas?.search(query) } } }
  var match = 0
  var total = 0
  var fragment = 0
  @ObservationIgnored weak var canvas: CodeCanvas?
  func reset() {
    canvas = nil
    if match != 0 { match = 0 }
    if total != 0 { total = 0 }
    if fragment != 0 { fragment = 0 }
  }
  func jump(_ step: Int) { canvas?.jump(step) }
  func find(_ step: Int) { canvas?.find(step) }
}

struct NativeDiff: NSViewRepresentable {
  let model: Review
  @Environment(\.colorScheme) var colors
  private let style = ThemeMonitor.shared
  func makeNSView(context: Context) -> CodeHost {
    let editor = model.retainedEditor ?? CodeScroll()
    model.retainedEditor = nil
    return CodeHost(editor)
  }
  func updateNSView(_ host: CodeHost, context: Context) {
    let scroll = host.editor
    scroll.display(model, theme: style.theme(for: colors))
    scroll.code.hoveredRange = model.discussions.hoveredAnchor
    scroll.code.updateMarkers(model.discussions.markers(version: model.currentVersion))
    scroll.updateDiscussions(model.discussions.inlineItems(version: model.currentVersion))
  }
}

final class CodeHost: NSView {
  let editor: CodeScroll

  init(_ editor: CodeScroll) {
    self.editor = editor
    super.init(frame: editor.frame)
    addSubview(editor)
    editor.code.needsDisplay = true
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    if bounds.width > 0 && bounds.height > 0 { editor.frame = bounds }
  }
}

// A source line plus a point offset survives rewrapping, split mode and new context.
// This value never holds the patch, text storage or a view.
struct ReadingPosition: Codable {
  let row: Int
  let old: Int?
  let new: Int?
  let offset: CGFloat
  let x: CGFloat
}

final class CodeScroll: NSScrollView {
  let code = CodeCanvas()
  private var lastWidth: CGFloat = -1
  private var key = ""
  private var currentTheme: EditorTheme?
  private var anchor: ReadingPosition?
  private var revision = -1
  private var resetOrigin = false
  private var inLayout = false
  init() {
    super.init(frame: .zero)
    drawsBackground = true
    backgroundColor = .textBackgroundColor
    borderType = .noBorder
    hasVerticalScroller = true
    autohidesScrollers = true
    automaticallyAdjustsContentInsets = false
    documentView = code
    contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(changed), name: NSView.boundsDidChangeNotification,
      object: contentView)
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func changed() {
    guard !inLayout else { return }
    code.noteScroll()
  }
  func position(for id: Int) -> ReadingPosition? {
    guard revision == id, !inLayout, !resetOrigin else { return nil }
    return code.bookmark(at: contentView.bounds.origin)
  }
  func display(_ model: Review, theme: EditorTheme) {
    let next = "\(model.revision)-\(model.prefs.size)-\(model.prefs.wrap)"
    guard next != key || theme != currentTheme else { return }
    let restyle = next == key && currentTheme != nil
    currentTheme = theme
    let changed = revision != model.revision
    anchor = changed ? model.readingPosition : position(for: revision) ?? anchor
    resetOrigin = changed
    revision = model.revision
    key = next
    inLayout = true
    let palette = Palette(theme: theme, zoom: CGFloat(model.prefs.size - 13))
    backgroundColor = palette.paper
    code.configure(model, palette: palette, restyle: restyle, restoring: anchor != nil)
    hasHorizontalScroller = !model.prefs.wrap
    lastWidth = -1
    inLayout = false
    needsLayout = true
  }
  func updateDiscussions(_ items: [InlineItem]) {
    guard code.discussions.update(items) else { return }
    lastWidth = -1
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let w = floor(contentSize.width)
    guard !inLayout, w > 50, w != lastWidth else { return }
    if !resetOrigin && anchor == nil { anchor = position(for: revision) }
    inLayout = true
    lastWidth = w
    code.arrange(width: w)
    let pos = anchor.map { code.origin(for: $0) } ?? .zero
    anchor = nil
    resetOrigin = false
    contentView.scroll(
      to: NSPoint(
        x: min(pos.x, max(0, code.frame.width - w)),
        y: min(pos.y, max(0, code.frame.height - contentSize.height))))
    reflectScrolledClipView(contentView)
    inLayout = false
    code.revealDestination()
    code.discussions.revealEditor(in: code)
    code.noteScroll()
  }
}

private struct Palette {
  let theme: EditorTheme
  let zoom: CGFloat
  var dark: Bool { theme.dark }
  func font(_ role: SyntaxKey = .plain, adjust: CGFloat = 0) -> NSFont {
    (theme.fonts[role] ?? theme.codeFont).resolve(offset: zoom + adjust)
  }
  func rgb(_ day: UInt32, _ night: UInt32) -> NSColor {
    let c = dark ? night : day
    return NSColor(
      srgbRed: CGFloat(c >> 16) / 255, green: CGFloat((c >> 8) & 255) / 255,
      blue: CGFloat(c & 255) / 255, alpha: 1)
  }
  private func tint(_ hue: NSColor, _ amount: CGFloat) -> NSColor {
    paper.blended(withFraction: amount, of: hue) ?? hue
  }
  var paper: NSColor { theme.colors[.paper]?.color ?? rgb(0xFFFFFF, 0x272727) }
  var green: NSColor { tint(insertion, dark ? 0.16 : 0.11) }
  var red: NSColor { tint(deletion, dark ? 0.15 : 0.10) }
  var more: NSColor { tint(insertion, dark ? 0.34 : 0.26) }
  var less: NSColor { tint(deletion, dark ? 0.31 : 0.25) }
  var insertion: NSColor { rgb(0x278447, 0x63BC7A) }
  var deletion: NSColor { rgb(0xC8404A, 0xEF7376) }
  var hunk: NSColor { tint(primary, 0.055) }
  var hunkText: NSColor { tint(primary, 0.72) }
  var rule: NSColor { tint(primary, 0.16) }
  var primary: NSColor { theme.colors[.plain]?.color ?? rgb(0x262626, 0xEDDEB7) }
  var comment: NSColor { theme.colors[.comment]?.color ?? rgb(0x5D6C79, 0xA0978C) }
  var gutter: NSColor { tint(primary, 0.52) }
  var selection: NSColor { theme.colors[.selection]?.color ?? rgb(0xA4CDFF, 0x604F44) }

  func foreground(_ key: SyntaxKey) -> NSColor {
    if let color = theme.colors[key]?.color { return color }
    switch key {
    case .declaration: return rgb(0x0F68A0, 0x56ADC8)
    case .typeDeclaration: return rgb(0x0B4F79, 0x71DBFF)
    case .type, .systemType: return rgb(0x1C464A, 0xFF8A39)
    case .function: return rgb(0x316D74, 0x8CB2A6)
    case .keyword: return rgb(0x9B2393, 0xFF5847)
    case .attribute, .number: return rgb(0x815F03, 0xD488A4)
    case .string: return rgb(0xC41A16, 0xC3C53B)
    case .comment: return comment
    default: return primary
    }
  }
  func background(_ kind: PatchLine.Kind) -> NSColor? {
    switch kind {
    case .hunk: return hunk
    case .addition: return green
    case .deletion: return red
    case .blank: return NSColor.secondaryLabelColor.withAlphaComponent(0.06)
    default: return nil
    }
  }
}

@MainActor
private final class Pane: NSObject, NSLayoutManagerDelegate {
  let view: NSTextView
  let layout = NSLayoutManager()
  let storage = NSTextStorage()
  let container = NSTextContainer(size: NSSize(width: 800, height: 10_000_000))
  var ranges = [NSRange]()
  var styles = [NSParagraphStyle]()
  private static let words = Set(
    "actor any as associatedtype async await break case catch class const continue convenience copy consuming default defer deinit do dynamic each else enum export extends extension fallthrough false fileprivate final for func function get guard if implements import in indirect infix init inout internal is isolated let macro mutating nil nonisolated nonmutating null open operator override package private protocol public repeat rethrows return self set some static struct subscript super switch throw throws true try typealias typeof var void weak where while willSet didSet required lazy borrowing sending fun val suspend object data interface when from def new abstract sealed protected inline suspend package companion async await static this readonly using namespace yield"
      .split(separator: " ").map(String.init))
  private static let declaredTypes: Set<String> = [
    "class", "struct", "enum", "actor", "protocol", "extension", "typealias",
  ]
  private static let systemTypes: Set<String> = [
    "URL", "Date", "String", "Int", "Float", "Double", "Data", "Bool", "Array", "Dictionary",
    "Void", "Set", "Error", "Result", "Task", "UUID", "Any", "Sendable", "Codable", "Encodable",
    "Decodable",
  ]
  private static let tokens = try! NSRegularExpression(
    pattern:
      #"//.*|/\*.*?(?:\*/|$)|"(?:\\.|[^"\\])*"?|'(?:\\.|[^'\\])*'?|@[A-Za-z_]\w*|[A-Za-z_]\w*|\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b"#
  )
  override init() {
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    view = NSTextView(frame: .zero, textContainer: container)
    super.init()
    layout.delegate = self
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.isRichText = true
    view.isVerticallyResizable = false
    view.isHorizontallyResizable = false
    view.allowsUndo = false
    view.isAutomaticLinkDetectionEnabled = false
    view.textContainerInset = .zero
    view.maxSize = NSSize(width: 10_000_000, height: 10_000_000)
    view.minSize = .zero
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    container.heightTracksTextView = false
    layout.allowsNonContiguousLayout = false
  }

  // Don't leave a line containing only indentation when an identifier is wider than a pane.
  nonisolated func layoutManager(
    _ manager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt index: Int
  )
    -> Bool
  {
    guard let source = manager.textStorage?.mutableString else { return true }
    var i = index
    while i > 0 {
      i -= 1
      switch source.character(at: i) {
      case 32, 9: continue
      case 10, 13: return false
      default: return true
      }
    }
    return false
  }

  func fill(_ lines: [PatchLine], size: CGFloat, palette p: Palette) {
    ranges.removeAll(keepingCapacity: true)
    styles.removeAll(keepingCapacity: true)
    padding.removeAll(keepingCapacity: true)
    let font = p.font()
    let hFont = p.font(adjust: -2)
    let attributes = Dictionary(
      uniqueKeysWithValues: SyntaxKey.allCases.map { role in
        (
          role,
          [NSAttributedString.Key.foregroundColor: p.foreground(role), .font: p.font(role)]
            as [NSAttributedString.Key: Any]
        )
      })
    view.selectedTextAttributes = [.backgroundColor: p.selection]
    let base = NSMutableParagraphStyle()
    base.minimumLineHeight = max(ceil(size * 1.32), layout.defaultLineHeight(for: font))
    base.tabStops = []
    base.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
    base.headIndent = base.defaultTabInterval
    base.lineBreakMode = .byWordWrapping
    base.lineBreakStrategy = []
    let heading = base.mutableCopy() as! NSMutableParagraphStyle
    heading.headIndent = 0
    heading.minimumLineHeight = max(21, base.minimumLineHeight + 1)
    heading.paragraphSpacingBefore = 1
    heading.paragraphSpacing = 3
    let text = NSMutableAttributedString()
    for row in lines {
      let style = row.kind == .hunk ? heading : base
      let fg = row.kind == .hunk ? p.hunkText : row.kind == .note ? p.comment : p.primary
      let start = text.length
      let s = row.text as NSString
      let chunk = NSMutableAttributedString(
        string: row.text + "\n",
        attributes: [
          .font: row.kind == .hunk ? hFont : font, .foregroundColor: fg, .paragraphStyle: style,
          .ligature: 0,
        ])
      if row.kind != .hunk && row.kind != .note && s.length < 6000 {
        var previous = ""
        for m in Self.tokens.matches(in: row.text, range: NSRange(location: 0, length: s.length)) {
          let token = s.substring(with: m.range)
          defer { previous = token }
          let end = NSMaxRange(m.range)
          let role: SyntaxKey
          if token.first == "/" {
            role = .comment
          } else if token.first == "\"" || token.first == "'" {
            role = .string
          } else if token.first == "@" {
            role = .attribute
          } else if Self.words.contains(token) {
            role = .keyword
          } else if previous == "import" {
            role = .plain
          } else if Self.declaredTypes.contains(previous) {
            role = .typeDeclaration
          } else if previous == "let" || previous == "var" || previous == "func" {
            role = .declaration
          } else if token.first?.isUppercase == true {
            role = Self.systemTypes.contains(token) ? .systemType : .type
          } else if token.first?.isNumber == true {
            role = .number
          } else if end < s.length && s.character(at: end) == 40 {
            role = .function
          } else {
            continue
          }
          if let style = attributes[role] { chunk.addAttributes(style, range: m.range) }
        }
        for range in row.edits {
          chunk.addAttribute(
            .backgroundColor, value: row.kind == .addition ? p.more : p.less, range: range)
        }
      }
      ranges.append(NSRange(location: start, length: chunk.length))
      styles.append(style)
      text.append(chunk)
    }
    storage.setAttributedString(text)
  }

  func prepare(_ width: CGFloat) {
    container.containerSize = NSSize(width: width, height: 10_000_000)
    layout.ensureLayout(for: container)
  }
  func positions() -> [CGFloat] {
    var ys = ranges.map { range in
      layout.lineFragmentRect(
        forGlyphAt: layout.glyphIndexForCharacter(at: range.location), effectiveRange: nil
      ).minY
    }
    ys.append(
      layout.extraLineFragmentRect.height > 0
        ? layout.extraLineFragmentRect.minY : layout.usedRect(for: container).maxY)
    return ys
  }
  func pad(_ spacing: [Int: CGFloat]) {
    storage.beginEditing()
    for (i, pad) in spacing {
      let style = styles[i].mutableCopy() as! NSMutableParagraphStyle
      style.paragraphSpacing += pad
      storage.addAttribute(.paragraphStyle, value: style, range: ranges[i])
    }
    storage.endEditing()
    layout.ensureLayout(for: container)
  }
  var padding = [Int: CGFloat]()
  func clearPadding() {
    if padding.isEmpty { return }
    storage.beginEditing()
    for i in padding.keys {
      storage.addAttribute(.paragraphStyle, value: styles[i], range: ranges[i])
    }
    storage.endEditing()
    padding.removeAll()
  }
}

final class CodeCanvas: NSView {
  override var isFlipped: Bool { true }
  private var panes = [Pane]()
  private var patch = Patch("", split: false)
  private var colors = Palette(theme: EditorTheme(name: "Diffside", dark: false), zoom: 0)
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
  private var matches = [(Pane, NSRange)]()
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

  fileprivate func configure(_ review: Review, palette: Palette, restyle: Bool, restoring: Bool) {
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
      let pane = Pane()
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
    matches = []
    for pane in panes {
      let text = pane.storage.string as NSString
      pane.layout.removeTemporaryAttribute(
        .backgroundColor, forCharacterRange: NSRange(location: 0, length: text.length))
      pane.view.setSelectedRange(NSRange(location: 0, length: 0))
      guard !needle.isEmpty else { continue }
      var start = 0
      while start < text.length && matches.count < 15000 {
        let range = text.range(
          of: needle, options: .caseInsensitive,
          range: NSRange(location: start, length: text.length - start))
        if range.location == NSNotFound || range.length == 0 { break }
        matches.append((pane, range))
        pane.layout.addTemporaryAttribute(
          .backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.4),
          forCharacterRange: range)
        start = NSMaxRange(range)
      }
    }
    nav.total = matches.count
    nav.match = max(0, min(match, matches.count) - 1)
    if !matches.isEmpty { find(1, reveal: !keepPosition) }
  }
  func find(_ step: Int, reveal: Bool = true) {
    guard let nav = navigator, !matches.isEmpty else { return }
    let index = (nav.match - 1 + step + matches.count) % matches.count
    nav.match = index + 1
    for pane in panes { pane.view.setSelectedRange(NSRange(location: 0, length: 0)) }
    let (pane, range) = matches[index]
    pane.view.setSelectedRange(range)
    if reveal { pane.view.scrollRangeToVisible(range) }
  }
}

// Render the settings preview through the same token and font pipeline as the file.
struct CodeSample: View {
  let theme: EditorTheme
  let zoom: CGFloat
  var body: some View {
    let palette = Palette(theme: theme, zoom: zoom)
    let font = palette.font()
    let pane = Pane()
    let lines = ["struct Order {", "    let total: Int = 42", "}"].map {
      PatchLine(kind: .same, text: $0)
    }
    let _ = pane.fill(lines, size: font.pointSize, palette: palette)
    let code = pane.storage.attributedSubstring(
      from: NSRange(location: 0, length: max(0, pane.storage.length - 1)))
    ScrollView([.horizontal, .vertical], showsIndicators: false) {
      Text(AttributedString(code)).fixedSize().padding(.horizontal, 16).padding(.vertical, 12)
    }
    .frame(maxWidth: .infinity, minHeight: 98, maxHeight: 98, alignment: .leading)
    .background(Color(nsColor: palette.paper))
    .clipShape(RoundedRectangle(cornerRadius: 9))
  }
}
