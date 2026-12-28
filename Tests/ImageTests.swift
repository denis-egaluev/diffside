import Testing
import DiffsideCore
import AppKit

struct ImageTests {
  @Test("Difference and zoom labels distinguish original pixels from preview pixels")
  func imageLabels() throws {
    func png(_ width: Int, red: UInt8) throws -> Data {
      let height = width / 2
      let bitmap = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      bitmap.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
      bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
      bitmap.setFillColor(red: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
      bitmap.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
      let image = try #require(bitmap.makeImage())
      return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    let small = try png(640, red: 0)
    let original = try PicturePair(before: small, after: png(640, red: 1))
    let pixel = try original.difference()
    try #require(!original.reduced && pixel.changed == 1 && pixel.total == 640 * 320)
    let identical = try PicturePair(before: small, after: small)
    let unchanged = try identical.difference()

    let black = try png(4096, red: 0)
    let previews = try PicturePair(before: black, after: png(4096, red: 1))
    let match = try previews.difference()
    try #require(previews.reduced && match.changed == 0 && match.total == 2560 * 1280)
    let visible = try PicturePair(before: black, after: png(4096, red: 255))
    let mark = try visible.difference()
    try #require(mark.changed > 0)

    for language in ["en", "ru"] {
      let url = Fixtures.tests.deletingLastPathComponent()
        .appendingPathComponent("Resources/\(language).lproj")
      let bundle = try #require(Bundle(url: url))
      let en = language == "en"
      #expect(original.zoomLabel(bundle: bundle) == (en ? "Original (100%)" : "Оригинал (100 %)"))
      #expect(previews.zoomLabel(bundle: bundle) == (en ? "Preview (100%)" : "Превью (100 %)"))
      let full = original.differenceLabels(for: pixel, bundle: bundle)
      #expect(full.summary.hasPrefix(en ? "Changed pixels · 1 (< " : "Изменено пикселей · 1 (< "))
      let exact = en ? "Changed pixels, 1 of " : "Изменено пикселей — 1 из "
      #expect(full.detail == exact + pixel.total.formatted())
      let same = identical.differenceLabels(for: unchanged, bundle: bundle)
      #expect(same.summary == (en ? "The images are identical" : "Все пиксели совпадают"))

      let zero = previews.differenceLabels(for: match, bundle: bundle)
      #expect(zero.summary == (en ? "The previews match" : "Превью совпадают"))
      let changed = visible.differenceLabels(for: mark, bundle: bundle)
      let prefix = en ? "Changed preview pixels" : "Изменено пикселей в превью"
      #expect(changed.summary.hasPrefix("\(prefix) · \(mark.changed) "))
      let separator = en ? ", " : " — "
      let of = en ? " of " : " из "
      #expect(zero.detail == prefix + separator + "0" + of + match.total.formatted())
      #expect(changed.detail == prefix + separator + mark.changed.formatted() + of + mark.total.formatted())
    }
  }

  @Test("Pixel masks, dimensions, opacity and image annotations")
  func compareImages() throws {
    func png(_ w: Int, _ h: Int, mark: Double? = nil) throws -> Data {
      let bitmap = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      bitmap.clear(CGRect(x: 0, y: 0, width: w, height: h))
      if let mark {
        bitmap.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: mark)
        bitmap.fill(CGRect(x: 1, y: h - 1, width: 1, height: 1))
      }
      return NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(
        using: .png, properties: [:])!
    }
    let empty = try png(4, 3)
    let stamp = try png(4, 3, mark: 1)
    let faded = try png(4, 3, mark: 0.5)
    let diff = try PicturePair(before: stamp, after: faded).difference()
    try #require(diff.changed == 1 && diff.total == 12, "one changed alpha")
    let mask = NSBitmapImageRep(cgImage: diff.layer)
    try #require(
      mask.colorAt(x: 1, y: 0)!.alphaComponent == 1
        && mask.colorAt(x: 1, y: 2)!.alphaComponent == 0, "mask aligned to source")
    try #require(
      try PicturePair(before: empty, after: stamp).difference().changed == 1, "transparent source")
    try #require(try PicturePair(before: stamp, after: stamp).difference().changed == 0, "same image")
    let bigger = try PicturePair(before: stamp, after: png(5, 4, mark: 1))
    let sizeDiff = try bigger.difference()
    try #require(
      bigger.width == 5 && bigger.height == 4 && sizeDiff.changed == 8,
      "top-left registration and bounds")
    let added = try PicturePair(before: nil, after: stamp)
    let removed = try PicturePair(before: stamp, after: nil)
    try #require(
      !added.both && added.new != nil && removed.new == nil && removed.old != nil, "one-sided image"
    )
    let large = try PicturePair(before: png(4000, 2000), after: png(2000, 1000))
    try #require(
      large.reduced && large.width <= 2560 && large.new?.image.width == large.width / 2,
      "common downsampling")
    let canvas = CGSize(width: 710, height: 355)
    let new = large.new!
    let size = large.drawnSize(of: new, in: canvas)
    try #require(size == CGSize(width: 355, height: 177.5), "new image uses only part of the canvas")
    let first = ImagePoint(x: 0, y: 0, width: 2000, height: 1000)
    let last = ImagePoint(x: 1999, y: 999, width: 2000, height: 1000)
    try #require(new.point(at: .zero, in: size) == first, "top left")
    try #require(new.point(at: CGPoint(x: 354.99, y: 177.49), in: size) == last, "last pixel")
    for outside in [CGPoint(x: -1, y: 0), CGPoint(x: 355, y: 0), CGPoint(x: 30, y: 178)] {
      try #require(new.point(at: outside, in: size) == nil, "no points on padding")
    }
    for pixel in [first, last, ImagePoint(x: 420, y: 318, width: 2000, height: 1000)] {
      let resized = CGSize(width: 271.5, height: 135.75)
      let center = new.position(of: pixel, in: resized)!
      try #require(new.point(at: center, in: resized) == pixel, "resize preserves original pixels")
      try #require(large.old!.position(of: pixel, in: resized) == nil, "mismatched dimensions")
    }
    try #require(added.new?.point(at: .zero, in: canvas)?.width == 4, "added image")
    try #require(removed.new?.point(at: .zero, in: canvas) == nil, "no point on a deletion")
    let invalid = try? PicturePair(before: Data([0, 1, 2]), after: stamp)
    let full = new.selection(from: .zero, to: CGPoint(x: 450, y: 200), in: size)!
    try #require(
      full.areaWidth == 2000 && full.areaHeight == 1000 && full.x == 0 && full.y == 0,
      "area clips at the new image bounds")
    let a = CGPoint(x: 32, y: 7)
    let b = CGPoint(x: 189, y: 97)
    let area = new.selection(from: a, to: b, in: size)!
    try #require(area == new.selection(from: b, to: a, in: size), "reverse drag")
    try #require(new.region(of: full, in: canvas)?.size == canvas, "rescale rectangle")
    try #require(
      new.selection(from: .zero, to: CGPoint(x: 1, y: 2), in: size) == first, "click jitter")
    try #require(
      new.selection(from: CGPoint(x: 356, y: 0), to: .zero, in: size) == nil,
      "no dragging from the old image or padding")
    var bad = area
    bad.areaWidth = .max
    try #require(!bad.belongs(to: new), "oversized rectangle")
    let roundtrip = try JSONDecoder().decode(ImagePoint.self, from: JSONEncoder().encode(area))
    try #require(roundtrip == area, "area survives storage")
    try #require(invalid == nil, "bad bytes")
    print("Pixel mask, opacity, bounds, orientation, additions, deletions and scaling passed")
  }
}
