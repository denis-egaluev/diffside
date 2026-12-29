import DiffsideCore
import AppKit
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let tabs = ReviewTabs.shared
    guard tabs.needsExitConfirmation else { return .terminateNow }
    Task { sender.reply(toApplicationShouldTerminate: await tabs.confirmExit()) }
    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) { ReviewTabs.shared.save() }

  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.activate()
    #if DIFFSIDE_SPARKLE
      AppUpdates.shared.start()
    #endif
    #if UI_TEST
      Task { await runTestDriver() }
    #endif
  }
}

@main
struct Diffside: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  private let tabs = ReviewTabs.shared
  private var review: Review { tabs.active }
  private let style = ThemeMonitor.shared
  var body: some Scene {
    Window("Diffside", id: "diffside") {
      @Bindable var current = review
      ZStack {
        // Mount the split view once, underneath the outgoing welcome scene.
        if !review.showingWelcome || review.welcomeExit != nil {
          VStack(spacing: 0) {
            if tabs.items.count > 1 {
              TabStrip(tabs: tabs)
              Divider()
            }
            if review.isBlank && (tabs.items.count > 1 || !review.library.restoreTabs) {
              NewReview(m: review, tabs: tabs)
            } else {
              Workspace(m: review)
            }
          }
          .disabled(review.showingWelcome)
        } else {
          Color.clear
        }
      }
      .overlay {
        if review.showingWelcome { Welcome(m: review) }
      }
      #if TOUR_SHOTS
        .frame(minWidth: 620, minHeight: 290)
      #else
        .frame(minWidth: 910, minHeight: 540)
      #endif
      .preferredColorScheme(
        review.showingWelcome && review.welcomeExit == nil ? .dark : style.scheme
      )
      #if WINDOW_TESTS
        .environment(\.accessibilityEnabled, true)
      #endif
      .background(WindowGuard(tabs: tabs))
      .onAppear { tabs.start() }
      .task { await tabs.watch() }
      .task(id: style.choices.following) { if style.choices.following { await style.observe() } }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        Task { await review.discussions.sync() }
        tabs.checkGit(soon: true)
        Task { await style.refresh() }
      }
      .onOpenURL { url in tabs.handle(url) }
      .alert(
        review.discussions.deletion?.title ?? String(localized: "Удалить обсуждение?"),
        isPresented: Binding(
          get: { review.discussions.deletion != nil },
          set: { if !$0 { review.discussions.deletion = nil } }),
        presenting: review.discussions.deletion
      ) { request in
        Button("Удалить", role: .destructive) {
          let board = review.discussions
          Task { await board.apply(request.action, to: request.thread) }
        }
        Button("Отмена", role: .cancel) {}
      } message: { request in
        Text(request.detail)
      }
      .sheet(
        isPresented: $current.showingTourHelp
      ) { TourSheet() }
      .alert(
        "Закрыть вкладку без сохранения текста?",
        isPresented: Binding(
          get: { tabs.confirmClose != nil }, set: { if !$0 { tabs.confirmClose = nil } }),
        presenting: tabs.confirmClose
      ) { item in
        Button("Закрыть без сохранения", role: .destructive) { tabs.close(item, discard: true) }
        Button("Отмена", role: .cancel) {}
      } message: { item in
        Text("\(item.tabTitle). Сохранённые черновики и опубликованные комментарии останутся в ревью.")
      }
      .alert(
        "Diffside",
        isPresented: Binding(get: { review.alert != nil }, set: { if !$0 { review.alert = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(review.alert ?? "")
      }
    }
    .windowToolbarStyle(.unified(showsTitle: false))
    .defaultSize(width: 1360, height: 860)
    .defaultLaunchBehavior(.presented)
    .commands { ReviewCommands(tabs: tabs, style: style) }
    Settings {
      TabView {
        Tab("Основные", systemImage: "gearshape") { GeneralPane(tabs: tabs) }
        Tab("Оформление", systemImage: "paintpalette") { AppearancePane(style: style, m: review) }
        Tab("Интеграции", systemImage: "puzzlepiece.extension") { IntegrationsPane() }
      }
      .preferredColorScheme(style.scheme)
    }
    .windowToolbarStyle(.unified(showsTitle: false))
  }
}
