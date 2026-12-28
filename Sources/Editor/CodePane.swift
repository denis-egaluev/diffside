import DiffsideCore
import AppKit
import SwiftUI

struct CodePalette {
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
final class CodePane: NSObject, NSLayoutManagerDelegate {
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

  func fill(_ lines: [PatchLine], size: CGFloat, palette p: CodePalette) {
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
