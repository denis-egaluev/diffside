import AppKit
import CryptoKit
import Foundation

// A small value snapshot crosses from the preference reader to AppKit.
// Values are in sRGB, matching the hex fields in Xcode's Appearance settings.
struct Ink: Equatable, Sendable, Codable {
  let red, green, blue, alpha: Double
  init(_ r: Double, _ g: Double, _ b: Double, _ opacity: Double = 1) {
    red = r
    green = g
    blue = b
    alpha = opacity
  }
  init(hex: UInt32) {
    self.init(Double(hex >> 16) / 255, Double((hex >> 8) & 255) / 255, Double(hex & 255) / 255)
  }
  var color: NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
  }
  func mixed(with other: Ink, amount: Double) -> Ink {
    Ink(
      red + (other.red - red) * amount, green + (other.green - green) * amount,
      blue + (other.blue - blue) * amount)
  }
  init?(legacy: String) {
    let v = legacy.split(separator: " ").compactMap { Double($0) }
    guard v.count == 4, v.allSatisfy(\.isFinite) else { return nil }
    self.init(v[0], v[1], v[2], v[3])
  }

  // Xcode 27 stores exact OKLCH components with hue in radians. Decode to
  // linear sRGB first, then apply the sRGB transfer function.
  init?(workspace: Fields) {
    let value =
      workspace.nested("color") ?? workspace.nested("colorWithOpacity")
      ?? workspace.nested("customColor") ?? workspace.nested("custom") ?? workspace
    guard let light = value.nested("lightness")?["exact"] as? Double,
      let chroma = value.nested("chroma")?["exact"] as? Double,
      let angle = value.nested("hue")?["radians"] as? Double
    else { return nil }
    let a = chroma * cos(angle)
    let b = chroma * sin(angle)
    func cube(_ x: Double) -> Double { x * x * x }
    let l = cube(light + 0.3963377774 * a + 0.2158037573 * b)
    let m = cube(light - 0.1055613458 * a - 0.0638541728 * b)
    let s = cube(light - 0.0894841775 * a - 1.2914855480 * b)
    func encode(_ x: Double) -> Double {
      min(1, max(0, x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055))
    }
    self.init(
      encode(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
      encode(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
      encode(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s),
      value["opacity"] as? Double ?? 1)
  }
}

typealias Fields = [String: Any]
extension Dictionary where Key == String, Value == Any {
  fileprivate func nested(_ key: String) -> Fields? { self[key] as? Fields }
  fileprivate static func json(_ data: Data?) -> Fields? {
    guard let data else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? Fields
  }
}

struct EditorFont: Equatable, Sendable, Codable {
  var name: String
  var size: Double
  init(_ name: String, _ size: Double) {
    self.name = name
    self.size = size
  }
  init?(legacy: String) {
    guard let i = legacy.range(of: " - ", options: .backwards),
      let n = Double(legacy[i.upperBound...]), n.isFinite, n > 0
    else { return nil }
    self.init(String(legacy[..<i.lowerBound]), n)
  }
  init?(recipe: Fields, base: EditorFont?) {
    let variant = recipe.nested("variant")
    let name = variant?["identifier"] as? String ?? recipe["identifier"] as? String
    let size = recipe["size"] as? Double
    guard name != nil || size != nil else { return nil }
    self.init(name ?? base?.name ?? "SFMono-Regular", size ?? base?.size ?? 12)
  }
  func resolve(offset: CGFloat = 0) -> NSFont {
    let points = max(6, min(144, size + offset))
    if let exact = NSFont(name: name, size: points) { return exact }
    let variant = name.lowercased()
    let weights: [(String, NSFont.Weight)] = [
      ("ultralight", .ultraLight), ("thin", .thin), ("light", .light),
      ("medium", .medium), ("semibold", .semibold), ("bold", .bold), ("heavy", .heavy),
      ("black", .black),
    ]
    let weight = weights.first { variant.contains($0.0) }?.1 ?? .regular
    let fallback = NSFont.monospacedSystemFont(ofSize: points, weight: weight)
    if variant.contains("italic") || variant.contains("oblique") {
      return NSFontManager.shared.convert(fallback, toHaveTrait: .italicFontMask)
    }
    return fallback
  }
}

enum SyntaxKey: String, CaseIterable, Sendable, Codable {
  case paper, selection, gutter
  case plain = "plainText"
  case keyword
  case attribute = "keyword.attribute"
  case number, string, comment
  case declaration = "memberDeclaration"
  case typeDeclaration
  case type = "projectType.type"
  case systemType = "otherType.type"
  case function = "projectMember.function"
  var legacy: String {
    switch self {
    case .declaration: "declaration.other"
    case .typeDeclaration: "declaration.type"
    case .plain: "plain"
    case .attribute: "attribute"
    case .type: "identifier.type"
    case .systemType: "identifier.type.system"
    case .function: "identifier.function"
    default: rawValue
    }
  }
  func lookup(in values: Fields) -> Fields? {
    if let exact = values.nested(rawValue) { return exact }
    switch self {
    case .type: return values.nested("projectType") ?? values.nested("projectType.class")
    case .systemType: return values.nested("otherType") ?? values.nested("otherType.class")
    case .function: return values.nested("projectMember")
    case .selection: return values.nested("selectedTextBackgroundColor")
    case .gutter: return values.nested("lineNumber") ?? values.nested("invisibles")
    default: return nil
    }
  }
}

struct EditorTheme: Equatable, Sendable, Codable {
  var name: String
  var dark: Bool
  var colors: [SyntaxKey: Ink] = [:]
  var fonts: [SyntaxKey: EditorFont] = [:]
  var codeFont: EditorFont { fonts[.plain] ?? EditorFont("SFMono-Regular", dark ? 15 : 12) }
  var approximate = false

  mutating func applyFontRecipe(_ recipe: Fields, side: String) {
    // Non-string keyed dictionaries are encoded as alternating key/value arrays.
    func entry(_ values: Any?, key: String) -> Fields? {
      if let map = values as? Fields { return map.nested(key) }
      guard let pairs = values as? [Any] else { return nil }
      for i in stride(from: 0, to: pairs.count - 1, by: 2) {
        if (pairs[i] as? Fields)?[key] != nil || pairs[i] as? String == key {
          return pairs[i + 1] as? Fields
        }
      }
      return nil
    }
    let code = entry(recipe["fonts"], key: "code")
    let mode = entry(code?["displayModes"], key: "standard")
    let content = mode?.nested("content")
    if let custom = content?.nested("custom"),
      let face = EditorFont(recipe: custom.nested(side) ?? custom, base: codeFont)
    {
      fonts = [.plain: face]
    } else if content != nil {
      fonts = [.plain: EditorFont("SFMono-Regular", 12)]
    }
    var overrides = recipe.nested(side + "Overrides") ?? [:]
    if let pairs = recipe[side + "Overrides"] as? [Any] {
      for i in stride(from: 0, to: pairs.count - 1, by: 2) {
        if let key = pairs[i] as? String { overrides[key] = pairs[i + 1] }
      }
    }
    for key in SyntaxKey.allCases {
      if let spec = key.lookup(in: overrides), let face = EditorFont(recipe: spec, base: codeFont) {
        fonts[key] = face
      }
    }
  }

  mutating func applyLegacy(_ theme: Fields) {
    let syntax = theme.nested("DVTSourceTextSyntaxColors") ?? [:]
    let variants = theme.nested("DVTSourceTextSyntaxFonts") ?? [:]
    let special: [SyntaxKey: String] = [
      .paper: "DVTSourceTextBackground", .selection: "DVTSourceTextSelectionColor",
      .gutter: "DVTSourceTextInvisiblesColor",
    ]
    for key in SyntaxKey.allCases {
      let identifier = "xcode.syntax." + key.legacy
      let raw = special[key].flatMap { theme[$0] } ?? syntax[identifier]
      if let raw = raw as? String, let ink = Ink(legacy: raw) { colors[key] = ink }
      if let raw = variants[identifier] as? String, let face = EditorFont(legacy: raw) {
        fonts[key] = face
      }
    }
    if let paper = colors[.paper] {
      dark = paper.green * 0.7 + paper.red * 0.2 + paper.blue * 0.1 < 0.5
    }
  }

  mutating func applyWorkspace(_ recipe: Fields) {
    if let scheme = recipe["colorScheme"] as? String { dark = scheme == "dark" }
    let palette = recipe.nested("palette") ?? [:]
    let overrides = palette.nested("colorOverrides") ?? [:]
    let primary = palette.nested("primary").flatMap { Ink(workspace: $0) }
    let secondary = palette.nested("secondary").flatMap { Ink(workspace: $0) }
    if let paper = recipe.nested("background").flatMap({ Ink(workspace: $0) }) {
      colors[.paper] = paper
    }
    if let primary { colors[.keyword] = primary }
    if let secondary, let primary {
      let text = colors[.plain] ?? Ink(hex: dark ? 0xFFFFFF : 0x151515)
      let accent = secondary.mixed(with: primary, amount: 0.22)
      colors[.type] = accent.mixed(with: text, amount: 0.62)
      colors[.function] = accent.mixed(with: text, amount: 0.54)
    }
    for key in SyntaxKey.allCases {
      if let spec = key.lookup(in: overrides), let ink = Ink(workspace: spec) { colors[key] = ink }
    }
    if overrides["keyword"] == nil || overrides["plainText"] == nil || overrides["string"] == nil {
      approximate = true
    }
  }
}

struct AppearanceSettings: Equatable, Sendable {
  var mode: Int = 0
  var dark = EditorTheme(name: "Diffside", dark: true)
  var light = EditorTheme(name: "Diffside", dark: false)
}

struct XcodePreferences: Equatable, Sendable {
  var mode: Int = 0
  var themes: Data?
  var fonts: Data?
  var dark: String?
  var light: String?

  static func read(domain: String = "com.apple.dt.Xcode") -> Self {
    func value(_ key: String) -> Any? {
      CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }
    func json(_ key: String) -> Data? {
      let item = value(key)
      return item as? Data ?? (item as? String).map { Data($0.utf8) }
    }
    return Self(
      mode: value("IDEAppearance") as? Int ?? 0,
      themes: json("DVTWorkspaceThemeSettings"), fonts: json("DVTWorkspaceGlobalFontRecipe"),
      dark: value("XCFontAndColorCurrentDarkTheme") as? String,
      light: value("XCFontAndColorCurrentTheme") as? String)
  }
}

struct XcodeThemes: Sendable {
  let user: URL
  let builtIn: URL
  func catalog() -> [EditorTheme] {
    var names = Set<String>()
    for directory in [builtIn, user] {
      let files =
        (try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
      for file in files
      where ["xccolortheme", "xcworkspacecolortheme"].contains(file.pathExtension) {
        names.insert(file.deletingPathExtension().lastPathComponent)
      }
    }
    return names.sorted().compactMap { name in
      let entry = read(XcodePreferences(dark: name + ".xccolortheme")).dark
      return entry.name == name ? entry : nil
    }
  }
  static func installed() -> Self {
    let app =
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")
      ?? URL(fileURLWithPath: "/Applications/Xcode.app")
    return Self(
      user: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Developer/Xcode/UserData/FontAndColorThemes"),
      builtIn: app.appendingPathComponent(
        "Contents/SharedFrameworks/DVTUserInterfaceKit.framework/Resources/FontAndColorThemes"))
  }

  // Xcode uses a name-based UUID for the basename of a saved workspace recipe.
  // SHA-1 is required by UUIDv5, this is a file identifier only.
  static func recipeID(_ name: String) -> UUID {
    let namespace = UUID(uuidString: "B1FE9A0C-7E4D-4D5E-9C5F-1D7B2A0E63A1")!.uuid
    let data = withUnsafeBytes(of: namespace) { Data($0) } + Data(name.utf8)
    var bytes = Array(Insecure.SHA1.hash(data: data).prefix(16))
    bytes[6] = (bytes[6] & 15) | 0x50
    bytes[8] = (bytes[8] & 63) | 0x80
    return NSUUID(uuidBytes: bytes) as UUID
  }

  func read(_ prefs: XcodePreferences) -> AppearanceSettings {
    let modern = Fields.json(prefs.themes)
    let font = Fields.json(prefs.fonts)
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: user, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    let saved = files.filter { $0.pathExtension == "xcworkspacecolortheme" }
    func load(_ url: URL) -> Data? {
      guard
        let info = try? url.resourceValues(forKeys: [
          .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey,
        ]),
        info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) < 2_000_000
      else { return nil }
      return try? Data(contentsOf: url)
    }
    func resolve(dark: Bool) -> EditorTheme {
      let side = dark ? "dark" : "light"
      let selected = modern?.nested(side)
      let legacy = dark ? prefs.dark : prefs.light
      let stem = legacy.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
      let choice = selected?.nested("savedRecipe")?["_0"] as? String
      let id = choice.flatMap(UUID.init(uuidString:))
      let workspace = saved.first { url in
        let name = url.deletingPathExtension().lastPathComponent
        if let id { return Self.recipeID(name) == id }
        if let choice { return choice == name }
        return selected == nil && stem == name
      }
      let label = dark ? "Dark" : "Light"
      let standard = "Default (\(label))"
      let preset = selected.flatMap { selection -> String? in
        for field in ["preset", "builtIn", "builtin", "standard", "classic"] {
          if let s = selection[field] as? String { return s }
          if let d = selection.nested(field) {
            if let label = d["_0"] as? String { return label }
            if let nested = d.nested("_0") { return nested["name"] as? String ?? nested.keys.first }
            return d["name"] as? String ?? d.keys.first
          }
        }
        return selection.keys.first
      }
      let name =
        workspace?.deletingPathExtension().lastPathComponent
        ?? (selected == nil || choice != nil ? stem : nil)
      let normalized = (preset ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
      let alias = [
        "default": standard, "standard": standard, "xcode": standard, "xcode26": standard,
        "xcode9": "Classic (\(label))",
        "classic": "Classic (\(label))", "highcontrast": "High Contrast (\(label))",
        "civic": "Civic", "dusk": "Dusk", "sunset": "Sunset", "lowkey": "Low Key",
        "spartan": "Spartan", "bare": "Bare", "basic": "Basic", "printing": "Printing",
      ][normalized]
      let filename = name ?? alias ?? standard
      var theme = EditorTheme(name: filename, dark: dark)
      let file = filename + ".xccolortheme"
      let custom = name != nil ? files.first(where: { $0.lastPathComponent == file }) : nil
      let builtin = builtIn.appendingPathComponent(file)
      if let data = custom.flatMap(load) ?? load(builtin)
        ?? load(builtIn.appendingPathComponent(standard + ".xccolortheme")),
        let fields = (try? PropertyListSerialization.propertyList(from: data, format: nil))
          as? Fields
      {
        theme.applyLegacy(fields)
      } else {
        theme.name = "Diffside"
        theme.approximate = true
      }
      if let workspace, let recipe = Fields.json(load(workspace))?.nested("recipe") {
        theme.name = workspace.deletingPathExtension().lastPathComponent
        theme.applyWorkspace(recipe)
      } else if let inline = selected?.nested("recipe") {
        theme.applyWorkspace(inline.nested("_0") ?? inline)
      } else if selected != nil && alias == nil {
        theme.approximate = true
        if name == nil, let preset { theme.applyPreset(preset, side: side) }
      }
      if let font { theme.applyFontRecipe(font, side: side) }
      return theme
    }
    return AppearanceSettings(
      mode: prefs.mode, dark: resolve(dark: true), light: resolve(dark: false))
  }
}

extension EditorTheme {
  // Xcode generates these colors internally and does not export a theme file
  // unless the user saves a custom theme. Only use these for named presets.
  mutating func applyPreset(_ name: String, side: String) {
    let palettes: [String: (String, UInt32, UInt32, UInt32, UInt32)] = [
      "sakura": ("Sakura", 0x381335, 0xF992C1, 0xEE65E4, 0xBF4094),
      "ember": ("Ember", 0x421506, 0xF58F74, 0xFFC288, 0xB74422),
      "sunrise": ("Sunrise", 0x342206, 0xF3AB22, 0xFA7DA4, 0x975C0B),
      "midnight": ("Midnight", 0x022B3C, 0xB0ABFA, 0x42DBE4, 0x6341AD),
      "neonnoir": ("Neon Noir", 0x17284C, 0xBEA2FF, 0xDEA5F5, 0x7645B4),
      "cobalt": ("Cobalt", 0x092846, 0x26D5DE, 0x81B1FF, 0x006CBA),
      "coralreef": ("Coral Reef", 0x003531, 0x1CE2A8, 0x49D4E1, 0x007A65),
      "emerald": ("Emerald", 0x163415, 0xEEB034, 0xCBD941, 0x616B09),
    ]
    guard let match = palettes[name.lowercased().filter(\.isLetter)] else { return }
    self.name = match.0
    dark = side == "dark"
    let accent = Ink(hex: dark ? match.2 : match.4)
    colors[.paper] =
      dark ? Ink(hex: match.1) : Ink(hex: 0xffffff).mixed(with: accent, amount: 0.045)
    colors[.keyword] = accent
    colors[.declaration] = dark ? Ink(hex: match.3) : accent
    colors[.type] = accent.mixed(with: Ink(hex: dark ? 0xFFFFFF : 0), amount: 0.25)
  }
}
