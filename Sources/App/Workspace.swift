import DiffsideCore
import AppKit
import SwiftUI

struct Workspace: View {
  @Bindable var m: Review
  var body: some View {
    GeometryReader { area in
      let minimum = m.discussions.visible ? 648.0 : 360.0
      let limit = max(245, min(580, area.size.width - minimum - 1))
      let width = min(m.library.sidebarWidth, limit)
      let sidebar = m.columns != .detailOnly
      HStack(spacing: 0) {
        if sidebar {
          Sidebar(m: m).frame(width: width).background(.bar)
          Divider()
            .overlay { SidebarGrip(library: m.library, width: width, limit: limit).frame(width: 9) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ширина списка файлов")
            .accessibilityValue("\(Int(width))")
            .accessibilityAdjustableAction { direction in
              m.library.sidebarWidth = min(
                limit, max(245, width + (direction == .increment ? 20 : -20)))
              m.library.saveSidebarWidth()
            }
            .zIndex(1)
        }
        Group {
          Detail(m: m)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if m.discussions.visible {
            Divider()
            ReviewInspector(m: m, board: m.discussions).id(m.id)
              .frame(
                width: min(364, max(284, (area.size.width - (sidebar ? width + 1 : 0)) * 0.32)))
          }
        }
      }
      .frame(width: area.size.width, height: area.size.height)
    }
    .navigationTitle(m.name)
    .toolbar { ReviewToolbar(m: m) }
  }
}

private struct SidebarGrip: NSViewRepresentable {
  let library: ReviewLibrary
  let width: CGFloat
  let limit: CGFloat

  func makeNSView(context: Context) -> Handle { Handle() }
  func updateNSView(_ view: Handle, context: Context) { view.grip = self }

  final class Handle: NSView {
    var grip: SidebarGrip?
    private var start: CGFloat?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .columnResize) }
    override func mouseDown(with event: NSEvent) {
      guard let grip else { return }
      if event.clickCount == 2 {
        grip.library.sidebarWidth = 355
        grip.library.saveSidebarWidth()
      } else {
        start = grip.width - event.locationInWindow.x
      }
    }
    override func mouseDragged(with event: NSEvent) {
      guard let grip, let start else { return }
      grip.library.sidebarWidth = min(grip.limit, max(245, start + event.locationInWindow.x))
    }
    override func mouseUp(with event: NSEvent) {
      start = nil
      grip?.library.saveSidebarWidth()
    }
  }
}
