import AppKit
import SwiftUI

// Read preferences by key, never via a shell or the full Xcode defaults domain.
// The directory stamp catches atomic replacements. Per-file stamps cover in-place edits.
actor ThemeReader {
  private struct Stamp: Equatable {
    let path: String
    let date: Date?
    let size: Int?
    let file: UInt64?
    init(_ url: URL) {
      path = url.path
      let info = try? FileManager.default.attributesOfItem(atPath: path)
      date = info?[.modificationDate] as? Date
      size = info?[.size] as? Int
      file = info?[.systemFileNumber] as? UInt64
    }
  }
  private var preferences: XcodePreferences?
  private var stamps: [Stamp] = []
  private let source: XcodeThemes
  private let domain: String
  init(source: XcodeThemes, domain: String = "com.apple.dt.Xcode") {
    self.source = source
    self.domain = domain
  }

  func catalog() -> [EditorTheme] { source.catalog() }
  func changes() -> AppearanceSettings? {
    let prefs = XcodePreferences.read(domain: domain)
    let children =
      (try? FileManager.default.contentsOfDirectory(
        at: source.user, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    let files = children.filter {
      ["xcworkspacecolortheme", "xccolortheme"].contains($0.pathExtension)
    }.sorted { $0.path < $1.path }
    let current = ([source.user, source.builtIn] + files).map(Stamp.init)
    guard preferences != prefs || current != stamps else { return nil }
    let settings = source.read(prefs)
    preferences = prefs
    stamps = current
    return settings
  }
}

struct StyleChoices: Equatable, Codable {
  var syncTheme = true
  var syncFont = true
  var mode = 0
  var dark: EditorTheme?
  var light: EditorTheme?
  var font: EditorFont?
  var following: Bool { syncTheme || syncFont }
}

@MainActor
@Observable
final class ThemeMonitor {
  #if UI_TEST
    static let shared = ThemeMonitor(defaults: nil)
  #else
    static let shared = ThemeMonitor(defaults: .standard)
  #endif
  private let defaults: UserDefaults?
  private static let key = "editorAppearance.v1"
  private(set) var catalog: [EditorTheme] = []
  var choices: StyleChoices {
    didSet {
      guard choices != oldValue else { return }
      if let data = try? JSONEncoder().encode(choices) { defaults?.set(data, forKey: Self.key) }
      if (!oldValue.syncTheme && choices.syncTheme) || (!oldValue.syncFont && choices.syncFont) {
        Task { await refresh() }
      }
    }
  }
  init(defaults: UserDefaults?) {
    self.defaults = defaults
    if let data = defaults?.data(forKey: Self.key),
      let saved = try? JSONDecoder().decode(StyleChoices.self, from: data)
    {
      choices = saved
    } else {
      choices = StyleChoices()
    }
  }
  func loadCatalog() async {
    let themes = await reader.catalog()
    if catalog != themes { catalog = themes }
  }
  func setThemeSync(_ enabled: Bool) {
    var next = choices
    if !enabled && next.dark == nil {
      next.mode = settings.mode
      next.dark = settings.dark
      next.light = settings.light
    }
    next.syncTheme = enabled
    choices = next
  }
  func setFontSync(_ enabled: Bool, scheme: ColorScheme) {
    var next = choices
    if !enabled && next.font == nil { next.font = theme(for: scheme).codeFont }
    next.syncFont = enabled
    choices = next
  }
  private(set) var settings = AppearanceSettings()
  @ObservationIgnored private var reader = ThemeReader(source: .installed())
  @ObservationIgnored private var generation = 0
  var scheme: ColorScheme? {
    switch choices.syncTheme ? settings.mode : choices.mode {
    case 1: .light
    case 2: .dark
    default: nil
    }
  }
  func theme(for scheme: ColorScheme) -> EditorTheme {
    let dark = (self.scheme ?? scheme) == .dark
    let xcode = dark ? settings.dark : settings.light
    var result = choices.syncTheme ? xcode : ((dark ? choices.dark : choices.light) ?? xcode)
    if choices.syncFont {
      // A manual Light window can still follow the font of an Xcode forced to Dark.
      let fromDark: Bool
      switch settings.mode {
      case 2: fromDark = true
      case 1: fromDark = false
      default:
        fromDark =
          choices.syncTheme
          ? dark : NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      }
      let source = fromDark ? settings.dark : settings.light
      result.fonts = source.fonts
      if result.fonts[.plain] == nil { result.fonts[.plain] = source.codeFont }
    } else if let custom = choices.font {
      result.fonts = [.plain: custom]
    }
    return result
  }
  func refresh() async {
    guard choices.following else { return }
    let ticket = generation
    if let latest = await reader.changes(), ticket == generation, settings != latest {
      settings = latest
    }
  }
  func observe() async {
    while !Task.isCancelled {
      await refresh()
      do { try await Task.sleep(for: .milliseconds(1500), tolerance: .milliseconds(250)) } catch {
        return
      }
    }
  }
  #if UI_TEST
    func use(_ source: ThemeReader) {
      generation += 1
      reader = source
    }
  #endif
}
