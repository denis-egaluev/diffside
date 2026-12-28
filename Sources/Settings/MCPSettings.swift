import DiffsideCore
import Foundation

// Keep the client's formatting, comments, and unrelated values (including large integers)
// byte-for-byte. Foundation validates the structure before and after each edit.
struct MCPSettings {
  typealias Object = [String: Any]
  private let original: [UInt8]
  private let clean: [UInt8]
  private let root: Object
  private let section: String
  private static let key = "diffside"

  init(_ data: Data, section: String) throws {
    self.section = section
    let bytes = Array(data)
    original = bytes
    var buffer = bytes
    var i = 0
    if bytes.starts(with: [0xef, 0xbb, 0xbf]) { buffer[0..<3] = [32, 32, 32] }
    while i < bytes.count {
      if bytes[i] == 34 {
        i = try Self.stringEnd(bytes, at: i)
      } else if bytes[i] == 47 && i + 1 < bytes.count && (bytes[i + 1] == 47 || bytes[i + 1] == 42)
      {
        let start = i
        i += 2
        if bytes[start + 1] == 47 {
          while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 }
        } else {
          while i + 1 < bytes.count && !(bytes[i] == 42 && bytes[i + 1] == 47) { i += 1 }
          guard i + 1 < bytes.count else { throw Issue.invalid }
          i += 2
        }
        for j in start..<i { buffer[j] = 32 }
      } else {
        i += 1
      }
    }
    guard let object = try? JSONSerialization.jsonObject(with: Data(buffer)) as? Object else {
      throw Issue.invalid
    }
    root = object
    clean = buffer
    if object[section] != nil && !(object[section] is Object) { throw Issue.invalid }
  }

  enum Issue: Error { case invalid, conflict }

  func entry() throws -> Object? {
    // Reject duplicate object keys before presenting a button, including for CLI-managed profiles.
    let top = try members(at: next(0))
    guard let sectionIndex = top.first(where: { $0.name == section })?.value else { return nil }
    let fields = try members(at: sectionIndex)
    guard let field = fields.first(where: { $0.name == Self.key }),
      let servers = root[section] as? Object, let value = servers[Self.key]
    else { return nil }
    guard let entry = value as? Object else { throw Issue.conflict }
    _ = try members(at: field.value)
    return entry
  }

  private static func stringEnd(_ bytes: [UInt8], at start: Int) throws -> Int {
    var i = start + 1
    while i < bytes.count {
      if bytes[i] == 34 { return i + 1 }
      i += bytes[i] == 92 ? 2 : 1
    }
    throw Issue.invalid
  }

  private func next(_ start: Int) -> Int {
    var i = start
    while i < clean.count && [9, 10, 13, 32].contains(clean[i]) { i += 1 }
    return i
  }

  private struct Member {
    let name: String
    let start: Int
    let value: Int
    let end: Int
    let comma: Int?
  }

  // Inspect only the two objects on the edited path. Skip nested values as complete tokens.
  private func members(at start: Int) throws -> [Member] {
    guard start < clean.count, clean[start] == 123 else { throw Issue.invalid }
    var i = next(start + 1)
    var result = [Member]()
    var names = Set<String>()
    while i < clean.count && clean[i] != 125 {
      guard clean[i] == 34 else { throw Issue.invalid }
      let key = i
      let stop = try Self.stringEnd(clean, at: i)
      guard let name = try? JSONDecoder().decode(String.self, from: Data(clean[key..<stop])),
        names.insert(name).inserted
      else { throw Issue.invalid }
      let colon = next(stop)
      guard colon < clean.count, clean[colon] == 58 else { throw Issue.invalid }
      i = next(colon + 1)
      let value = i
      var depth = 0
      while i < clean.count {
        let ch = clean[i]
        if ch == 34 {
          i = try Self.stringEnd(clean, at: i)
          continue
        }
        if depth == 0 && (ch == 44 || ch == 125) { break }
        if ch == 123 || ch == 91 { depth += 1 }
        if ch == 125 || ch == 93 { depth -= 1 }
        i += 1
      }
      guard i < clean.count, value < i, depth == 0 else { throw Issue.invalid }
      var end = i
      while end > value && [9, 10, 13, 32].contains(clean[end - 1]) { end -= 1 }
      let comma = clean[i] == 44 ? i : nil
      result.append(Member(name: name, start: key, value: value, end: end, comma: comma))
      if comma != nil { i = next(i + 1) }
    }
    return result
  }

  func setting(_ entry: Object?) throws -> Data {
    let rootIndex = next(0)
    let top = try members(at: rootIndex)
    let sectionIndex = top.first(where: { $0.name == section })?.value
    let index = sectionIndex ?? rootIndex
    let fields = try sectionIndex.map { try members(at: $0) } ?? top
    let found = sectionIndex == nil ? nil : fields.firstIndex { $0.name == Self.key }
    var bytes = original
    if let entry {
      guard found == nil else { throw Issue.conflict }
      let key = sectionIndex == nil ? section : Self.key
      let value: Object = sectionIndex == nil ? [Self.key: entry] : entry
      let json = try JSONSerialization.data(
        withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
      let indent = sectionIndex == nil ? "" : "  "
      let nl = original.contains(13) ? "\r\n" : "\n"
      let suffix = fields.isEmpty ? (clean[index + 1] == 125 ? nl + indent : "") : ","
      let text =
        nl + indent + "  \"" + key + "\": " + String(decoding: json, as: UTF8.self) + suffix
      bytes.insert(contentsOf: text.utf8, at: index + 1)
    } else {
      guard let found else { throw Issue.conflict }
      let field = fields[found]
      if let comma = field.comma { bytes.remove(at: comma) }
      var first = field.start
      while first > index + 1 && [9, 10, 13, 32].contains(original[first - 1]) { first -= 1 }
      bytes.removeSubrange(first..<field.end)
      if field.comma == nil && found > 0, let comma = fields[found - 1].comma {
        bytes.remove(at: comma)
      }
    }
    let data = Data(bytes)
    let changed = try MCPSettings(data, section: section)
    var expected = root[section] as? Object ?? [:]
    expected[Self.key] = entry
    guard let actual = changed.root[section] as? Object,
      NSDictionary(dictionary: expected).isEqual(to: actual)
    else { throw Issue.invalid }
    return data
  }
}
