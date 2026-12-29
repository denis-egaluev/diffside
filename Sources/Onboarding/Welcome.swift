import DiffsideReview
import SwiftUI

struct Welcome: View {
  let m: Review
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var start: Date?
  @State private var replay = 0
  @State private var finished = false
  @State private var exitStart: Date?

  var body: some View {
    let still = finished || reduceMotion
    let leaving = m.welcomeExit != nil
    let duration = m.welcomeExit == .skip ? 0.22 : 0.48
    ZStack {
      if let page = m.tourPage {
        FeatureTour(
          page: page, needsFolder: m.needsFolder, select: m.showWelcomePage,
          finish: m.enterWorkspace
        )
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
        .scaleEffect(exitStart == nil ? 1 : 0.96)
        .opacity(exitStart == nil ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: duration), value: exitStart != nil)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: still && !leaving)) { timeline in
          let elapsed = start.map { (exitStart ?? timeline.date).timeIntervalSince($0) } ?? 0
          let departure = exitStart.map { timeline.date.timeIntervalSince($0) / duration } ?? 0
          let fadingOut = replay > 0 && elapsed < 0 && !still
          let time = still || fadingOut ? WelcomeFrame.duration : max(0, elapsed)
          let fade = -elapsed / 0.24
          WelcomeScene(
            time: time, enter: m.advanceWelcome, departure: departure
          )
          .opacity(fadingOut ? WelcomeFrame.ease(fade) : 1)
          .background { if fadingOut { WelcomeScene.base } }
          .allowsHitTesting(!fadingOut && !leaving)
        }
        .transition(.opacity)
      }
    }
    .background { if !leaving { WelcomeScene.base } }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: m.tourPage != nil)
    .onChange(of: m.tourPage) { _, page in if page != nil { finished = true } }
    .allowsHitTesting(!leaving)
    .ignoresSafeArea()
    .accessibilityHidden(true, isEnabled: leaving)
    .toolbarBackgroundVisibility(leaving ? .visible : .hidden, for: .windowToolbar)
    .toolbar {
      if !leaving {
        if let page = m.tourPage {
          ToolbarItem(placement: .navigation) {
            Button {
              m.showWelcomePage(page.previous)
            } label: {
              Label("Назад", systemImage: "chevron.left")
            }.help("Назад  ←")
          }
        }
        ToolbarItem(placement: .automatic) { Spacer() }
        ToolbarItemGroup(placement: .primaryAction) {
          if finished && !reduceMotion && m.tourPage == nil {
            Button {
              replay += 1
            } label: {
              Label("Повторить анимацию", systemImage: "arrow.clockwise")
            }
            .help("Повторить анимацию")
          }
          if m.tourPage == nil || m.tourPage?.next != nil {
            Button(m.needsFolder ? String(localized: "Открыть репозиторий…") : String(localized: "Начать ревью")) {
              m.enterWorkspace()
            }
            .accessibilityIdentifier("welcome.skip")
            .help("Пропустить знакомство")
          }
        }
      }
    }
    .task(id: m.welcomeExit) {
      guard leaving else { return }
      if !reduceMotion {
        do {
          // Give the native split view its first layout before starting the fade.
          try await Task.sleep(for: .milliseconds(16))
          exitStart = Date()
          try await Task.sleep(for: .seconds(duration))
        } catch { return }
      }
      m.finishWelcome()
    }
    .task(id: replay) {
      do {
        // Start after the window is on screen. Replay first fades the old greeting to graphite.
        if replay == 0 { try await Task.sleep(for: .milliseconds(80)) }
        let lead = replay == 0 ? 0.0 : 0.24
        start = Date().addingTimeInterval(lead)
        finished = false
        try await Task.sleep(for: .seconds(WelcomeFrame.duration + lead))
        if exitStart == nil { finished = true }
      } catch { return }
    }
  }
}

struct WelcomeScene: View {
  let time: Double
  let enter: () -> Void
  var departure = 0.0
  private let art = WelcomeArt.shared
  static let base = Color(red: 0.030, green: 0.033, blue: 0.046)

  var body: some View {
    GeometryReader { proxy in
      let f = WelcomeFrame(time: time, size: proxy.size)
      // Keep the text legible until it recedes, then expose the live editor underneath.
      let retreat = WelcomeFrame.ease(departure / 0.66)
      let reveal = WelcomeFrame.ease((departure - 0.24) / 0.76)
      ZStack {
        backdrop(f)
        Canvas { context, _ in
          context.withCGContext { art.draw($0, frame: f) }
        }
        .accessibilityHidden(true)
        .scaleEffect(1 + 0.11 * retreat)
        .opacity(1 - retreat)
        if f.reveal > 0 {
          icon(f)
            .scaleEffect(1 - 0.08 * retreat)
            .offset(y: -24 * retreat)
            .opacity(1 - retreat)
        }
        if time >= WelcomeFrame.greetingStart {
          greeting(f)
            .offset(y: -12 * retreat)
            .opacity(1 - retreat)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .clipped()
      .opacity(1 - reveal)
    }
  }

  private func backdrop(_ f: WelcomeFrame) -> some View {
    ZStack {
      Self.base
      RadialGradient(
        colors: [Color(red: 0.098, green: 0.10, blue: 0.135), .clear],
        center: .center, startRadius: 0, endRadius: min(680, f.size.width * 0.54)
      ).opacity(0.74 * f.phase(0.04, 1.94))
    }
    .accessibilityHidden(true)
  }

  private func icon(_ f: WelcomeFrame) -> some View {
    let image = art.icon.resizable().interpolation(.high)
    let shine = f.phase(WelcomeFrame.solid, 5.94) * 1.62 - 0.31
    return
      image
      .mask(
        LinearGradient(
          colors: [.white, .clear],
          startPoint: UnitPoint(x: f.sweep - 0.16, y: 1.16 - f.sweep),
          endPoint: UnitPoint(x: f.sweep + 0.16, y: 0.84 - f.sweep))
      )
      .overlay {
        if shine > -0.3 && shine < 1.3 {
          LinearGradient(
            colors: [
              .clear, .white.opacity(0.045), .white.opacity(0.19), .white.opacity(0.09), .clear,
            ],
            startPoint: UnitPoint(x: shine - 0.28, y: 0.34),
            endPoint: UnitPoint(x: shine + 0.28, y: 0.66)
          ).mask(image)
        }
      }
      .frame(width: f.side, height: f.side)
      .shadow(color: .black.opacity(0.32 * f.shadow), radius: 12, y: 8 * f.shadow)
      .position(f.center)
      .accessibilityHidden(true)
  }

  private func greeting(_ f: WelcomeFrame) -> some View {
    let heading = f.flight(WelcomeFrame.greetingStart, 6.14)
    let detail = f.flight(5.54, 6.30)
    let action = f.flight(5.71, WelcomeFrame.duration)
    return VStack(spacing: 0) {
      Text("Добро пожаловать в Diffside")
        .font(.system(size: 36, weight: .bold)).tracking(-0.9)
        .foregroundStyle(.white)
        .opacity(heading).offset(y: 21 * (1 - heading))
      Text("Проверяйте код вместе с агентом.")
        .font(.system(size: 16)).foregroundStyle(.white.opacity(0.7))
        .padding(.top, 10)
        .opacity(detail).offset(y: 16 * (1 - detail))
      WelcomeAction(title: String(localized: "Посмотреть возможности"), symbol: "arrow.right", action: enter)
        .accessibilityIdentifier("welcome.tour")
        .padding(.top, 28)
        .opacity(action).offset(y: 14 * (1 - action))
        .allowsHitTesting(action > 0.1)
    }
    .position(x: f.center.x, y: f.size.height * 0.5 + 91)
  }
}
