#if DIFFSIDE_SPARKLE
import Sparkle
import SwiftUI

// Only the universal download opts in. Homebrew and source installs keep their own upgrade path.
@MainActor
final class AppUpdates: ObservableObject {
  static let shared = AppUpdates()
  private let controller = SPUStandardUpdaterController(
    startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
  @Published private(set) var canCheck = false
  @Published private(set) var automatic = false

  private init() {
    controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
  }

  func start() { controller.startUpdater() }
  func check() { controller.updater.checkForUpdates() }
  func setAutomatic(_ enabled: Bool) { controller.updater.automaticallyChecksForUpdates = enabled }
}

struct CheckForUpdates: View {
  @ObservedObject private var updates = AppUpdates.shared

  var body: some View {
    Button("Проверить наличие обновлений…", action: updates.check)
      .disabled(!updates.canCheck)
  }
}

struct UpdateSettings: View {
  @ObservedObject private var updates = AppUpdates.shared

  var body: some View {
    Section {
      Toggle("Автоматически проверять обновления Diffside", isOn: Binding(
        get: { updates.automatic }, set: updates.setAutomatic
      ))
    } header: {
      Text("Обновления приложения")
    } footer: {
      Text("Diffside проверяет новые версии на GitHub. Для установки потребуется ваше подтверждение.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }
}
#endif
