import Foundation

/// A fixed grid for the waves. During assembly its central columns close up
/// to the centers of the samples taken from the app icon.
public struct WelcomeGrid: Sendable {
  public static let columns = 96
  public static let iconColumns = 60
  public static let rows = 40
  public static let iconInset = (columns - iconColumns) / 2
  public static let barCenter = 4.25
  private static let rowsPerAmplitude = 8.0
  private static let assemblyStart = 2.03

  private let frame: WelcomeFrame
  private let wave: WelcomeWave
  private let step, rowStep, settle: Double
  public let waveOpacity: Double

  public init(_ frame: WelcomeFrame) {
    self.frame = frame
    wave = WelcomeWave(WelcomeFrame(time: frame.time * 1.17, size: frame.size))
    let amplitude = min(frame.size.height * 0.18, frame.size.width * 0.116, 172)
    let span = min(1020, frame.size.width * 0.52)
    let side = frame.side
    settle = frame.flight(Self.assemblyStart, 3.49)
    step = (2 * span / Double(Self.columns)) * (1 - settle) + side / Double(Self.iconColumns) * settle
    rowStep = amplitude / Self.rowsPerAmplitude * (1 - settle) + side / Double(Self.rows) * settle
    waveOpacity = 1 - frame.phase(2.78, 3.02)
  }

  /// Rows run from the top of the icon down. Drawing coordinates point up.
  public func position(column: Int, row: Int) -> (x: Double, y: Double) {
    (
      x: (Double(column - Self.columns / 2) + 0.5) * step,
      y: (Double(Self.rows / 2 - row) - 0.5 * settle) * rowStep)
  }

  // Sample each curve once per column. Its distance from a row determines the light.
  private struct Band {
    let center, radius, depth: Double

    init(_ wave: WelcomeWave, _ x: Double, _ strand: Double, join: Double) {
      let profile = wave.profile(x, strand: strand)
      let width = 1.2 + profile.width * 1.48 * rowsPerAmplitude
      center = profile.center * rowsPerAmplitude * (1 - join) + (0.5 - strand * barCenter) * join
      radius = width * (1 - join) + 4.4 * join
      depth = profile.depth * (1 - join) + 0.65 * join
    }

    func sample(_ row: Int) -> (light: Double, lane: Double) {
      let distance = abs(Double(rows / 2 - row) - center) / radius
      return (WelcomeFrame.ease(1 - distance) * (0.92 + 0.18 * depth), distance)
    }
  }

  public struct Column: Sendable {
    private let green, red: Band
    private let frame: WelcomeFrame
    private let x, edge, pulse, reach: Double
    public let join: Double

    fileprivate init(_ index: Int, frame: WelcomeFrame, wave: WelcomeWave) {
      self.frame = frame
      x = (Double(index) + 0.5) * 2 / Double(columns) - 1
      let delay = 0.18 * abs(x)
      join = frame.flight(assemblyStart + delay, 2.90 + delay)
      green = Band(wave, x, 1, join: join)
      red = Band(wave, x, -1, join: join)
      edge = WelcomeFrame.ease((1.06 - abs(x)) / 0.28)
      pulse = 0.5 + 0.5 * cos(9 * x - 6 * frame.time)
      reach = 58 - 46 * frame.phase(2.09, 2.91)
    }

    /// The brighter wave owns the cell at a crossing.
    public func sample(row: Int, seed: Double, barX: Double) -> (positive: Bool, light: Double) {
      let add = green.sample(row)
      let remove = red.sample(row)
      let positive = add.light >= remove.light
      let band = positive ? add : remove
      let lit = frame.illumination(distance: abs(x), lane: band.lane, seed: seed)
      let coverage = WelcomeFrame.ease((reach + 4 - barX) / 8)
      let crest = max(0, 1 - abs(reach - 6 - barX) / 9)
      let glow = 0.75 + 0.24 * seed + 0.25 * pulse + (0.2 + 0.42 * crest) * join
      return (positive, min(1, band.light * glow * sqrt(lit) * edge) * coverage)
    }
  }

  public func column(_ index: Int) -> Column {
    Column(index, frame: frame, wave: wave)
  }
}
