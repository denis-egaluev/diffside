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
    let palette = CodePalette(theme: theme, zoom: CGFloat(model.prefs.size - 13))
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
