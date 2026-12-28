import Testing
import Foundation

// Localizable.strings uses the Russian source text as its key, including Swift's format tokens.
private let root = Fixtures.tests.deletingLastPathComponent()
  .appendingPathComponent("Resources")

func strings(_ language: String, _ table: String) throws -> [String: String] {
  let data = try Data(contentsOf: root.appendingPathComponent("\(language).lproj/\(table).strings"))
  let values = try PropertyListSerialization.propertyList(from: data, format: nil)
  guard let dictionary = values as? [String: String], !dictionary.isEmpty else {
    throw CocoaError(.propertyListReadCorrupt)
  }
  return dictionary
}

private let placeholder = try! NSRegularExpression(pattern: "%(?:%|@|lld|ld|d|llu|lu|u|f)")
func arguments(_ value: String) -> [String] {
  let text = value as NSString
  return placeholder.matches(in: value, range: NSRange(location: 0, length: text.length))
    .map { text.substring(with: $0.range) }
}

@Test("Localized keys, translations and format arguments", arguments: ["Localizable", "InfoPlist"])
func translations(table: String) throws {
  let source = try strings("ru", table)
  let english = try strings("en", table)
  let difference = Set(source.keys).symmetricDifference(english.keys)
  try #require(difference.isEmpty, "Unpaired \(table) keys: \(difference)")
  for (key, value) in english {
    try #require(value.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil,
                 "Missing English copy for \(key)")
    for (language, translation) in [("English", value), ("Russian", source[key]!)] {
      try #require(!translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   "Blank \(language) translation in \(table) for \(key)")
      try #require(arguments(key) == arguments(translation), "Format mismatch in \(key)")
    }
  }
  print("\(table): \(source.count) matching Russian and English entries")
}

func frames(_ language: String) throws -> Set<String> {
  let folder = root.appendingPathComponent("\(language).lproj/Tour")
  let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
  return Set(files.filter { $0.hasSuffix(".png") })
}
@Test("Both languages have the same tour frames")
func tourFrames() throws {
  let russianFrames = try frames("ru")
  let englishFrames = try frames("en")
  try #require(!englishFrames.isEmpty && russianFrames == englishFrames, "Missing localized tour frames")
  print("Tour: \(englishFrames.count) matching frame names per language")
}
