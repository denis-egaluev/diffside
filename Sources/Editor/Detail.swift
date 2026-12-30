import DiffsideCore
import SwiftUI

struct Detail: View {
  let m: Review
  var body: some View {
    VStack(spacing: 0) {
      if let file = m.current {
        FileHeader(m: m, file: file)
        Divider()
      }
      if m.finding {
        FindBar(m: m, nav: m.navigator).id(m.id)
        Divider()
      }
      Group {
        if m.busy {
          ProgressView("Загрузка изменений…")
        } else if m.repo == nil {
          VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
            Text("Diffside").font(.largeTitle.bold())
            Text(m.problem ?? String(localized: "Откройте папку с репозиторием Git.")).foregroundStyle(
              .secondary)
            Button("Открыть репозиторий…", action: m.choose).controlSize(.large).buttonStyle(
              .borderedProminent)
            ForEach(m.library.value.recent.prefix(4), id: \.self) { path in
              Button((path as NSString).abbreviatingWithTildeInPath) { m.open(path) }.buttonStyle(
                .link)
            }
          }
        } else if let problem = m.problem {
          ContentUnavailableView {
            Label("Не удалось сравнить версии", systemImage: "exclamationmark.triangle")
          } description: {
            Text(problem).textSelection(.enabled)
          } actions: {
            if !m.commit.isEmpty {
              Button("Все коммиты") { m.chooseRef("", for: .commit) }
            } else {
              Button("Повторить", action: m.refresh)
            }
          }
        } else if m.current == nil {
          ContentUnavailableView {
            if m.includesLocal && !m.library.includeUnstaged {
              Label("Нет изменений для показа", systemImage: "line.3.horizontal.decrease.circle")
            } else {
              Label("Нет изменений", systemImage: "checkmark.circle")
            }
          } description: {
            if m.includesLocal && !m.library.includeUnstaged {
              Text("Непроиндексированные изменения скрыты в настройках.")
            } else if m.ignore {
              Text("Если не учитывать пробелы, различий нет.")
            } else if m.scope == .local {
              Text("Локальных изменений нет.")
            } else if m.hasSourceFilter {
              Text("В выбранной ветке нет изменений с момента расхождения с базовой.")
            } else {
              Text("Выберите другую ветку или откройте другую рабочую папку.")
            }
          } actions: {
            if m.includesLocal && !m.library.includeUnstaged {
              SettingsLink { Text("Настройки…") }
            } else if m.ignore {
              Button("Сравнить с учётом пробелов", action: m.toggleWhitespace)
            } else if m.scope == .local {
              if m.canChooseScope { Button("Показать коммиты ветки") { m.setScope(.all) } }
            } else if m.hasSourceFilter {
              Button("Показать локальные изменения") { m.setScope(.all) }
            } else {
              Button("Выбрать ветку") { m.showBranch = .target }
            }
          }
        } else if let data = m.preview {
          if let note = data.note {
            ContentUnavailableView(note, systemImage: "doc")
          } else if data.oldImage != nil || data.newImage != nil {
            Pictures(m: m, data: data, prepared: m.picture).id(ObjectIdentifier(m.picture))
          } else {
            NativeDiff(model: m).id(m.id)
          }
        } else {
          ProgressView().controlSize(.small)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .textBackgroundColor))
      if m.repo != nil {
        Divider()
        StatusBar(m: m, nav: m.navigator).id(m.id)
      }
    }
  }
}

private struct JumpPath: View {
  let file: Change
  private var folders: [String] {
    file.path.split(separator: "/").dropLast().map(String.init)
  }
  private var separator: some View {
    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(
      .tertiary)
  }
  private var filename: some View {
    HStack(spacing: 5) {
      FileGlyph(path: file.path)
      Text((file.path as NSString).lastPathComponent)
        .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
    }
  }
  private func trail(_ components: [String], abbreviated: Bool = false) -> some View {
    HStack(spacing: 5) {
      if abbreviated {
        Text("…").foregroundStyle(.secondary)
        separator
      }
      ForEach(components.indices, id: \.self) { i in
        FolderGlyph()
        Text(components[i]).foregroundStyle(.secondary)
        separator
      }
      filename
    }.fixedSize()
  }
  var body: some View {
    ViewThatFits(in: .horizontal) {
      if file.before != file.path {
        HStack(spacing: 6) {
          Text((file.before as NSString).lastPathComponent).foregroundStyle(.secondary)
          Image(systemName: "arrow.right")
          filename
        }.fixedSize()
      }
      trail(folders)
      if folders.count > 2 { trail(Array(folders.suffix(2)), abbreviated: true) }
      if folders.count > 1 { trail(Array(folders.suffix(1)), abbreviated: true) }
      filename
    }
    .font(.system(size: 11.5, weight: .medium))
    .help(file.before == file.path ? file.path : file.before + " → " + file.path)
  }
}

private struct FileHeader: View {
  let m: Review
  let file: Change
  var body: some View {
    HStack(spacing: 8) {
      Button(action: m.copyPath) { Image(systemName: "doc.on.doc").imageScale(.small) }
        .help("Скопировать относительный путь  ⇧⌘C")
      Divider().frame(height: 13)
      JumpPath(file: file)
      Spacer(minLength: 0)
      if file.status != "M" {
        Text(
          [
            "A": String(localized: "Добавлен"), "D": String(localized: "Удалён"), "R": String(localized: "Переименован"), "?": String(localized: "Не отслеживается"),
            "T": String(localized: "Тип файла изменён"),
            "U": String(localized: "Конфликт"),
          ][file.status] ?? file.status
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize()
      }
      Counts(plus: file.added, minus: file.removed)
      Button {
        m.newComment()
      } label: {
        Image(systemName: "bubble.left.and.text.bubble.right")
      }
      .accessibilityLabel(
        m.hasPicture ? String(localized: "Комментарий к изображению целиком") : String(localized: "Комментарий к файлу")
      )
      .accessibilityIdentifier("file.comment")
      .help(m.hasPicture ? String(localized: "Комментарий к изображению целиком  ⇧⌘M") : String(localized: "Комментарий к файлу  ⇧⌘M"))
      .disabled(!m.canReviewPreview)
      Divider().frame(height: 13)
      Toggle("Просмотрено", isOn: Binding(get: { m.viewed }, set: { _ in m.mark() }))
        .toggleStyle(.checkbox).disabled(!m.canReviewPreview).fixedSize().help(
          "Поставить или снять отметку «Просмотрено»  V")
      Button {
        m.advance(-1)
      } label: {
        Image(systemName: "chevron.up")
      }.help("Предыдущий файл  K")
      Button {
        m.advance(1)
      } label: {
        Image(systemName: "chevron.down")
      }.accessibilityIdentifier("file.next").accessibilityLabel("Следующий файл").help("Следующий файл  J")
    }.font(.system(size: 11.5)).controlSize(.small).buttonStyle(.borderless)
      .padding(.horizontal, 12).frame(height: 33)
      .background(Color(nsColor: .windowBackgroundColor))
  }
}

private struct StatusBar: View {
  let m: Review
  @Bindable var nav: Navigator
  @State private var keys = false
  @State private var reading: Int?
  var body: some View {
    HStack(spacing: 10) {
      if let d = m.diff, m.includesCommits {
        let title = m.commit.isEmpty ? String(localized: "Все коммиты · \(d.count)") : String(localized: "Коммит \(String(m.commit.prefix(8)))")
        RefButton(m: m, which: .commit, title: title).fixedSize().disabled(d.commits.isEmpty)
      }
      if m.ignore {
        Button(action: m.toggleWhitespace) {
          ViewThatFits(in: .horizontal) {
            Text("Без учёта пробелов").fixedSize()
            Image(systemName: "space").accessibilityLabel("Без учёта пробелов")
          }
        }.help("Сравнить с учётом пробелов")
      }
      Spacer(minLength: 1)
      if let reading, m.pending == reading, m.files.indices.contains(reading) {
        Text("Загрузка · \((m.files[reading].path as NSString).lastPathComponent)…")
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      } else if m.includesLocal && !m.library.includeUnstaged && m.refreshIssue == nil {
        Text("Непроиндексированные изменения скрыты").foregroundStyle(.secondary).lineLimit(1)
          .help("Непроиндексированные изменения скрыты в настройках.")
      } else if let message = m.refreshStatus {
        Text(message).foregroundStyle(m.refreshIssue == nil ? Color.secondary : Color.orange)
          .lineLimit(1).truncationMode(.middle).help(
            m.refreshIssue ?? (message + "\n" + m.refreshHelp))
      } else if let d = m.diff {
        ViewThatFits(in: .horizontal) {
          Text(
            String(d.start.prefix(7)) + " → " + (d.working ? String(localized: "Рабочая папка") : String(d.end.prefix(7)))
          )
          .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
          .fixedSize().help(d.start + " → " + (d.working ? String(localized: "Рабочая папка") : d.end))
          Color.clear.frame(width: 0, height: 0)
        }
      }
      if let selection = m.selection, m.current != nil, m.parts(at: selection).count > 1 {
        PartNavigation(m: m, selection: selection, parts: m.parts(at: selection))
      }
      if m.patch.hunks.count > 1 && m.preview != nil {
        Divider().frame(height: 13)
        HStack(spacing: 7) {
          Text("Блок \(min(nav.fragment+1,m.patch.hunks.count)) из \(m.patch.hunks.count)")
            .monospacedDigit().foregroundStyle(.secondary)
            .help("Блоки изменений в файле")
          Button {
            nav.jump(-1)
          } label: {
            Image(systemName: "chevron.up")
          }.help("Предыдущий блок изменений  P")
          Button {
            nav.jump(1)
          } label: {
            Image(systemName: "chevron.down")
          }.help("Следующий блок изменений  N")
        }.buttonStyle(.borderless).fixedSize()
      }
      if m.current != nil && m.hasNext {
        Button {
          m.mark(advance: true)
        } label: {
          ViewThatFits(in: .horizontal) {
            Label("Отметить и продолжить", systemImage: "checkmark.circle").fixedSize()
            Image(systemName: "checkmark.circle").accessibilityLabel("Отметить и открыть следующий файл")
          }
        }
        .buttonStyle(.borderless).disabled(!m.canReviewPreview).help(
          "Отметить и открыть следующий файл  ⇧V")
      }
      Button {
        keys.toggle()
      } label: {
        Image(systemName: "keyboard")
      }.buttonStyle(.borderless)
        .help("Сочетания клавиш").popover(isPresented: $keys) { KeyboardHelp(images: m.hasPicture) }
    }.font(.system(size: 11.5)).controlSize(.small)
      .padding(.horizontal, 12).frame(height: 34).background(Color(nsColor: .windowBackgroundColor))
      .task(id: m.pending) {
        reading = nil
        guard let index = m.pending, m.preview != nil else { return }
        do {
          try await Task.sleep(for: .milliseconds(300))
          reading = index
        } catch { return }
      }
  }
}

private struct KeyboardHelp: View {
  let images: Bool
  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 9) {
      ForEach(
        [
          [String(localized: "Новая вкладка"), "⌘T"], [String(localized: "Следующая вкладка"), "⌃⇥"], [String(localized: "Следующий или предыдущий файл"), "J / K"],
          images ? [String(localized: "Панель ревью"), "⌥⌘R"] : [String(localized: "Следующий или предыдущий блок"), "N / P"], [String(localized: "Поставить или снять отметку «Просмотрено»"), "V"],
          [String(localized: "Отметить и открыть следующий файл"), "⇧V"], [String(localized: "Свернуть / развернуть папку"), "← / →"],
          [String(localized: "Раскрыть или свернуть папку"), "↩"],
          [String(localized: "Перейти к файлу"), "⌘P"], [String(localized: "Комментарий к файлу"), "⇧⌘M"],
          [String(localized: "Следующий непрочитанный ответ"), "⌥⌘J"],
          images ? [String(localized: "Выделить область"), "⌥⇧⌘M"] : [String(localized: "Панель ревью"), "⌥⌘R"],
          images ? [String(localized: "Рядом / разница / шторка"), "⌘1 / ⌘2 / ⌘3"] : [String(localized: "Одна или две колонки"), "⌘1 / ⌘2"],
          images ? [String(localized: "Отменить выделение"), "Esc"] : [String(localized: "Найти…"), "⌘F"],
          [String(localized: "Показать или скрыть список файлов"), "⌘B"], [String(localized: "Обновить сравнение"), "⌘R"], [String(localized: "Открыть репозиторий"), "⌘O"],
        ], id: \.first
      ) { row in
        GridRow {
          Text(row[0])
          Text(row[1]).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
        }
      }
    }.padding(16)
  }
}

private struct FindBar: View {
  let m: Review
  @Bindable var nav: Navigator
  @FocusState private var active: Bool
  var body: some View {
    HStack {
      Spacer()
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Найти в изменениях", text: $nav.query)
        .focused($active).textFieldStyle(.roundedBorder).frame(maxWidth: 310)
        .onSubmit { nav.find(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
      if !nav.query.isEmpty {
        Text(nav.total == 0 ? String(localized: "Нет совпадений") : String(localized: "\(nav.match) из \(nav.total)")).foregroundStyle(
          .secondary
        ).monospacedDigit()
      }
      ControlGroup {
        Button {
          nav.find(-1)
        } label: {
          Image(systemName: "chevron.left")
        }
        Button {
          nav.find(1)
        } label: {
          Image(systemName: "chevron.right")
        }
      }.fixedSize().disabled(nav.total == 0)
      Button("Готово", action: m.closeFind)
    }.padding(.horizontal, 14).padding(.vertical, 8).onAppear { active = true }.onChange(
      of: m.focusFind
    ) { _, _ in active = true }
  }
}

private struct PartNavigation: View {
  let m: Review
  let selection: Int
  let parts: [Int]

  var body: some View {
    if let position = parts.firstIndex(of: selection) {
      HStack(spacing: 7) {
        Text("Часть \(position + 1) из \(parts.count)").monospacedDigit()
        Button { m.select(parts[(position + parts.count - 1) % parts.count]) } label: {
          Image(systemName: "chevron.left")
        }.accessibilityLabel("Предыдущая часть")
        Button { m.select(parts[(position + 1) % parts.count]) } label: {
          Image(systemName: "chevron.right")
        }.accessibilityLabel("Следующая часть").accessibilityIdentifier("file.nextPart")
      }
      .buttonStyle(.borderless).fixedSize().help(description)
      .accessibilityValue(description)
    }
  }

  private var description: String {
    switch m.current?.layer {
    case .commits: String(localized: "Изменения из коммитов ветки")
    case .staged: String(localized: "Проиндексированные изменения")
    case .unstaged: String(localized: "Непроиндексированные изменения")
    case nil: ""
    }
  }
}
