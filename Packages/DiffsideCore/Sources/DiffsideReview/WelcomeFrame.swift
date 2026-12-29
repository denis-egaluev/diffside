import Foundation

// Keep the glyphs, image mask and text on the same clock, including on slow frames.
public struct WelcomeFrame: Sendable {
  public init(time: Double, size: CGSize) {
    self.time = time
    self.size = size
  }

  public static let revealStart = 3.82
  public static let solid = 5.08
  public static let greetingStart = 5.39
  public static let duration = 6.48
  public let time: Double
  public let size: CGSize

  private func unit(_ start: Double, _ end: Double) -> Double {
    min(1, max(0, (time - start) / (end - start)))
  }

  // Zero velocity at both ends. Use for opacity and gentle changes in direction.
  public static func ease(_ fraction: Double) -> Double {
    let x = min(1, max(0, fraction))
    return x * x * (3 - 2 * x)
  }

  public func phase(_ start: Double, _ end: Double) -> Double {
    Self.ease((time - start) / (end - start))
  }

  // Peak speed at 40% of the flight, with a longer, softer approach to the target.
  public func flight(_ start: Double, _ end: Double) -> Double {
    let x = unit(start, end)
    let tail = 1 - x
    return 1 - tail * tail * tail * tail * (1 + 4 * x + 10 * x * x)
  }

  public func illumination(distance: Double, lane: Double, seed: Double) -> Double {
    let delay = 0.82 * distance + 0.32 * lane + 0.10 * seed
    return phase(delay, delay + 0.78)
  }

  public var compact: Double { min(1, size.height / 680) }
  public var unfurl: Double { phase(0.04, 1.94) }
  public var reveal: Double {
    // Limit acceleration in the middle, where the diagonal travels over the white bars.
    let x = unit(Self.revealStart, Self.solid)
    return x + 0.32 * x * (1 - x) * (2 * x - 1)
  }
  public var sweep: Double { reveal * 1.12 - 0.06 }
  public var shadow: Double { phase(Self.solid, 5.58) }
  public var echoes: Double { phase(5.27, 5.84) }

  // Keep the ASCII icon large through the white bars. Only then let it settle above the title.
  public var side: Double {
    let large = min(482, size.height * 0.68)
    let small = 184 * compact
    let inhale = 0.035 * large * phase(3.21, 4.42)
    let shrink = flight(4.62, 5.64)
    let rebound = phase(5.24, 5.51) * (1 - flight(5.51, 5.92))
    return (large + inhale) * (1 - shrink) + small * (shrink - 0.05 * rebound)
  }
  public var center: CGPoint {
    let lift = 99 * flight(4.82, 5.73) - 5 * phase(5.44, 5.96)
    return CGPoint(x: size.width / 2, y: size.height / 2 - lift * compact)
  }
}

// The grid samples these curves to decide which cells to illuminate.
public struct WelcomeWave: Sendable {
  public let phase: Double
  public let growth: Double
  public let flow: Double

  public init(_ frame: WelcomeFrame) {
    phase = -0.75 + 4.12 * frame.phase(0.13, 2.67) + 1.10 * frame.phase(1.97, 3.47)
    growth = 0.10 + 0.90 * frame.unfurl
    flow = frame.time * 1.22
  }

  public func sample(_ x: Double, lane: Double, strand: Double) -> (y: Double, depth: Double) {
    let band = profile(x, strand: strand)
    return (band.center + lane * band.width, band.depth)
  }

  func profile(_ x: Double, strand: Double) -> (center: Double, width: Double, depth: Double) {
    let swell = sin(2.6 * x - flow + 0.60 * strand)
    let angle = 3.85 * x + phase + 0.28 * swell + 0.12 * strand
    let depth = strand * cos(angle)
    let crest = strand * sin(angle) * (0.91 + 0.10 * swell)
    let width = 0.50 + 0.09 * depth + 0.055 * sin(4.2 * x - flow)
    let drift = 0.12 * sin(5.1 * x - flow + 0.35 * strand)
    return ((crest + drift) * growth, width * growth, depth)
  }
}
