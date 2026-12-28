#if DEBUG
  import SwiftUI

  // These examples use in-memory state. They never start the app's workspace
  // tasks or scan installed clients.
  #Preview("File filters · English") {
    FileFilters(m: Review())
      .environment(\.locale, Locale(identifier: "en"))
      .frame(width: 280).padding()
  }

  #Preview("Review · Russian") {
    let board = Discussions()
    VStack {
      ReviewToggle(board: board)
      DiscussionEditor(board: board, thread: nil)
    }
    .environment(\.locale, Locale(identifier: "ru"))
    .preferredColorScheme(.dark)
    .frame(width: 340).padding()
  }
#endif
