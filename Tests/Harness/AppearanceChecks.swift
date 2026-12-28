import DiffsideReview
import DiffsideCore
import AppKit

// The writer uses an isolated disposable defaults domain. The production reader sees
// exactly the same cross-process update path it would see when Xcode publishes changes.
@MainActor func checkAppearance(_ m: Review, _ window: NSWindow) async throws {
  let domain = "local.diffside.appearance-test." + UUID().uuidString
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let settingsFile = root.appendingPathComponent("test.plist")
  let themeFile = root.appendingPathComponent("Appearance Fixture.xcworkspacecolortheme")
  let style = ThemeMonitor.shared
  let note = m.revision
  let selected = m.selection
  let settings = UserDefaults(suiteName: domain)!
  defer {
    style.choices = StyleChoices()
    style.use(ThemeReader(source: .installed()))
    settings.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
  func require(_ success: Bool, _ what: String) throws {
    if !success { throw Problem("Appearance failed: " + what) }
  }
  func until(_ what: String, _ success: () -> Bool) async throws {
    for _ in 0..<72 {
      if success() {
        try await Task.sleep(for: .milliseconds(180))
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Problem(
      "Timeout: " + what + "; got " + style.settings.dark.codeFont.name + " / "
        + String(style.settings.mode))
  }
  func writeTheme(_ lightness: Double) throws {
    let color: Fields = [
      "chroma": ["exact": 0.0], "hue": ["radians": 0.0], "lightness": ["exact": lightness],
    ]
    let saved: Fields = [
      "recipe": ["background": ["customColor": color], "colorScheme": "dark", "palette": Fields()]
    ]
    try JSONSerialization.data(withJSONObject: saved).write(to: themeFile, options: .atomic)
  }
  func publish(_ mode: Int, _ name: String, _ size: Double) throws {
    let theme: Fields = [
      "dark": ["savedRecipe": ["_0": XcodeThemes.recipeID("Appearance Fixture").uuidString]],
      "light": ["default": Fields()],
    ]
    let face: Fields = ["size": size, "variant": ["identifier": name]]
    let other: Fields = ["size": 11, "variant": ["identifier": "SFMono-Light"]]
    let contents: Fields = [
      "content": ["custom": ["dark": mode == 2 ? face : other, "light": mode == 1 ? face : other]]
    ]
    let fonts: [Any] = [
      ["code": Fields()], ["displayModes": [["standard": Fields()], contents] as [Any]],
    ]
    let config: Fields = [
      "IDEAppearance": mode,
      "DVTWorkspaceThemeSettings": try JSONSerialization.data(withJSONObject: theme),
      "DVTWorkspaceGlobalFontRecipe": try JSONSerialization.data(withJSONObject: ["fonts": fonts]),
    ]
    try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0).write(
      to: settingsFile)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
    task.arguments = ["import", domain, settingsFile.path]
    try task.run()
    task.waitUntilExit()
    try require(task.terminationStatus == 0, "isolated preferences")
  }
  func fonts(_ name: String, _ size: Double) -> Bool {
    let fonts = m.navigator.canvas?.renderedFonts ?? []
    return fonts.count == 2 && fonts.allSatisfy { $0.fontName == name && $0.pointSize == size }
  }
  let installed = XcodeThemes.installed()
  print(
    "Actual installed editor:", style.settings.dark.name, style.settings.dark.codeFont.name,
    style.settings.dark.codeFont.size)
  try writeTheme(0.25)
  try publish(2, "Menlo-Regular", 17)
  style.use(
    ThemeReader(source: XcodeThemes(user: root, builtIn: installed.builtIn), domain: domain))
  try await until("first switch") {
    fonts("Menlo-Regular", 17) && style.settings.dark.name == "Appearance Fixture"
  }
  let oldColor = m.navigator.canvas?.renderedBackground
  try writeTheme(0.37)
  try await until("same filename color change") {
    m.navigator.canvas?.renderedBackground != oldColor
  }
  try publish(1, "Monaco", 14)
  try await until("external font + appearance") {
    fonts("Monaco", 14) && style.scheme == .light
      && window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
  }
  style.setFontSync(false, scheme: .light)
  style.choices.font = EditorFont("Menlo-Bold", 16)
  try await until("manual font") { fonts("Menlo-Bold", 16) }
  try publish(2, "Menlo-Regular", 19)
  try await until("theme-only sync") { style.scheme == .dark && fonts("Menlo-Bold", 16) }
  style.setThemeSync(false)
  style.choices.mode = 1
  style.setFontSync(true, scheme: .light)
  try await until("font-only sync") { style.scheme == .light && fonts("Menlo-Regular", 19) }
  style.setFontSync(false, scheme: .light)
  try await until("remembered font") { fonts("Menlo-Bold", 16) }
  let frozen = style.theme(for: .light)
  try publish(2, "Monaco", 22)
  try await Task.sleep(for: .milliseconds(2050))
  try require(frozen == style.theme(for: .light) && fonts("Menlo-Bold", 16), "opt out")
  let saved = ThemeMonitor(defaults: settings)
  saved.choices = style.choices
  try require(ThemeMonitor(defaults: settings).choices == style.choices, "restore manual choices")
  style.setThemeSync(true)
  style.setFontSync(true, scheme: .dark)
  try await until("sync back on") { style.scheme == .dark && fonts("Monaco", 22) }
  try require(
    m.revision == note && m.selection == selected && m.viewed, "preserved diff and review marks")
  try require((m.navigator.canvas?.alignmentError ?? 200) < 1, "alignment on font change")
  print(
    "Live updates, independent settings, disabled sync, persistence, split alignment and unchanged Git revision passed"
  )
}
