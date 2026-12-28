import DiffsideReview
import AppKit
import SwiftUI

enum TourPage: Int, CaseIterable {
  case compare, progress, comment, revision, pictures, tabs

  var next: Self? { Self(rawValue: rawValue + 1) }
  var previous: Self? { Self(rawValue: rawValue - 1) }

  var title: String {
    switch self {
    case .compare: String(localized: "Сравнение веток")
    case .progress: String(localized: "Прогресс ревью")
    case .comment: String(localized: "Ревью с агентом")
    case .revision: String(localized: "Проверка исправлений")
    case .pictures: String(localized: "Сравнение изображений")
    case .tabs: String(localized: "Вкладки для разных задач")
    }
  }

  var detail: String {
    switch self {
    case .compare: String(localized: "Изучайте изменения между ветками файл за файлом.")
    case .progress: String(localized: "Отмечайте проверенные файлы и следите за ходом ревью.")
    case .comment: String(localized: "Агент может начинать обсуждения и отвечать на ваши замечания.")
    case .revision: String(localized: "Под комментарием — обе версии кода.")
    case .pictures: String(localized: "Комментарий можно привязать к точке или области на изображении.")
    case .tabs: String(localized: "Работайте с несколькими репозиториями параллельно.")
    }
  }

  var imageDescription: String {
    switch self {
    case .compare:
      String(localized: "В двух версиях файла подсвечено изменение скорости чтения с 250 до 200 слов в минуту.")
    case .progress:
      String(localized: "В списке появляются галочки. Счётчик показывает, что просмотрены все четыре файла.")
    case .comment:
      String(localized: "Под строками 5 и 6 автор просит округлять время чтения вверх. Агент отвечает, что исправил расчёт.")
    case .revision:
      String(localized: "Под замечанием слева виден исходный расчёт, справа — исправленный. Теперь время чтения округляется вверх.")
    case .pictures:
      String(localized: "Шторка открывает новый маршрут. На карте отмечена смотровая площадка.")
    case .tabs:
      String(localized: "Во вкладках «Время чтения» и «Маршрут у озера» открыты файлы из двух проектов.")
    }
  }

  var tint: Color {
    switch self {
    case .compare: .mint
    case .progress: .green
    case .comment: .orange
    case .revision: .indigo
    case .pictures: .pink
    case .tabs: .cyan
    }
  }

  // The tour uses only snapshots bundled at build time, regardless of which worktree is open.
  @MainActor var screenshot: NSImage? {
    guard
      let url = Bundle.main.url(
        forResource: String(describing: self), withExtension: "png", subdirectory: "Tour")
    else { return nil }
    return NSImage(contentsOf: url)
  }
}

// Keep decoded frames only while their page is on screen. The outgoing SwiftUI
// transition holds its own copy until the crossfade completes.
@MainActor final class TourMedia {
  private var last: (page: TourPage, motion: Bool, image: NSImage?, demo: TourDemo?)?

  func load(_ page: TourPage, motion: Bool) -> (image: NSImage?, demo: TourDemo?) {
    if let last, last.page == page, last.motion == motion { return (last.image, last.demo) }
    let image = page.screenshot
    let demo = motion ? image.flatMap { TourDemo.forPage(page, poster: $0) } : nil
    last = (page, motion, image, demo)
    return (image, demo)
  }
}

struct WelcomeAction: View {
  let title: String
  let symbol: String
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Text(title)
        Image(systemName: symbol).accessibilityHidden(true)
      }
      .font(.system(size: 15, weight: .semibold))
      .foregroundStyle(Color(red: 0.01, green: 0.17, blue: 0.15))
      .padding(.horizontal, 28).frame(minWidth: 182, minHeight: 44)
      .background(
        LinearGradient(
          colors: [
            Color(red: 0.48, green: 0.99, blue: 0.84), Color(red: 0.24, green: 0.86, blue: 0.74),
          ], startPoint: .topLeading, endPoint: .bottomTrailing),
        in: Capsule()
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}

struct FeatureTour: View {
  let page: TourPage
  var help = false
  var needsFolder = false
  let select: (TourPage) -> Void
  let finish: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @Environment(\.scenePhase) private var scenePhase
  @State private var playback = TourPlayback()

  @State private var media = TourMedia()
  private var demo: TourDemo? { media.load(page, motion: !reduceMotion).demo }
  private var animation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.32) }
  private var buttonTitle: String {
    if page.next != nil { return String(localized: "Далее") }
    if help { return String(localized: "Готово") }
    return needsFolder ? String(localized: "Открыть репозиторий…") : String(localized: "Начать ревью")
  }

  var body: some View {
    GeometryReader { area in
      let compact = area.size.height < 630
      let height = min(
        384, (area.size.width - 96) / 2.4, max(180, area.size.height - (compact ? 260 : 308)))
      let imageWidth = height * 2.4
      VStack(spacing: 0) {
        ZStack {
          illustration(page, width: imageWidth, height: height)
            .id(page)
            .transition(.opacity.combined(with: .scale(scale: 0.965)))
        }
        .frame(width: imageWidth, height: height)
        .padding(.bottom, compact ? 20 : 29)
        ZStack {
          VStack(spacing: compact ? 7 : 10) {
            Text(page.title)
              .accessibilityIdentifier("tour.title.\(page)")
              .font(.system(size: compact ? 29 : 34, weight: .bold)).tracking(-0.7)
              .foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            Text(page.detail)
              .font(.system(size: compact ? 15 : 16))
              .lineSpacing(3).foregroundStyle(.white.opacity(0.74))
              .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          }
          .id(page)
          .transition(.opacity)
        }
        .padding(.bottom, compact ? 16 : 22)
        pageControl
          .overlay(alignment: .trailing) {
            if let demo {
              TourPlaybackButton(playback: $playback, duration: demo.duration)
                .offset(x: 44)
            }
          }
          .padding(.bottom, compact ? 12 : 17)
        WelcomeAction(
          title: buttonTitle,
          symbol: page.next != nil ? "arrow.right" : needsFolder ? "folder" : "checkmark"
        ) {
          if let next = page.next { select(next) } else { finish() }
        }
        .accessibilityIdentifier("tour.next")
        .keyboardShortcut(.defaultAction)
      }
      .animation(animation, value: page)
      .onChange(of: page, initial: true) { resetDemo() }
      .onChange(of: reduceMotion) { resetDemo() }
      .onChange(of: scenePhase) {
        if let demo {
          playback.update(active: scenePhase == .active, duration: demo.duration)
        }
      }
      .task(id: playback.start) { [start = playback.start] in
        guard let demo, let start, playback.start == start else { return }
        let remaining = demo.duration - playback.position(at: Date(), duration: demo.duration)
        do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
        // A page transition or a replay can start a new timeline as the old one ends.
        guard !Task.isCancelled, playback.start == start else { return }
        playback.update(active: false, duration: demo.duration)
      }
      .padding(.top, help ? 20 : 28)
      .frame(width: area.size.width, height: area.size.height)
      .background {
        WelcomeScene.base
        RadialGradient(
          colors: [page.tint.opacity(0.20), .clear], center: UnitPoint(x: 0.5, y: 0.31),
          startRadius: 0, endRadius: imageWidth * 0.55
        )
        .scaleEffect(x: 1.32, y: 1)
        .animation(animation, value: page)
      }
      .clipped()
    }
  }

  private func resetDemo() {
    playback = TourPlayback()
    if let demo {
      playback.update(active: scenePhase == .active, duration: demo.duration)
    }
  }

  @ViewBuilder private func illustration(_ page: TourPage, width: CGFloat, height: CGFloat)
    -> some View
  {
    if let image = media.load(page, motion: !reduceMotion).image {
      let ratio = image.size.width / image.size.height
      let w = min(width, height * ratio)
      ZStack {
        if let demo {
          TimelineView(.animation(minimumInterval: 1.0 / 60, paused: playback.start == nil)) {
            tick in
            let time = playback.position(at: tick.date, duration: demo.duration)
            Canvas { context, size in
              demo.draw(in: &context, size: size, at: time)
            }
          }
        } else {
          Image(nsImage: image).resizable().interpolation(.high)
        }
      }
      .frame(width: w, height: w / ratio)
      .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .strokeBorder(.white.opacity(0.22), lineWidth: 1)
      )
      .shadow(color: .black.opacity(0.42), radius: 20, y: 12)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(page.imageDescription)
    } else {
      Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().padding(24)
        .accessibilityLabel(page.imageDescription)
    }
  }

  private var pageControl: some View {
    HStack(spacing: 0) {
      ForEach(TourPage.allCases, id: \.self) { item in
        Button {
          select(item)
        } label: {
          Circle().fill(.white.opacity(item == page ? 1 : 0.3))
            .frame(width: 7, height: 7)
            .frame(width: 21, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.title)
        .accessibilityLabel("\(item.rawValue + 1) из \(TourPage.allCases.count). \(item.title)")
        .accessibilityAddTraits(item == page ? .isSelected : [])
      }
    }
  }
}

// Replaying from Help keeps the live editor and any in-progress comment in place.
struct TourSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var page = TourPage.compare
  var body: some View {
    FeatureTour(page: page, help: true, select: { page = $0 }, finish: { dismiss() })
      .frame(width: 780, height: 560)
      .overlay(alignment: .top) {
        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
          }
          .accessibilityLabel("Закрыть").help("Закрыть").keyboardShortcut(.cancelAction)
          Spacer()
          Button {
            if let p = page.previous { page = p }
          } label: {
            Image(systemName: "chevron.left")
          }
          .accessibilityLabel("Назад").disabled(page.previous == nil).keyboardShortcut(
            .leftArrow, modifiers: []
          ).help("Назад")
          Button {
            if let p = page.next { page = p }
          } label: {
            Image(systemName: "chevron.right")
          }
          .accessibilityLabel("Далее").disabled(page.next == nil).keyboardShortcut(
            .rightArrow, modifiers: []
          ).help("Далее")
        }.buttonStyle(.borderless).padding(18)
      }
      .environment(\.colorScheme, .dark)
  }
}
