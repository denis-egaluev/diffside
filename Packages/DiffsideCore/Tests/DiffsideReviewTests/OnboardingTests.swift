import CoreGraphics
import DiffsideReview
import Foundation
import Testing

struct OnboardingTests {
  @Test("The tour pauses, resumes and plays once")
  func playback() {
    let now = Date(timeIntervalSinceReferenceDate: 100)
    var player = TourPlayback()
    player.update(active: true, duration: 5, now: now)
    player.update(active: false, duration: 5, now: now + 1)
    #expect(player.start == nil && player.position(at: now + 10, duration: 5) == 1, "inactive tour")
    player.update(active: true, duration: 5, now: now + 10)
    player.toggle(duration: 5, now: now + 11)
    player.update(active: true, duration: 5, now: now + 20)
    #expect(player.paused && player.start == nil && player.elapsed == 2, "manual pause survives activation")
    player.toggle(duration: 5, now: now + 21)
    player.update(active: false, duration: 5, now: now + 25)
    #expect(player.start == nil && player.elapsed == 5, "one pass, no looping")
    player.toggle(duration: 5, now: now + 26)
    #expect(player.start != nil && player.elapsed == 0, "replay")
  }

  @Test("Waves retain their order as the icon settles")
  func geometry() {
    func frame(_ time: Double) -> WelcomeFrame {
      WelcomeFrame(time: time, size: CGSize(width: 1050, height: 640))
    }
    let firstFrame = frame(0)
    let emerging = frame(0.4)
    let center = emerging.illumination(distance: 0, lane: 0, seed: 0)
    #expect(
      firstFrame.illumination(distance: 0, lane: 0, seed: 0) == 0 && firstFrame.unfurl == 0
        && center > 0 && center < 1 && emerging.illumination(distance: 1, lane: 1, seed: 0) == 0,
      "waves appear gradually from the center")
    #expect(
      frame(0.75).unfurl < 0.4 && frame(1.25).unfurl < 0.8 && frame(2).unfurl == 1
        && frame(0.75).illumination(distance: 1, lane: 0, seed: 0) == 0,
      "outer crests are still forming during the first second")
    for tick in 0...210 {
      let f = frame(Double(tick) / 60)
      let ribbon = WelcomeWave(f)
      for strand in [-1.0, 1.0] {
        for column in -24...24 {
          let x = Double(column) / 24
          let top = ribbon.sample(x, lane: 1, strand: strand)
          let bottom = ribbon.sample(x, lane: -1, strand: strand)
          #expect(
            top.y - bottom.y > ribbon.growth * 0.68 && top.y < 2 && bottom.y > -2,
            "wave rows retain their order and width")
        }
      }
    }
    let ascii = frame(WelcomeFrame.revealStart)
    let middle = frame((WelcomeFrame.revealStart + WelcomeFrame.solid) / 2)
    let icon = frame(WelcomeFrame.solid)
    let end = frame(WelcomeFrame.duration)
    #expect(
      ascii.reveal == 0 && icon.reveal == 1 && icon.shadow == 0 && icon.echoes == 0
        && WelcomeFrame.greetingStart > WelcomeFrame.solid,
      "no shadow, trailing waves or greeting until the icon is whole")
    #expect(
      WelcomeFrame.solid - WelcomeFrame.revealStart > 1 && abs(middle.sweep - 0.5) < 0.01
        && middle.side >= ascii.side && middle.center == ascii.center
        && frame(middle.time + 0.20).side > 0.98 * ascii.side,
      "diagonal fill remains legible at full size")
    #expect(
      frame(5.5).side < end.side && end.shadow == 1 && end.echoes == 1
        && end.side == frame(8).side && end.center == frame(8).center,
      "icon rebounds, then motion settles")
  }
}
