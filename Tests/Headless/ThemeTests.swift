import Testing
import AppKit

struct AppearanceTests {
  @Test("Legacy and current Xcode themes, font scaling and colors")
  @MainActor func parseThemes() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "DiffsideStyle-" + UUID().uuidString)
    let user = temp.appendingPathComponent("user")
    let builtin = temp.appendingPathComponent("builtin")
    try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: builtin, withIntermediateDirectories: true)
    let loader = XcodeThemes(user: user, builtIn: builtin)
    let classic: Fields = [
      "DVTSourceTextBackground": "0.2 0.25 0.3 1",
      "DVTSourceTextSyntaxFonts": [
        "xcode.syntax.plain": "Menlo-Regular - 13.5", "xcode.syntax.comment": "Menlo-Italic - 13.5",
      ],
      "DVTSourceTextSyntaxColors": ["xcode.syntax.keyword": "1 0.25 0.5 1"],
    ]
    let plist = try PropertyListSerialization.data(
      fromPropertyList: classic, format: .xml, options: 0)
    try plist.write(to: user.appendingPathComponent("Sample.xccolortheme"))
    let legacy = loader.read(XcodePreferences(dark: "Sample.xccolortheme"))
    try #require(
      legacy.dark.codeFont == EditorFont("Menlo-Regular", 13.5)
        && legacy.dark.fonts[.comment]?.name == "Menlo-Italic", "legacy fonts")
    try #require(legacy.dark.colors[.keyword] == Ink(1, 0.25, 0.5), "legacy color")
    try #require(legacy.dark.codeFont.resolve(offset: 2).pointSize == 15.5, "relative zoom")
    try #require(
      XcodeThemes.recipeID("Big Mountain").uuidString == "570CF0E6-7649-585C-9EE1-0C528D821093",
      "recipe identifier")

    func json(_ data: Fields) throws -> Data { try JSONSerialization.data(withJSONObject: data) }
    let color: Fields = [
      "chroma": ["exact": 0.217188138506962], "hue": ["radians": 0.528777673324369],
      "lightness": ["exact": 0.6587431454744456], "opacity": 1,
    ]
    let bg: Fields = [
      "chroma": ["exact": 0], "hue": ["radians": 0], "lightness": ["exact": 0.2768459548046587],
    ]
    let saved: Fields = [
      "recipe": [
        "background": ["customColor": bg], "colorScheme": "dark",
        "palette": ["colorOverrides": ["keyword": ["color": color]]],
      ]
    ]
    for name in ["Other", "Моя тема"] {
      try json(saved).write(to: user.appendingPathComponent(name + ".xcworkspacecolortheme"))
    }
    let choice: Fields = [
      "dark": ["savedRecipe": ["_0": XcodeThemes.recipeID("Моя тема").uuidString]],
      "light": ["default": Fields()],
    ]
    let d: Fields = ["size": 19.5, "variant": ["identifier": "Menlo-Regular"]]
    let l: Fields = ["size": 14, "variant": ["identifier": "SFMono-Light"]]
    let face: Fields = ["content": ["custom": ["dark": d, "light": l]]]
    let fonts: [Any] = [
      ["prose": Fields()], ["displayModes": []], ["code": Fields()],
      ["displayModes": [["standard": Fields()], face] as [Any]],
    ]
    let fontData = try json([
      "fonts": fonts,
      "darkOverrides": [
        "keyword", ["size": 18, "variant": ["identifier": "Menlo-Bold"]] as Fields,
      ] as [Any],
    ])
    let p = XcodePreferences(
      mode: 2, themes: try json(choice), fonts: fontData, dark: "Sample.xccolortheme")
    let result = loader.read(p)
    try #require(result.dark.name == "Моя тема", "selected by UUID, not legacy settings or order")
    try #require(
      result.dark.codeFont == EditorFont("Menlo-Regular", 19.5)
        && result.light.codeFont == EditorFont("SFMono-Light", 14), "code faces")
    try #require(result.dark.fonts[.keyword] == EditorFont("Menlo-Bold", 18), "token font")
    let ink = result.dark.colors[.keyword]!
    try #require(
      [ink.red, ink.green, ink.blue].map { Int(round($0 * 255)) } == [251, 73, 52], "OKLCH")
    try #require(Int((result.dark.colors[.paper]!.green * 255).rounded()) == 40, "background")
    try #require(
      result.light.codeFont.resolve().fontName.lowercased().contains("light"), "SF Mono variant")
    let bad = loader.read(XcodePreferences(themes: Data("bad".utf8), fonts: Data()))
    try #require(bad.dark.codeFont.resolve().pointSize > 0, "safe fallback")
    print("Theme parsing, token fonts, zoom, appearance and color conversion passed")
  }
}
