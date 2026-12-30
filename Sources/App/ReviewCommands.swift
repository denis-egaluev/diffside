import DiffsideCore
import AppKit
import SwiftUI

struct ReviewCommands: Commands {
  let tabs: ReviewTabs
  private var m: Review { tabs.active }
  let style: ThemeMonitor
  @Environment(\.colorScheme) var colors
  private var themeLabel: String {
    let current = style.theme(for: colors)
    let font = current.codeFont
    let size = font.resolve(offset: CGFloat(m.prefs.size - 13)).pointSize.formatted()
    let prefix = current.approximate ? "≈ " : ""
    return prefix + current.name + " · " + font.name + " " + size
  }
  var body: some Commands {
    @Bindable var m = tabs.active
    CommandGroup(replacing: .appInfo) {
      Button("О приложении Diffside") {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        let channel = info?["DiffsideReleaseChannel"] as? String
        let label = [version, channel].compactMap { $0 }.joined(separator: " ")
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: label])
      }
      #if DIFFSIDE_SPARKLE
        CheckForUpdates()
      #endif
    }
    CommandGroup(after: .newItem) {
      if !m.showingWelcome {
        Button("Новая вкладка") { tabs.newTab() }.keyboardShortcut("t")
        if tabs.items.count > 1 {
          Button("Закрыть вкладку") { tabs.close(m) }
          Button("Предыдущая вкладка") { tabs.step(-1) }.keyboardShortcut(
            "[", modifiers: [.command, .shift])
          Button("Следующая вкладка") { tabs.step(1) }.keyboardShortcut(
            "]", modifiers: [.command, .shift])
        }
        Divider()
      }
      Button("Открыть репозиторий…", action: m.choose).keyboardShortcut("o")
      if !m.showingWelcome {
        Button("Обновить", action: m.refresh).keyboardShortcut("r")
        Divider()
        Button("Показать в Finder", action: m.reveal).keyboardShortcut(
          "r", modifiers: [.command, .shift])
        Button("Скопировать путь", action: m.copyPath).keyboardShortcut(
          "c", modifiers: [.command, .shift])
      }
    }
    CommandGroup(after: .textEditing) {
      if !m.showingWelcome {
        Button("Найти…", action: m.find).keyboardShortcut("f").disabled(m.hasPicture)
        Button("Перейти к файлу…", action: m.searchFiles).keyboardShortcut("p")
      }
    }
    CommandGroup(after: .toolbar) {
      if !m.showingWelcome {
        Button("Показать или скрыть список файлов") {
          m.columns = m.columns == .detailOnly ? .all : .detailOnly
        }.keyboardShortcut("b")
        Divider()
        if m.hasPicture {
          Button("Выделить область с клавиатуры", action: m.startKeyboardRegion)
            .keyboardShortcut("m", modifiers: [.command, .option, .shift])
            .disabled(m.picture.pair?.new == nil)
          Button("Изображения рядом") { m.imageMode = .sideBySide }.keyboardShortcut("1")
          Button("Подсветить разницу") { m.imageMode = .difference }.keyboardShortcut("2")
          Button("Шторка") { m.imageMode = .wipe }.keyboardShortcut("3")
        } else if !m.oneSided {
          Button("Одна колонка") { m.setSplit(false) }.keyboardShortcut("1")
          Button("Две колонки") { m.setSplit(true) }.keyboardShortcut("2")
        }
        Toggle("Перенос строк", isOn: $m.prefs.wrap).keyboardShortcut("w", modifiers: .option)
        Divider()
        Button(themeLabel) {}.disabled(true)
        Button("Увеличить шрифт") { m.prefs.size = min(24, m.prefs.size + 1) }.keyboardShortcut("=")
        Button("Уменьшить шрифт") { m.prefs.size = max(10, m.prefs.size - 1) }.keyboardShortcut("-")
        Button(style.choices.syncFont ? String(localized: "Размер шрифта из Xcode") : String(localized: "Сбросить масштаб")) {
          m.prefs.size = 13
        }.keyboardShortcut("0")
      }
    }
    CommandGroup(after: .help) {
      Button("Знакомство с Diffside") {
        if m.showingWelcome {
          m.showWelcomePage(.compare)
        } else {
          m.showingTourHelp = true
        }
      }
      .disabled(m.showingTourHelp || m.welcomeExit != nil)
    }
    CommandMenu("Сравнение") {
      if !m.showingWelcome {
        Menu("Состав сравнения") { comparisonSources(m) }
          .disabled(m.busy || (!m.canChooseScope && m.commit.isEmpty))
        Menu("Фильтры файлов") { FileFilterCommands(m: m) }
          .disabled(m.repo == nil || m.busy)
        Divider()
        Button("Показать или скрыть панель ревью") {
          m.discussions.visible.toggle()
        }.keyboardShortcut("r", modifiers: [.command, .option])
        Button("Следующий непрочитанный ответ", action: m.nextReply)
          .keyboardShortcut("j", modifiers: [.option, .command])
          .disabled(m.discussions.unread.isEmpty || m.discussions.hasText)
        Button("Свернуть все обсуждения") { m.discussions.foldAll(true) }
        Button("Развернуть все обсуждения") { m.discussions.foldAll(false) }
        Button("Комментарий к файлу") { m.newComment() }
          .accessibilityIdentifier("review.comment")
          .keyboardShortcut("m", modifiers: [.command, .shift])
          .disabled(!m.canReviewPreview)
        Divider()
        Button("Следующий файл") { m.advance(1) }.keyboardShortcut("]")
        Button("Предыдущий файл") { m.advance(-1) }.keyboardShortcut("[")
        Button("Поставить или снять отметку «Просмотрено»") { m.mark() }.keyboardShortcut(.return)
          .disabled(
            !m.canReviewPreview || m.discussions.inline
              || (m.discussions.visible
                && (m.discussions.composing != nil || m.discussions.selected != nil))
          )
        Button("Отметить и открыть следующий файл") { m.mark(advance: true) }.keyboardShortcut(
          .return, modifiers: [.command, .shift]).disabled(!m.canReviewPreview)
        Divider()
        Button("Следующий блок изменений") { m.navigator.jump(1) }.keyboardShortcut("g").disabled(
          m.patch.hunks.count < 2)
        Button("Предыдущий блок изменений") { m.navigator.jump(-1) }.keyboardShortcut(
          "g", modifiers: [.command, .shift]
        ).disabled(m.patch.hunks.count < 2)
      }
    }
  }
}
