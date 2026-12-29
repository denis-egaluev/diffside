import SwiftUI

struct WindowGuard: NSViewRepresentable {
  let tabs: ReviewTabs
  func makeNSView(context: Context) -> Monitor { Monitor(tabs) }
  func updateNSView(_ view: Monitor, context: Context) {
    view.protect = tabs.needsExitConfirmation
  }

  final class Monitor: NSView {
    let tabs: ReviewTabs
    private var gate: CloseGate?
    var protect = false {
      didSet { if protect != oldValue { updateGate() } }
    }

    private func updateGate() {
      guard let window else { return }
      if protect && gate == nil {
        gate = CloseGate(original: window.delegate, tabs: tabs)
        window.delegate = gate
      } else if !protect, let gate {
        if window.delegate === gate { window.delegate = gate.original }
        self.gate = nil
      }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window, let gate, window.delegate === gate {
        window.delegate = gate.original
        self.gate = nil
      }
      super.viewWillMove(toWindow: newWindow)
    }
    private weak var responder: NSResponder?
    init(_ tabs: ReviewTabs) {
      self.tabs = tabs
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      guard let window else { return }
      // The window's hosting group is separate from the SwiftUI content.
      window.contentView?.setAccessibilityLabel("Diffside")
      center.addObserver(
        self, selector: #selector(leaving), name: NSWindow.didResignKeyNotification, object: window)
      center.addObserver(
        self, selector: #selector(returning), name: NSWindow.didBecomeKeyNotification,
        object: window)
      updateGate()
    }

    @objc private func leaving() {
      responder = window?.firstResponder
    }

    @objc private func returning() {
      guard let window, let previous = responder as? NSView, previous.window === window,
        window.attachedSheet == nil, !previous.isHiddenOrHasHiddenAncestor
      else { return }
      responder = nil
      if window.firstResponder !== previous { window.makeFirstResponder(previous) }
    }
  }

  private final class CloseGate: NSObject, NSWindowDelegate {
    nonisolated(unsafe) weak var original: NSWindowDelegate?
    let tabs: ReviewTabs
    init(original: NSWindowDelegate?, tabs: ReviewTabs) {
      self.original = original
      self.tabs = tabs
    }

    override nonisolated func responds(to selector: Selector!) -> Bool {
      super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
      original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
      guard original?.windowShouldClose?(sender) != false else { return false }
      guard tabs.needsExitConfirmation else { return true }
      Task {
        if await tabs.confirmExit() { sender.performClose(nil) }
      }
      return false
    }
  }
}
