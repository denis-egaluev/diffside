import SwiftUI

struct AppearancePane: View {
  @Bindable var style: ThemeMonitor
  let m: Review
  @Environment(\.colorScheme) private var system
  private var selected: EditorTheme { style.theme(for: system) }
  private var face: EditorFont { selected.codeFont }
  private var zoom: CGFloat { CGFloat(m.prefs.size - 13) }
  private var effectiveSize: String { face.resolve(offset: zoom).pointSize.formatted() }
  private var actualScheme: ColorScheme { style.scheme ?? system }
  private var typefaces: [String] {
    let sf = ["Light", "Regular", "Medium", "Semibold", "Bold", "RegularItalic"].map {
      "SFMono-" + $0
    }
    let others = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
    let names = sf + others.sorted()
    return names.contains(face.name) ? names : [face.name] + names
  }

  private func title(_ name: String) -> String {
    if name.hasPrefix("SFMono-") {
      return "SF Mono "
        + name.dropFirst(7).replacingOccurrences(of: "RegularItalic", with: "Italic")
    }
    return NSFont(name: name, size: 12)?.displayName ?? name
  }

  private var pointSize: Binding<Double> {
    Binding(
      get: { face.size },
      set: { value in
        guard value.isFinite else { return }
        m.prefs.size = 13
        style.choices.font = EditorFont(face.name, max(6, min(96, value)))
      })
  }

  private func themePicker(dark: Bool) -> some View {
    let current = dark ? style.choices.dark : style.choices.light
    var options = style.catalog.filter { $0.dark == dark }
    if let current, !options.contains(where: { $0.name == current.name }) {
      options.insert(current, at: 0)
    }
    let themes = options
    let label = style.choices.mode == 0 ? (dark ? String(localized: "Тёмная тема") : String(localized: "Светлая тема")) : String(localized: "Тема редактора")
    return Picker(
      label,
      selection: Binding(
        get: { current?.name ?? "" },
        set: { name in
          guard let choice = themes.first(where: { $0.name == name }) else { return }
          if dark { style.choices.dark = choice } else { style.choices.light = choice }
        })
    ) {
      ForEach(themes, id: \.name) { entry in Text(entry.name).tag(entry.name) }
    }
  }

  private var height: CGFloat {
    let extraTheme: CGFloat =
      style.choices.syncTheme
      ? (selected.approximate ? 44 : 0) : (style.choices.mode == 0 ? 82 : 43)
    return 371 + extraTheme + (style.choices.syncFont ? 0 : 42) + (zoom == 0 ? 0 : 40)
  }

  var body: some View {
    Form {
      Section {
        CodeSample(theme: selected, zoom: zoom)
          .listRowInsets(EdgeInsets())
      }
      Section {
        Toggle(
          "Использовать тему Xcode",
          isOn: Binding(get: { style.choices.syncTheme }, set: style.setThemeSync)
        )
        .toggleStyle(.switch)
        if style.choices.syncTheme {
          LabeledContent(
            "Тема редактора", value: (selected.approximate ? "≈ " : "") + selected.name)
          if selected.approximate {
            Text(
              "Некоторые цвета могут отличаться от оригинала. Чтобы точнее воспроизвести тему, задайте цвета вручную и сохраните её в Xcode."
            ).font(.caption).foregroundStyle(.secondary)
          }
        } else {
          Picker("Оформление окна", selection: $style.choices.mode) {
            Text("Как в системе").tag(0)
            Text("Светлое").tag(1)
            Text("Тёмное").tag(2)
          }.pickerStyle(.segmented)
          if style.choices.mode != 2 { themePicker(dark: false) }
          if style.choices.mode != 1 { themePicker(dark: true) }
        }
      }
      Section {
        Toggle(
          "Использовать шрифт и размер из Xcode",
          isOn: Binding(
            get: { style.choices.syncFont },
            set: { style.setFontSync($0, scheme: actualScheme) }
          )
        ).toggleStyle(.switch)
        if style.choices.syncFont {
          LabeledContent(
            "Шрифт редактора", value: String(localized: "\(title(face.name)) · \(face.size.formatted()) пт"))
        } else {
          Picker(
            "Шрифт редактора",
            selection: Binding(
              get: { face.name },
              set: { style.choices.font = EditorFont($0, face.size) }
            )
          ) {
            ForEach(typefaces, id: \.self) { name in Text(title(name)).tag(name) }
          }
          LabeledContent("Размер шрифта") {
            HStack(spacing: 6) {
              TextField("Размер шрифта", value: pointSize, format: .number)
                .labelsHidden().multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                .frame(width: 64)
              Text("пт").foregroundStyle(.secondary).fixedSize()
              Stepper("Размер шрифта", value: pointSize, in: 6...96, step: 0.5).labelsHidden()
            }.fixedSize()
          }
        }
        if zoom != 0 {
          LabeledContent("Размер на экране · \(effectiveSize) пт") {
            Button("Сбросить масштаб") { m.prefs.size = 13 }
          }
        }
      } footer: {
        Text("Изменения сразу применяются в Diffside. Настройки Xcode остаются прежними.").font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 510, height: height)
    .task { await style.loadCatalog() }
  }
}
