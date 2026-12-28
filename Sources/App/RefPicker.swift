import DiffsideCore
import AppKit
import SwiftUI

struct RefPicker: View {
  let m: Review
  let which: RefKind
  @State private var query = ""
  @FocusState private var active: Bool
  private var selected: String {
    which == .base ? m.base : which == .target ? m.target : m.commit
  }
  private var items: [Ref] {
    var all = which == .commit ? m.diff?.commits ?? [] : m.repo?.info.refs ?? []
    if which == .target { all.insert(Ref(name: m.ref("HEAD") + " · HEAD", ref: "HEAD"), at: 0) }
    if which == .commit { all.insert(Ref(name: String(localized: "Все коммиты"), ref: ""), at: 0) }
    return all.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.ref.localizedCaseInsensitiveContains(query)
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      TextField(which == .commit ? String(localized: "Найти коммит") : String(localized: "Найти ветку"), text: $query)
        .textFieldStyle(.roundedBorder).padding(10).focused($active)
        .onSubmit { if let r = items.first { m.chooseRef(r.ref, for: which) } }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(items, id: \.ref) { item in
            ChoiceRow(item: item, selected: item.ref == selected, commit: which == .commit) {
              m.chooseRef(item.ref, for: which)
            }
          }
          if items.isEmpty { Text("Ничего не найдено").foregroundStyle(.secondary).padding() }
        }.padding(6)
      }
    }
    .frame(width: which == .commit ? 505 : 428, height: 380)
    .onAppear { active = true }
  }
}
private struct ChoiceRow: View {
  let item: Ref
  let selected: Bool
  let commit: Bool
  let action: () -> Void
  @State private var over = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if commit && !item.ref.isEmpty {
          Text(item.ref.prefix(8)).font(.system(.caption, design: .monospaced)).foregroundStyle(
            .secondary)
        } else {
          Image(
            systemName: item.ref.hasPrefix("refs/remotes/")
              ? "externaldrive" : "arrow.triangle.branch"
          ).foregroundStyle(.secondary)
        }
        Text(item.name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
        .background(
          over ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).onHover { over = $0 }.help(item.name)
  }
}
