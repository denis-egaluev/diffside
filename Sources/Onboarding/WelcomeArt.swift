import DiffsideReview
import AppKit
import CoreText
import SwiftUI

struct WelcomeArt {
  // Sample the very image that will replace the text, including its transparency and bevel.
  @MainActor static let shared = WelcomeArt(icon: NSApp.applicationIconImage)
  let icon: Image
  private let cells: [[Cell]]
  private let face: CTFont
  private let alphabet: [CGGlyph]
  private static let symbols = Array("+*=:+#%+/*@".unicodeScalars)

  // The grain and icon sample stay with a cell through the entire animation.
  private struct Cell {
    let hash: Int
    let tint: Int
    let barX: Double
    let target: Target?

    init(column: Int, row: Int, bitmap: NSBitmapImageRep?) {
      let dx = Double(column - WelcomeGrid.columns / 2) + 0.5
      let dy = Double(WelcomeGrid.rows / 2 - row) - 0.5
      hash = seed(column, WelcomeGrid.rows - row)
      let grain = Double(hash % 29) / 28
      let shade = 0.22 + 0.20 * sin(0.43 * dx + 0.85 * dy) + 0.56 * grain
      tint = Int(shade * Double(tints.count))
      // The white bars slant right in the icon's 60 × 40 sample grid.
      barX = abs(dx - 0.48 * dy)

      let i = column - WelcomeGrid.iconInset
      let u = (Double(i) + 0.5) / Double(WelcomeGrid.iconColumns)
      let v = (Double(row) + 0.5) / Double(WelcomeGrid.rows)
      guard let bitmap, (0..<WelcomeGrid.iconColumns).contains(i),
        let color = bitmap.colorAt(
          x: Int(u * Double(bitmap.pixelsWide)), y: Int(v * Double(bitmap.pixelsHigh))),
        color.alphaComponent > 0.6
      else {
        target = nil
        return
      }

      // Light the bars first, then fill the tile outwards from the nearer bar.
      let iconSeed = seed(i, row)
      let tone = color.redComponent > 0.82 ? 8 : max(0, min(7, Int(color.greenComponent * 8)))
      let distance = hypot(max(0, barX - 10) / 18, abs(abs(dy) - WelcomeGrid.barCenter) / 12)
      let start = tone == 8 ? 2.51 + 0.13 * barX / 12 : 2.63 + 0.53 * distance + Double(hash) / 991 * 0.07
      let code: Unicode.Scalar = tone == 8
        ? (iconSeed.isMultiple(of: 4) ? "#" : "=")
        : symbols[iconSeed % symbols.count]
      target = Target(tone: tone, code: code, start: start, diagonal: 0.5 + 0.5 * (u - v))
    }
  }

  private struct Target {
    let tone: Int
    let code: Unicode.Scalar
    let start, diagonal: Double
  }

  @MainActor private init(icon image: NSImage) {
    icon = Image(nsImage: image)
    let face = CTFontCreateWithName("Menlo-Bold" as CFString, 13, nil)
    self.face = face
    let characters = (32...126).map { UniChar($0) }
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    CTFontGetGlyphsForCharacters(face, characters, &glyphs, characters.count)
    alphabet = glyphs

    var rect = CGRect(x: 0, y: 0, width: 512, height: 512)
    let bitmap = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
      .map { NSBitmapImageRep(cgImage: $0) }
    cells = (0..<WelcomeGrid.columns).map { column in
      (0..<WelcomeGrid.rows).map { row in
        Cell(column: column, row: row, bitmap: bitmap)
      }
    }
  }

  // Keep the variation tied to the cell, independent of the frame rate.
  private static func seed(_ i: Int, _ j: Int) -> Int {
    (i * 197 + j * 157 + i * j * 97) % 991
  }

  private func glyph(_ ascii: Unicode.Scalar) -> CGGlyph { alphabet[Int(ascii.value) - 32] }

  // Draw each group in one Core Text call instead of laying out a view per character.
  private struct Run {
    var glyphs = [CGGlyph]()
    var positions = [CGPoint]()
    mutating func add(_ glyph: CGGlyph, _ x: Double, _ y: Double) {
      glyphs.append(glyph)
      positions.append(CGPoint(x: x, y: y))
    }
    func draw(_ cg: CGContext, _ font: CTFont, _ r: Double, _ g: Double, _ b: Double, _ a: Double) {
      guard !glyphs.isEmpty && a > 0 else { return }
      cg.setFillColor(red: r, green: g, blue: b, alpha: a)
      CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, cg)
    }
  }

  private let shades = 24
  private static let tints: [(green: SIMD3<Double>, red: SIMD3<Double>)] = [
    (.init(0.18, 0.83, 0.68), .init(0.94, 0.30, 0.38)),
    (.init(0.33, 0.94, 0.65), .init(1.00, 0.45, 0.38)),
    (.init(0.54, 0.96, 0.85), .init(1.00, 0.59, 0.55)),
    (.init(0.45, 0.94, 0.90), .init(1.00, 0.52, 0.61)),
    (.init(0.72, 1.00, 0.88), .init(1.00, 0.72, 0.63)),
  ]

  private func waveGlyph(_ level: Int, positive: Bool, hash: Int) -> CGGlyph {
    let code: Unicode.Scalar
    switch level {
    case 1...5: code = "."
    case 6...9: code = ":"
    case 10...16 where hash % 11 < 2: code = positive ? ">" : "<"
    case 19... where hash % 13 < 4: code = positive ? "*" : "="
    default: code = positive ? "+" : "-"
    }
    return glyph(code)
  }

  func draw(_ cg: CGContext, frame f: WelcomeFrame) {
    // Anchor the echo grid to the final greeting while the icon is still settling.
    let center = f.echoes > 0 ? WelcomeFrame(time: WelcomeFrame.duration, size: f.size).center : f.center
    cg.translateBy(x: center.x, y: center.y)
    cg.scaleBy(x: 1, y: -1)
    cg.textMatrix = .identity
    guard f.time > 0 else { return }
    if f.echoes > 0 { drawEchoes(cg, frame: f) }
    guard f.reveal < 1 else { return }

    let side = f.side
    let size = min(15, side / (32.5 + 6.5 * f.phase(2.44, 3.30)))
    let font = CTFontCreateCopyWithAttributes(face, size, nil, nil)
    let grid = WelcomeGrid(f)
    let sweep = f.sweep
    var plus = [Run](repeating: Run(), count: grid.waveOpacity > 0 ? shades * Self.tints.count : 0)
    var minus = plus
    let blends = 12
    var ink = [Run](repeating: Run(), count: 9 * (blends + 1))
    var glints = [Run](repeating: Run(), count: 9)

    for (column, rows) in cells.enumerated() {
      let wave = grid.waveOpacity > 0 ? grid.column(column) : nil
      for (row, cell) in rows.enumerated() {
        if cell.target == nil && wave == nil { continue }
        let position = grid.position(column: column, row: row)
        let px = position.x - size * 0.30
        let py = position.y - size * 0.36
        let arrival = cell.target.map { f.phase($0.start, $0.start + 0.32) } ?? 0

        if let wave, arrival < 1 {
          let seed = Double(cell.hash) / 991
          let sample = wave.sample(row: row, seed: seed, barX: cell.barX)
          let light = sample.light * grid.waveOpacity * sqrt(1 - arrival)
          let level = Int((light * Double(shades)).rounded())
          if level > 0 {
            let bar = wave.join > 0.74 + 0.23 * seed && level > 12
            let code = bar ? glyph("=") : waveGlyph(level, positive: sample.positive, hash: cell.hash)
            let run = cell.tint * shades + level - 1
            if sample.positive {
              plus[run].add(code, px, py)
            } else {
              minus[run].add(code, px, py)
            }
          }
        }

        guard let target = cell.target, arrival > 0 else { continue }
        let character = glyph(target.code)
        // Retire each glyph just behind the diagonal reveal, including its overhanging edges.
        let distance = target.diagonal - sweep
        let remaining = min(1, max(0, (distance + 0.12) / 0.16))
        let opacity = target.tone == 8 ? sqrt(arrival) : arrival
        let blend = Int((opacity * remaining * Double(blends)).rounded())
        if blend > 0 { ink[blend * 9 + target.tone].add(character, px, py) }
        let edge = abs(distance)
        if edge < 0.12 {
          let strength = Int((1 - edge / 0.12) * 8)
          glints[strength].add(character, px, py)
        }
      }
    }

    if grid.waveOpacity > 0 { drawWaves(cg, font: font, frame: f, plus: plus, minus: minus) }
    for blend in 1...blends {
      let alpha = Double(blend) / Double(blends)
      for i in 0...7 {
        let k = Double(i) / 8
        ink[blend * 9 + i].draw(cg, font, 0.035 + 0.22 * k, 0.35 + 0.78 * k, 0.38 + 0.64 * k, alpha)
      }
      ink[blend * 9 + 8].draw(cg, font, 1, 1, 1, alpha)
    }
    for i in 1...8 {
      glints[i].draw(cg, font, 0.83, 1, 0.99, Double(i) / 8)
    }
  }

  private func drawWaves(
    _ cg: CGContext, font: CTFont, frame f: WelcomeFrame, plus: [Run], minus: [Run]
  ) {
    let exposure = f.phase(0, 0.58)
    // Let the texture recede as the waves straighten into the two white bars.
    let texture = 1 - f.phase(2.26, 2.77)
    for (index, tint) in Self.tints.enumerated() {
      for i in 1...shades {
        let run = index * shades + i - 1
        let k = Double(i) / Double(shades)
        let baseGreen = SIMD3(0.17 + 0.37 * k, 0.96, 0.72 + 0.13 * k)
        let baseRed = SIMD3(1, 0.31 + 0.28 * k, 0.37 + 0.18 * k)
        let green = baseGreen + (tint.green - baseGreen) * (k * texture)
        let red = baseRed + (tint.red - baseRed) * (k * texture)
        plus[run].draw(cg, font, green.x, green.y, green.z, k * exposure)
        minus[run].draw(cg, font, red.x, red.y, red.z, min(1, k * 1.13) * exposure)
      }
    }
  }

  // The completed icon sends a soft pulse back out along both sides of the window.
  private func drawEchoes(_ cg: CGContext, frame f: WelcomeFrame) {
    let extent = min(f.size.width / 2, 1140)
    let height = min(118, f.size.height * 0.14)
    guard extent > 0, height > 0 else { return }
    var plus = [Run](repeating: Run(), count: 17)
    var minus = plus
    let expansion = f.phase(5.39, 6.45)
    for i in 0...Int(extent / 10) {
      let x = Double(i) * 10
      let u = x / extent
      let edge = min(1, max(0, (x - 86) / 155)) * min(1, (1.08 - u) * 3.6)
      let age = f.phase(5.27 + 0.55 * u, 5.84 + 0.55 * u)
      let front = max(0, 1 - abs(u - expansion * 1.4) * 4)
      guard age > 0 && edge > 0 else { continue }
      let fan = height * (0.36 + 0.64 * age + 0.24 * front)
      let right = sin(6.6 * u + 1.2 * age + 0.37 * sin(7.7 * u - 1.8 * age))
      let left = sin(7.4 * u + 0.72 * age - 0.46 * cos(5.1 * u + 1.5 * age))
      let strength = age * edge * (0.68 + 0.29 * cos(4 * u) + front)
      for row in -14...14 {
        let y = Double(row) * 12
        let dot = Self.seed(i, row + 14) % 11 < 6
        func level(_ center: Double) -> Int {
          let falloff = WelcomeFrame.ease(1 - abs(y / fan - center))
          return min(16, Int((strength * 13 * falloff).rounded()))
        }
        let green = level(0.65 * right + 0.16)
        let red = level(0.05 - 0.56 * left)
        if green > 0 { plus[green].add(glyph(dot || green < 4 ? "." : "+"), x - 4, y) }
        if red > 0 { minus[red].add(glyph(dot || red < 4 ? "." : "-"), -x - 4, y) }
      }
    }
    for i in 1...16 {
      let alpha = Double(i) * 0.027 * f.echoes
      plus[i].draw(cg, face, 0.36, 0.94, 0.84, alpha)
      minus[i].draw(cg, face, 1, 0.54, 0.56, alpha * 1.1)
    }
  }
}
