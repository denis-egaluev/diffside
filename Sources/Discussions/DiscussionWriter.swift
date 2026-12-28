import DiffsideCore
import Foundation

// Each editor serializes writes on a private connection. The UI's reader
// observes these commits, including commits from other tabs, via data_version.
actor DiscussionWriter {
  private let location: URL
  private var connection: ReviewStore?

  init(location: URL) { self.location = location }

  func write<Value: Sendable>(_ change: @Sendable (ReviewStore) throws -> Value) throws -> Value {
    try Task.checkCancellation()
    let store = try connection ?? ReviewStore(url: location)
    connection = store
    return try change(store)
  }
}
