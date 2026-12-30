import DiffsideReview
import DiffsideCore
import AppKit
import SwiftUI

// SwiftUI's horizontal ScrollView can omit the tab buttons from the in-process
// accessibility tree. Measure the selected close button without intercepting input.
struct TabCloseMarker: NSViewRepresentable {
  final class Marker: NSView {}
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) {}
}

// The grouped settings form can omit its switches from in-process AX.
struct UnstagedToggleMarker: NSViewRepresentable {
  final class Marker: NSView {}
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) {}
}

// Command-line drivers are opt-in. The Xcode test bundles start their own scenarios.
@MainActor
func runTestDriver() async {
  #if TOUR_SHOTS
    await runTourShots()
  #elseif SCALE_TEST
    await runScale()
  #elseif BENCHMARK
    await runBenchmark()
  #elseif WINDOW_CHECKS
    do {
      try await WindowChecks(m: .shared).runWindowChecks()
      exit(0)
    } catch {
      print("Native UI test error:", error.localizedDescription)
      exit(1)
    }
  #endif
}

// A hosted test launched by xcodebuild can begin in the background. Ask Launch Services
// to activate this exact test bundle before exercising first-responder and key-window behavior.
@MainActor
func activateTestHost() async throws {
  guard !NSApp.isActive else { return }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = true
  configuration.createsNewApplicationInstance = false
  let host = try await NSWorkspace.shared.openApplication(
    at: Bundle.main.bundleURL, configuration: configuration)
  guard host.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
    throw Problem("Another copy of the test host is running.")
  }
}

@MainActor
struct WindowChecks {
  let m: Review
  let english = Bundle.main.preferredLocalizations.first == "en"
  func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
  #if WINDOW_CHECKS
    let recording = true
  #else
    let recording = ProcessInfo.processInfo.environment["DIFFSIDE_CAPTURE"] == "1"
  #endif

  func waitFor(file: String = #fileID, line: Int = #line, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !predicate() {
      guard .now < deadline else {
        throw Problem("Timeout at \(file):\(line), busy=\(m.busy), files=\(m.files.count), "
          + "revision=\(m.revision) \(m.problem ?? "") \(m.alert ?? "")")
      }
      try await Task.sleep(for: .milliseconds(40))
    }
  }

  func check(_ test: Bool, _ what: String, file: String = #fileID, line: Int = #line) throws {
    if !test { throw Problem("\(file):\(line) — \(what)") }
  }

  func capture(_ name: String, _ w: NSWindow, delay: Int = 400, card: NSView? = nil) async throws {
    if recording { _ = try await snap(name, w, delay: delay, card: card) }
  }

  @discardableResult
  func snap(_ name: String, _ w: NSWindow, delay: Int = 400, card: NSView? = nil) async throws
    -> NSBitmapImageRep
  {
    await pause(delay)
    guard let view = card ?? w.contentView?.superview else { throw Problem("No view") }
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let rect = view.bounds
    guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else {
      throw Problem("No bitmap")
    }
    w.effectiveAppearance.performAsCurrentDrawingAppearance {
      view.cacheDisplay(in: rect, to: rep)
    }
    guard recording else { return rep }
    let file = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
      "\(name).png")
    try rep.representation(using: .png, properties: [:])!.write(to: file)
    print(
      name, "size", rect, "text rows", m.patch.rows.count, "positions",
      m.navigator.canvas?.positions.prefix(6) ?? [])
    return rep
  }

  // The title bar changes height as the toolbar changes. Wait for the control
  // to settle in window coordinates before sending the mouse events.
  func stableFrame(file: String = #fileID, line: Int = #line, _ measure: () -> CGRect?) async throws -> CGRect {
    var last = CGRect.zero
    var unchanged = 0
    try await waitFor(file: file, line: line) {
      let rect = measure() ?? .zero
      unchanged = !rect.isEmpty && rect == last ? unchanged + 1 : 0
      last = rect
      return unchanged >= 4
    }
    return last
  }

  func click(_ point: NSPoint, in window: NSWindow) throws {
    func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
      guard let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw Problem("Cannot create mouse event") }
      return event
    }
    // Tracking controls can wait synchronously for mouse-up. Queue it in this app only.
    let down = try mouse(.leftMouseDown)
    NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
    window.sendEvent(down)
  }

  func checkComparisonPicker(in w: NSWindow, review: Review, count: Int) async throws {
    func find(_ view: NSView) -> NSSegmentedControl? {
      if let control = view as? NSSegmentedControl, control.segmentCount == count { return control }
      for child in view.subviews {
        if let match = find(child) { return match }
      }
      return nil
    }
    func picker() -> NSSegmentedControl? {
      for item in w.toolbar?.items ?? [] {
        if let v = item.view, let control = find(v) { return control }
      }
      return nil
    }
    guard let control = picker() else { throw Problem("Missing comparison picker") }
    let frame = try await stableFrame { control.convert(control.bounds, to: nil) }
    if #available(macOS 27, *) {
      // An interactive toolbar background adds a second press animation to the entire picker.
      var parent = control.superview
      while let view = parent {
        if let glass = view as? NSGlassEffectView {
          try check(!glass.effectIsInteractive, "only the clicked segment responds to a press")
        }
        parent = view.superview
      }
    }
    let original = control.selectedSegment
    let modes = PictureMode.allCases
    func current() -> Int {
      if count == 2 { return review.prefs.split ? 1 : 0 }
      return modes.firstIndex(of: review.imageMode) ?? -1
    }
    try check(control.trackingMode == .selectOne && original == current(), "single selected mode")
    for step in 1...count {
      let index = (original + step) % count
      let point = CGPoint(
        x: frame.minX + frame.width * (CGFloat(index) + 0.5) / CGFloat(count), y: frame.midY)
      try click(point, in: w)
      try await waitFor { current() == index }
      for _ in 0..<18 {
        try check(
          picker() === control && control.selectedSegment == index && current() == index
            && control.convert(control.bounds, to: nil) == frame,
          "stable comparison selection and frame after mouse up")
        await pause(12)
      }
    }
    try await waitFor { review.pending == nil }
    print("Comparison control held its selection and position across", count, "clicks")
  }

  func workspace() async throws -> NSWindow {
    print("Startup", m.name, m.files.count)
    try await waitFor { m.navigator.canvas?.drawnRevision == m.revision && !m.busy && m.pending == nil }
    guard let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
      throw Problem("Window")
    }
    w.setContentSize(NSSize(width: 1360, height: 840))
    w.center()
    try check(w.identifier?.rawValue == "diffside", "workspace keyboard shortcuts")
    try await capture("native", w)
    print(m.files.count, m.totals, m.ref(m.base), m.ref(m.target))
    try check(!m.files.isEmpty && !m.patch.hunks.isEmpty, "changes")
    try check(!m.allReviewed, "unreviewed comparison")
    return w
  }

  func runWindowChecks() async throws {
    try await onboarding()
    if ProcessInfo.processInfo.environment["DIFFSIDE_TOUR_CHECK"] == "1" { return }
    let w = try await workspace()
    if ProcessInfo.processInfo.environment["DIFFSIDE_TAB_CHECK"] != "1" {
      try await editor(w)
      try await discussions(w)
    }
    try await refreshTests()
    if let demo = ProcessInfo.processInfo.environment["DIFFSIDE_DEMO_REPO"] {
      try await tabTests(w, demo: demo)
    }
    print("Native UI checks passed")
  }
}
