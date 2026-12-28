import DiffsideCore
import AppKit
import SwiftUI

@MainActor
@Observable
final class IntegrationModel {
  private(set) var clients = [InstalledClient]()
  private(set) var loading = false
  private(set) var loaded = false
  private(set) var changing: MCPClient?
  private(set) var message: String?
  private(set) var failed = false
  private let service: IntegrationService
  init(service: IntegrationService = .installed()) { self.service = service }

  func refresh() async {
    guard !loading, changing == nil else { return }
    loading = true
    message = nil
    clients = await service.scan()
    loaded = true
    loading = false
  }

  func change(_ client: InstalledClient) {
    guard changing == nil, !loading else { return }
    let connect = client.state == .available
    changing = client.id
    message = nil
    failed = false
    Task {
      do {
        let next = try await service.set(connect, for: client)
        if let i = clients.firstIndex(where: { $0.id == client.id }) { clients[i] = next }
        let name = client.id.rawValue
        let action = connect ? String(localized: "Сервер Diffside добавлен в настройки \(name)") : String(localized: "Сервер Diffside удалён из настроек \(name)")
        message = String(localized: "\(action). Если клиент уже запущен, перезапустите его.")
      } catch {
        clients = await service.scan()
        failed = true
        message =
          (error as? IntegrationIssue)?.errorDescription ?? String(localized: "Не удалось изменить настройки MCP.")
      }
      changing = nil
    }
  }
}

struct IntegrationsPane: View {
  @State private var model = IntegrationModel()
  @State private var copied = false
  @State private var activity = [String: MCPActivity]()
  private func reloadActivity() {
    var recent = [String: MCPActivity]()
    for client in MCPClient.allCases {
      recent[client.rawValue] = MCPActivity.last(
        client, database: Review.shared.discussions.location)
    }
    recent["Other"] = MCPActivity.last(nil, database: Review.shared.discussions.location)
    if activity != recent { activity = recent }
  }

  @ViewBuilder private func lastRequest(_ entry: MCPActivity?) -> some View {
    if let entry {
      let date = entry.date.formatted(date: .abbreviated, time: .shortened)
      Text("Последний успешный запрос · \(date) · Сервер MCP \(entry.version)")
        .font(.caption).foregroundStyle(.secondary)
      if entry.version != MCPActivity.serverVersion {
        Text("Перезапустите клиент, чтобы перейти на новую версию сервера MCP.").font(.caption).foregroundStyle(.orange)
      }
    } else {
      Text("Пока нет успешных запросов").font(.caption).foregroundStyle(.secondary)
    }
  }

  var body: some View {
    Form {
      Section {
        VStack(alignment: .leading, spacing: 5) {
          Label("Доступ к проектам", systemImage: "lock.shield").font(.headline)
          Text("Клиент сможет читать опубликованные обсуждения во всех ваших проектах, включая пути к файлам и фрагменты кода. Черновики через MCP недоступны.")
          Text("Клиент также сможет открывать сравнения, начинать обсуждения и отвечать в них.").foregroundStyle(.secondary)
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 3)
      }
      Section {
        if !model.loaded {
          HStack {
            Spacer()
            ProgressView().controlSize(.small)
            Spacer()
          }.frame(height: 98)
        } else if model.clients.isEmpty {
          ContentUnavailableView(
            "Клиенты MCP не найдены", systemImage: "app.dashed",
            description: Text("Установите клиент с поддержкой MCP и нажмите «Обновить список».")
          )
          .frame(height: 140)
        } else {
          ForEach(model.clients) { client in row(client) }
        }
      } header: {
        HStack(spacing: 6) {
          Text("Клиенты с поддержкой MCP")
          Spacer()
          Button {
            Task { await model.refresh() }
          } label: {
            Label("Обновить список", systemImage: "arrow.clockwise")
          }
          .font(.callout).buttonStyle(.borderless)
          .disabled(model.loading || model.changing != nil)
          .help("Найти установленные приложения и проверить настройки MCP")
        }
      } footer: {
        VStack(alignment: .leading, spacing: 6) {
          if let message = model.message {
            Text(message).foregroundStyle(model.failed ? Color.orange : Color.secondary)
          }
          Text(
            "Время запроса показывает, когда клиент обращался к Diffside. Оно не подтверждает, что агент прочитал комментарий. После обновления Diffside перезапустите клиент."
          )
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Section {
        HStack {
          Label("Другой клиент", systemImage: "terminal")
          Spacer()
          Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(
              IntegrationService.bundledServer.path, forType: .string)
          } label: {
            Label(
              copied ? String(localized: "Путь скопирован") : String(localized: "Скопировать путь к серверу"),
              systemImage: copied ? "checkmark" : "doc.on.doc")
          }.help(IntegrationService.bundledServer.path)
        }
      } footer: {
        if let entry = activity["Other"] { lastRequest(entry) }
        Text("В настройках клиента выберите stdio и вставьте путь к серверу в поле команды. Оставьте поле аргументов пустым.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .formStyle(.grouped)
    .frame(
      width: 530,
      height: model.loaded ? min(638, max(478, 366 + CGFloat(model.clients.count) * 52)) : 600
    )
    .task { await model.refresh() }
    .task {
      while !Task.isCancelled {
        reloadActivity()
        do { try await Task.sleep(for: .seconds(3)) } catch { break }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      copied = false
      Task { await model.refresh() }
    }
  }

  private func row(_ client: InstalledClient) -> some View {
    HStack(spacing: 11) {
      ClientIcon(client: client.id, size: 32, application: client.app)
      VStack(alignment: .leading, spacing: 3) {
        Text(client.id.rawValue).fontWeight(.medium)
        status(client).font(.caption).foregroundStyle(.secondary)
        if client.state == .configured || activity[client.id.rawValue] != nil {
          lastRequest(activity[client.id.rawValue])
        }
      }
      Spacer(minLength: 6)
      if model.changing == client.id {
        ProgressView().controlSize(.small)
      } else if client.state == .available || client.state == .configured {
        Button(client.state == .configured ? String(localized: "Отключить") : String(localized: "Подключить")) { model.change(client) }
          .disabled(model.loading || model.changing != nil)
          .accessibilityLabel(
            client.state == .configured ? String(localized: "Отключить \(client.id.rawValue)") : String(localized: "Подключить \(client.id.rawValue)")
          )
          .help(
            client.state == .configured
              ? String(localized: "Удалить запись о сервере Diffside из файла \(client.file.path)")
              : String(localized: "Добавить запись о сервере Diffside в файл \(client.file.path)"))
      } else {
        Button("Показать в Finder") {
          let target =
            FileManager.default.fileExists(atPath: client.file.path)
            ? client.file : (client.app ?? client.cli ?? client.file)
          NSWorkspace.shared.activateFileViewerSelecting([target])
        }.help(client.file.path)
      }
    }
    .padding(.vertical, 1)
  }

  @ViewBuilder private func status(_ client: InstalledClient) -> some View {
    switch client.state {
    case .configured:
      HStack(spacing: 4) {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        Text("Настроено")
      }
      .help(
        "В настройках клиента указан путь к серверу этой версии Diffside. Клиент может запросить разрешение на запуск."
      )
    case .available: Text("Не настроено")
    case .conflict: Text("Имя diffside уже используется в настройках клиента").foregroundStyle(.orange)
    case .disabled: Text("Сервер Diffside отключён в настройках клиента").foregroundStyle(.orange)
    case .unavailable:
      Text(
        client.id == .codex && client.cli == nil
          ? String(localized: "Для подключения установите Codex CLI") : String(localized: "Проверьте настройки клиента")
      ).foregroundStyle(.orange)
    }
  }
}
