import DiffsideReview
import AppKit
import SwiftUI

// Only synthetic captures from Tests/Harness/TourShots.swift are used. Coordinates are in the
// sample windows' logical points, independent of the scale of the tour or the display.
struct TourDemo {
  let size: CGSize
  let duration: TimeInterval
  private let frames: [String: Image]
  private let page: TourPage
  private let english: Bool

  @MainActor private init?(
    _ page: TourPage, poster: NSImage, size: CGSize, duration: TimeInterval, steps: [String]
  ) {
    guard abs(poster.size.width / poster.size.height - size.width / size.height) < 0.001 else {
      return nil
    }
    var frames = ["poster": Image(nsImage: poster)]
    for step in steps {
      guard
        let url = Bundle.main.url(
          forResource: "\(page)-\(step)", withExtension: "png", subdirectory: "Tour"),
        let image = NSImage(contentsOf: url), image.isValid, image.size == poster.size
      else { return nil }
      frames[step] = Image(nsImage: image)
    }
    self.frames = frames
    self.size = size
    self.duration = duration
    self.page = page
    english = Bundle.main.preferredLocalizations.first == "en"
  }

  @MainActor static func forPage(_ page: TourPage, poster: NSImage) -> TourDemo? {
    switch page {
    case .progress:
      TourDemo(
        page, poster: poster, size: CGSize(width: 840, height: 350), duration: 5.2,
        steps: ["step1", "step2", "step3"])
    case .comment:
      TourDemo(
        page, poster: poster, size: CGSize(width: 660, height: 288), duration: 5.9,
        steps: ["start", "first", "range", "draft", "published"])
    case .revision:
      TourDemo(
        page, poster: poster, size: CGSize(width: 792, height: 330), duration: 4.4, steps: [])
    case .pictures:
      TourDemo(
        page, poster: poster, size: CGSize(width: 906, height: 408), duration: 4.5,
        steps: ["before", "after"])
    case .tabs:
      TourDemo(
        page, poster: poster, size: CGSize(width: 936, height: 390), duration: 4.9,
        steps: ["reading"])
    case .compare: nil
    }
  }

  func draw(in context: inout GraphicsContext, size target: CGSize, at time: TimeInterval) {
    context.scaleBy(x: target.width / size.width, y: target.height / size.height)
    let scene = Scene(
      context: context, bounds: CGRect(origin: .zero, size: size),
      frames: frames, t: time, english: english)
    switch page {
    case .progress: scene.progress()
    case .comment: scene.comment()
    case .revision: scene.revision()
    case .pictures: scene.pictures()
    case .tabs: scene.tabs()
    case .compare: break
    }
  }

  private struct Scene {
    let context: GraphicsContext
    let bounds: CGRect
    let frames: [String: Image]
    let t: Double
    let english: Bool

    func phase(_ start: Double, _ end: Double) -> Double {
      WelcomeFrame.ease((t - start) / (end - start))
    }

    func show(_ name: String, clip: CGRect? = nil, opacity: Double = 1) {
      guard opacity > 0, let image = frames[name] else { return }
      var layer = context
      if let clip { layer.clip(to: Path(clip)) }
      layer.opacity = opacity
      layer.draw(image, in: bounds)
    }

    // A small halo indicates where the mouse is held down, even over tinted rows.
    func cursor(
      _ x: Double, _ y: Double, opacity: Double, press: Double = 0, tilt: Double = 0
    ) {
      guard opacity > 0 else { return }
      var layer = context
      layer.opacity = opacity
      layer.translateBy(x: x, y: y)
      let radius = bounds.width * (0.028 - 0.006 * press)
      let halo = Path(
        ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
      layer.fill(halo, with: .color(.orange.opacity(0.10 + 0.26 * press)))
      layer.stroke(halo, with: .color(.orange.opacity(0.55 + 0.45 * press)), lineWidth: 1.5)
      let scale = bounds.width / 760 * (1 - 0.14 * press)
      layer.rotate(by: .radians(tilt))
      layer.scaleBy(x: scale, y: scale)
      let pointer = Path { p in
        p.move(to: .zero)
        for (x, y) in [(0, 20), (5, 15), (9, 24), (13, 22), (9, 13), (16, 13)] {
          p.addLine(to: CGPoint(x: x, y: y))
        }
        p.closeSubpath()
      }
      layer.addFilter(.shadow(color: .black.opacity(0.4), radius: 2, y: 1))
      layer.stroke(
        pointer, with: .color(.black), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
      layer.fill(pointer, with: .color(.white))
    }

    func progress() {
      // Mark and advance twice, then tick the last file in place.
      let first = phase(0.86, 1.02)
      let second = phase(2.03, 2.19)
      let last = phase(3.43, 3.59)
      if first < 1 { show("step1") }
      if second < 1 { show("step2", opacity: first) }
      if last < 1 { show("step3", opacity: second) }
      show("poster", opacity: last)

      // Fill the bar between captures before the completion label replaces it.
      // Slide the rounded end of the captured fill so it keeps the system accent.
      let finished = phase(3.96, 4.19)
      if t >= 0.86 && finished < 1,
        let bar = frames["step3"], let start = frames["step1"]
      {
        let fill = phase(0.86, 1.27) + phase(2.03, 2.44) + phase(3.43, 3.84)
        let track = english
          ? CGRect(x: 91.5, y: 330, width: 172.5, height: 6)
          : CGRect(x: 116.5, y: 330, width: 145.5, height: 6)
        var footer = context
        footer.opacity = 1 - finished
        footer.clip(to: Path(CGRect(x: 0, y: 317, width: 265, height: 33)))
        footer.draw(bar, in: bounds)
        footer.clip(to: Path(roundedRect: track, cornerRadius: 3))
        if fill < 2 { footer.draw(start, in: bounds) }
        let offset = track.width * (fill - 2) / 4
        let tail = CGRect(
          x: track.minX + 6 + max(0, offset), y: track.minY,
          width: track.width * 0.75 + min(0, offset), height: track.height)
        footer.clip(to: Path(tail))
        footer.draw(bar, in: bounds.offsetBy(dx: offset, dy: 0))
      }
      let approach = phase(0.12, 0.76)
      let up = phase(2.38, 3.28)
      cursor(
        692 + 39 * (1 - approach) + 35 * sin(.pi * up) + (english ? 31 : 5) * up,
        326 - 45 * (1 - approach) - 309 * up,
        opacity: phase(0.1, 0.42) - phase(3.57, 3.92),
        press: phase(0.72, 0.87) - phase(0.9, 1.08) + phase(1.9, 2.04) - phase(2.08, 2.25)
          + phase(3.28, 3.43) - phase(3.47, 3.64),
        tilt: -0.60 * (1 - up))
    }

    func comment() {
      let drag = phase(0.69, 1.24)
      let draft = phase(1.38, 1.67)
      let publish = phase(2.69, 2.87)
      let reply = phase(3.76, 4.06)
      if draft < 1 {
        show(t < 0.62 ? "start" : (drag < 0.5 ? "first" : "range"))
      }
      if publish < 1 { show("draft", opacity: draft) }
      if reply < 1 { show("published", opacity: publish) }
      show("poster", opacity: reply)
      cursor(
        79 + 38 * (1 - phase(0.18, 0.60)), 55 + 22 * drag,
        opacity: phase(0.13, 0.39) - phase(1.28, 1.56),
        press: phase(0.52, 0.69) - phase(1.26, 1.41))
      let approach = phase(1.87, 2.52)
      cursor(
        (english ? 563 : 546) + 41 * approach, 234 - 30 * approach,
        opacity: phase(1.89, 2.19) - phase(2.76, 3.03),
        press: phase(2.53, 2.68) - phase(2.71, 2.87))
    }

    func revision() {
      show("poster")
      // Follow the same expression from the saved excerpt to the corrected calculation.
      let reveal = phase(1.25, 2.02)
      let current = Path(CGRect(x: 397, y: 84, width: 395, height: 246))
      context.fill(current, with: .color(Color(white: 0.12).opacity(0.80 * (1 - reveal))))

      func highlight(_ rect: CGRect, _ color: Color, amount: Double) {
        guard amount > 0 else { return }
        var layer = context
        let shape = Path(roundedRect: rect, cornerRadius: 4)
        layer.clip(to: Path(CGRect(
          x: rect.minX - 1, y: rect.minY - 1, width: (rect.width + 2) * amount,
          height: rect.height + 2)))
        layer.fill(shape, with: .color(color.opacity(0.20)))
        layer.stroke(shape, with: .color(color.opacity(0.62)), lineWidth: 1)
      }
      highlight(CGRect(x: 182, y: 121.5, width: 97, height: 18), .red, amount: phase(0.42, 1.10))
      highlight(CGRect(x: 587, y: 170.5, width: 160, height: 18), .green, amount: phase(1.92, 2.80))
    }

    func pictures() {
      // Reveal the new route, then mark the change in place.
      let x = 611 - 302 * phase(0.48, 2.08)
      let mark = phase(2.45, 3.21)
      let finish = phase(3.28, 3.54)
      if finish < 1 {
        show("after")
        show("before", clip: CGRect(x: 0, y: 0, width: x, height: bounds.height))
        var divider = context
        divider.addFilter(.shadow(color: .black.opacity(0.48), radius: 3, y: 1))
        divider.fill(Path(CGRect(x: x - 1, y: 72.5, width: 2, height: 252)), with: .color(.white))
        divider.fill(
          Path(ellipseIn: CGRect(x: x - 16, y: 182.5, width: 32, height: 32)), with: .color(.white))
        var arrows = context.resolve(Image(systemName: "chevron.left.chevron.right"))
        arrows.shading = .color(.black)
        context.draw(arrows, in: CGRect(x: x - 8, y: 193, width: 16, height: 11))
        if mark > 0 {
          let area = Path(CGRect(x: 369.5, y: 85, width: 89 * mark, height: 76.5 * mark))
          context.fill(area, with: .color(.orange.opacity(0.12)))
          context.stroke(area, with: .color(.white), lineWidth: 3)
          context.stroke(area, with: .color(.orange), lineWidth: 1.5)
        }
      }
      show("poster", opacity: finish)
    }

    func tabs() {
      let first = phase(0.48, 1.4)
      let next = phase(2.82, 3.77)
      show(t < 1.56 || t >= 3.94 ? "poster" : "reading")
      cursor(
        510 - 282 * first + 447 * next,
        118 - 102 * first + 25 * sin(.pi * next),
        opacity: phase(0.43, 0.67) - phase(4.09, 4.48),
        press: phase(1.43, 1.55) - phase(1.59, 1.71) + phase(3.8, 3.92) - phase(4, 4.12))
    }
  }
}

struct TourPlaybackButton: View {
  @Binding var playback: TourPlayback
  let duration: TimeInterval

  var body: some View {
    let ended = playback.elapsed >= duration
    let label =
      ended ? String(localized: "Повторить показ") : playback.paused ? String(localized: "Продолжить показ") : String(localized: "Приостановить показ")
    Button {
      playback.toggle(duration: duration)
    } label: {
      ZStack {
        Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1.5)
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: playback.start == nil)) { tick in
          Circle().inset(by: 0.75)
            .trim(from: 0, to: playback.position(at: tick.date, duration: duration) / duration)
            .stroke(.white.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        Image(systemName: ended ? "arrow.clockwise" : playback.paused ? "play.fill" : "pause.fill")
          .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
      }
      .frame(width: 24, height: 24).contentShape(Circle())
    }
    .buttonStyle(.plain)
    .keyboardShortcut(.space, modifiers: [])
    .accessibilityLabel(label)
    .help(label + "  ␣")
  }
}
