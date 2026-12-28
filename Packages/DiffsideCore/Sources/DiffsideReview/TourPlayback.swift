import Foundation

public struct TourPlayback: Sendable {
  public init() {}

  public private(set) var elapsed: TimeInterval = 0
  public private(set) var start: Date?
  public private(set) var paused = false

  public func position(at now: Date, duration: TimeInterval) -> TimeInterval {
    min(duration, elapsed + (start.map { max(0, now.timeIntervalSince($0)) } ?? 0))
  }

  public mutating func update(active: Bool, duration: TimeInterval, now: Date = Date()) {
    elapsed = position(at: now, duration: duration)
    start = active && !paused && elapsed < duration ? now : nil
  }

  public mutating func toggle(duration: TimeInterval, now: Date = Date()) {
    if position(at: now, duration: duration) >= duration {
      self = TourPlayback()
    } else {
      paused.toggle()
    }
    update(active: true, duration: duration, now: now)
  }
}
