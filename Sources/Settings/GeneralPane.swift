import DiffsideCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GeneralPane: View {
  let tabs: ReviewTabs

  var body: some View {
    @Bindable var library = tabs.active.library
    let reviewer = tabs.active.discussions.reviewer
    Form {
      Section("При запуске") {
        Toggle("Открывать вкладки прошлого сеанса", isOn: $library.restoreTabs)
      }
      Section {
        Toggle("Показывать непроиндексированные изменения",
          isOn: Binding(get: { library.includeUnstaged }, set: tabs.setIncludeUnstaged))
          .accessibilityIdentifier("settings.includeUnstaged")
          #if WINDOW_TESTS
            .background { UnstagedToggleMarker().allowsHitTesting(false) }
          #endif
      } header: {
        Text("Локальные изменения")
      } footer: {
        Text("Если выключить, останутся только проиндексированные правки. Неотслеживаемые файлы будут скрыты.")
          .font(.callout).foregroundStyle(.secondary)
      }
      Section {
        Picker("Частота проверки", selection: $library.refreshSeconds) {
          Text("Только вручную").tag(0)
          ForEach(ReviewLibrary.intervals, id: \.self) { seconds in
            Text("Каждые \(seconds) с").tag(seconds)
          }
        }
      } header: {
        Text("Обновление сравнения")
      } footer: {
        Text(
          library.refreshSeconds == 0
            ? String(localized: "Нажмите ⌘R, чтобы обновить сравнение. Ответы агента появляются автоматически.")
            : String(localized: "Diffside проверяет выбранную вкладку даже в фоне. Данные берутся из локального репозитория. Пока вы пишете комментарий, проверка приостанавливается.")
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      #if DIFFSIDE_SPARKLE
        UpdateSettings()
      #endif
      if let reviewer {
        Section("Профиль Git") {
          ReviewerSettings(profile: reviewer).id(reviewer.identity)
        }
      }
      Section("Ревью") {
        Toggle(
          "После отметки «Просмотрено» переходить к следующему файлу", isOn: $library.advanceAfterMark)
      }
    }
    .formStyle(.grouped)
    #if DIFFSIDE_SPARKLE
      .frame(width: 510, height: reviewer == nil ? 637 : 736)
    #else
      .frame(width: 510, height: reviewer == nil ? 518 : 617)
    #endif
  }
}

private struct ReviewerSettings: View {
  let profile: ReviewerProfile
  @State private var downloading = false
  @State private var confirmGravatar = false
  @State private var error: String?

  var body: some View {
    HStack(spacing: 10) {
      ReviewerAvatar(profile: profile, size: 36)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: profile.identity.name ?? String(localized: "Вы")).fontWeight(.medium)
        if let email = profile.identity.email {
          Text(verbatim: email).foregroundStyle(.secondary).font(.callout)
            .truncationMode(.middle)
        }
      }.lineLimit(1)
      Spacer(minLength: 8)
      if downloading {
        ProgressView().controlSize(.small)
      } else {
        Menu("Фото") {
          Button("Выбрать файл…", action: selectFile)
          if profile.identity.email != nil {
            Button("Загрузить из Gravatar…") { confirmGravatar = true }
          }
          if profile.photo.image != nil {
            Divider()
            Button("Удалить фото", role: .destructive) { profile.photo.remove() }
          }
        }.fixedSize()
      }
    }
    .alert("Загрузить фото из Gravatar?", isPresented: $confirmGravatar) {
      Button("Загрузить") {
        load(remote: true) { try await PhotoSource.gravatar(profile.identity) }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text(
        "Diffside отправит в Gravatar хеш адреса \(profile.identity.email ?? "") и сохранит фото на этом Mac."
      )
    }
    .alert(
      "Не удалось загрузить фото",
      isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(verbatim: error ?? "")
    }
  }

  private func selectFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    load(remote: false) { try PhotoSource.local(url) }
  }

  private func load(remote: Bool, operation: @escaping @Sendable () async throws -> Data) {
    downloading = true
    Task {
      defer { downloading = false }
      do {
        let bytes = try await Task.detached(priority: .userInitiated, operation: operation).value
        try profile.photo.save(bytes)
      } catch {
        let fallback: PhotoError = remote ? .unavailable : .invalid
        self.error = (error as? PhotoError ?? fallback).localizedDescription
      }
    }
  }
}
