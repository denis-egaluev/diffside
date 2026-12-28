import DiffsideCore
import AppKit
import SwiftUI

// Render the settings preview through the same token and font pipeline as the file.
struct CodeSample: View {
  let theme: EditorTheme
  let zoom: CGFloat
  var body: some View {
    let palette = CodePalette(theme: theme, zoom: zoom)
    let font = palette.font()
    let pane = CodePane()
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
