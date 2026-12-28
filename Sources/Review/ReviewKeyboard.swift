import AppKit

extension Review {
  func handleKey(_ event: NSEvent, window: NSWindow) -> NSEvent? {
    if picture.placing && event.modifierFlags.intersection([.command, .control]).isEmpty {
      if (123...126).contains(event.keyCode) {
        picture.move(
          event.keyCode, resizing: event.modifierFlags.contains(.shift),
          step: event.modifierFlags.contains(.option) ? 10 : 1)
        return nil
      }
      if [36, 76].contains(event.keyCode), let point = picture.cursor {
        newComment(at: point)
        return nil
      }
      if event.keyCode == 53 {
        picture.placing = false
        return nil
      }
      return event
    }
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
      return event
    }
    if self.showingWelcome {
      guard window.identifier?.rawValue == "diffside" else { return event }
      switch event.keyCode {
      case 53: self.leaveWelcome(.skip)
      case 36, 76:
        if !event.isARepeat { self.advanceWelcome() }
      case 123:
        if !event.isARepeat { self.showWelcomePage(self.tourPage?.previous) }
      case 124:
        if !event.isARepeat && (self.tourPage == nil || self.tourPage?.next != nil) {
          self.advanceWelcome()
        }
      default: return event
      }
      return nil
    }
    guard self.repo != nil else { return event }
    if event.keyCode == 53 {
      if picture.placing {
        picture.placing = false
        return nil
      }
      if let editor = window.firstResponder as? NSTextView, editor.isEditable,
        self.discussions.visible
      {
        return event
      }
      if self.finding {
        self.closeFind()
        return nil
      }
      if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
      if !self.filter.isEmpty {
        self.filter = ""
        return nil
      }
    }
    if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
    switch event.keyCode {
    case 36, 76:
      guard !event.modifierFlags.contains(.shift), window.identifier?.rawValue == "diffside",
        self.toggleSelectedFolder()
      else { return event }
    case 123, 124:
      guard !event.modifierFlags.contains(.shift), window.identifier?.rawValue == "diffside",
        self.navigateFolder(expand: event.keyCode == 124)
      else { return event }
    case 38: self.advance(1)
    case 40: self.advance(-1)
    case 45, 35:
      guard self.patch.hunks.count > 1 else { return event }
      self.navigator.jump(event.keyCode == 45 ? 1 : -1)
    case 9: self.mark(advance: event.modifierFlags.contains(.shift))
    case 44: self.searchFiles()
    default: return event
    }
    return nil
  }
}
