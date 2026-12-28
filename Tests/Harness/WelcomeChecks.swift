import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
  func checkTourPlayback() throws {
    try check(
      TourPage.allCases == [.compare, .progress, .comment, .revision, .pictures, .tabs],
      "feature tour order")
    let language = english ? "en" : "ru"
    try check(TourPage.compare.title == (english ? "Compare Branches" : "Сравнение веток"),
              "tour copy matches app language")
    let media = TourMedia()
    let expected: Set<TourPage> = [.progress, .comment, .revision, .pictures, .tabs]
    for page in TourPage.allCases {
      let resource = Bundle.main.url(forResource: "\(page)", withExtension: "png", subdirectory: "Tour")
      try check(resource?.pathComponents.contains("\(language).lproj") == true,
                "localized poster for \(page) in \(language)")
      let slide = media.load(page, motion: true)
      try check((slide.demo != nil) == expected.contains(page), "complete tour assets for \(page)")
      let still = media.load(page, motion: false)
      try check(still.demo == nil && still.image?.isValid == true, "static tour with reduced motion")
    }
  }

  func onboarding() async throws {
    try check(m.showingWelcome, "first launch welcomes")
    let temporaryDomain = "local.diffside.appearance-test." + UUID().uuidString
    let sampleDefaults = UserDefaults(suiteName: temporaryDomain)!
    sampleDefaults.set(
      ["0.000000, 0.000000, 458.000000, 700.000000, NO, NO"],
      forKey: "NSSplitView Subview Frames diffside, SidebarNavigationSplitView")
    let firstLaunch = ReviewLibrary(defaults: sampleDefaults)
    try check(firstLaunch.sidebarWidth == 458, "migrate sidebar width")
    firstLaunch.sidebarWidth = 393
    firstLaunch.saveSidebarWidth()
    try check(ReviewLibrary(defaults: sampleDefaults).sidebarWidth == 393, "persist sidebar width")
    firstLaunch.refreshSeconds = 30
    firstLaunch.restoreTabs = false
    firstLaunch.advanceAfterMark = true
    let restoredPreferences = ReviewLibrary(defaults: sampleDefaults)
    try check(
      restoredPreferences.refreshSeconds == 30 && !restoredPreferences.restoreTabs
        && restoredPreferences.advanceAfterMark, "general settings persist")
    let onboarding = ReviewTabs(defaults: sampleDefaults)
    let initialTab = onboarding.active
    try check(initialTab.showingWelcome && initialTab.tourPage == nil, "first launch welcomes")
    try check(
      !ReviewTabs(defaults: sampleDefaults).active.showingWelcome,
      "closing the first window without finishing does not replay the welcome")
    initialTab.advanceWelcome()
    onboarding.newTab()
    let anotherTab = onboarding.active
    try check(anotherTab.showingWelcome && anotherTab.tourPage == .compare, "shared first tour")
    anotherTab.leaveWelcome(.skip)
    anotherTab.finishWelcome()
    onboarding.activate(initialTab)
    onboarding.newTab()
    try check(
      !initialTab.showingWelcome && !onboarding.active.showingWelcome, "no replay on tab change")
    let nextLaunch = ReviewTabs(defaults: sampleDefaults)
    let firstShowing = nextLaunch.active.showingWelcome
    nextLaunch.newTab()
    try check(
      !firstShowing && !nextLaunch.active.showingWelcome,
      "no repeat after skipping, even if tab restoration is off")
    sampleDefaults.removeObject(forKey: "welcomeShown")
    sampleDefaults.set("{}", forKey: "settings")
    try check(!ReviewTabs(defaults: sampleDefaults).active.showingWelcome, "upgrade with preferences")
    sampleDefaults.removePersistentDomain(forName: temporaryDomain)
    func workspaceWindow() -> NSWindow? {
      NSApp.windows.first { $0.identifier?.rawValue == "diffside" && $0.isVisible }
    }
    try await waitFor { workspaceWindow() != nil }
    guard let launch = workspaceWindow() else { throw Problem("Welcome window missing") }
    launch.collectionBehavior.insert(.moveToActiveSpace)
    launch.setContentSize(NSSize(width: 1050, height: 640))
    launch.center()
    let origin = ProcessInfo.processInfo.systemUptime
    for (name, time) in [
      ("emerging", 0.54), ("opening", 1.02), ("wave", 1.81), ("merge", 2.68),
      ("ascii", 3.65), ("fill", 4.45), ("icon", 5.47), ("greeting", 6.78),
    ] {
      let delay = max(0, Int((origin + time - ProcessInfo.processInfo.systemUptime) * 1000))
      try await capture(name, launch, delay: delay)
    }
    try await waitFor { m.repo != nil && !m.busy }
    try check(m.showingWelcome && m.repo != nil, "preload while welcoming")
    try checkTourPlayback()
    let skipped = Review()
    skipped.leaveWelcome(.skip)
    skipped.advanceWelcome()
    try check(skipped.welcomeExit == .skip && skipped.tourPage == nil, "skip during launch")
    let fresh = Review()
    fresh.showWelcomePage(.tabs)
    fresh.advanceWelcome()
    try check(fresh.welcomeExit == .chooseFolder, "open a repository on first launch")
    m.advanceWelcome()
    try check(m.tourPage == .compare && m.welcomeExit == nil, "greeting to tour")
    try await capture("tour-first", launch, delay: 610)
    m.showWelcomePage(m.tourPage?.previous)
    try await capture("tour-back", launch, delay: 500)
    try check(m.tourPage == nil && m.showingWelcome, "back to greeting")
    launch.setContentSize(NSSize(width: 910, height: 540))
    m.advanceWelcome()
    try await capture("tour-compact", launch, delay: 600)
    for page in TourPage.allCases.dropFirst() {
      m.showWelcomePage(page)
      try await capture("tour-compact-\(page)", launch, delay: 550)
    }
    m.showWelcomePage(.compare)
    launch.setContentSize(NSSize(width: 1190, height: 750))
    launch.center()
    try check(
      Set(TourPage.allCases.map(\.imageDescription)).count == TourPage.allCases.count,
      "each screenshot has its own description")
    // Only sample the illustration, independent of titlebar focus and key highlights.
    func content(_ rep: NSBitmapImageRep) throws -> Data {
      guard let image = rep.cgImage, let sample = image.cropping(to: CGRect(
        x: image.width / 8, y: image.height / 8, width: image.width * 3 / 4,
        height: image.height / 3)), let data = sample.dataProvider?.data else {
        throw Problem("Missing tour image")
      }
      return data as Data
    }
    for page in TourPage.allCases {
      guard let image = page.screenshot else { throw Problem("Missing screenshot for \(page)") }
      try check(
        image.isValid && image.size.width > 500 && image.size.height > 240, "bundled screenshot")
      try check(m.tourPage == page && m.welcomeExit == nil, "correct feature order")
      let initial = try await snap("tour-\(page)", launch, delay: 550)
      if page == .progress {
        try await capture("tour-halfway", launch, delay: 830)
        try await capture("tour-all-reviewed", launch, delay: 3350)
      } else if page == .comment {
        try await capture("tour-drag", launch, delay: 360)
        try await capture("tour-draft", launch, delay: 910)
        try await capture("tour-question", launch, delay: 1220)
        let reply = try await snap("tour-answer", launch, delay: recording ? 1280 : 3770)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          try check(try content(initial) != content(reply), "agent demo plays after progress")
        }
      } else if page == .revision {
        try await capture("tour-original", launch, delay: 590)
        try await capture("tour-corrected", launch, delay: 1870)
      } else if page == .pictures {
        try await capture("tour-selection", launch, delay: 3140)
      } else if page == .tabs {
        try await capture("tour-playing", launch, delay: 1610)
        try await capture("tour-finished", launch, delay: 3100)
      }
      if page.next != nil { m.advanceWelcome() }
    }
    m.showWelcomePage(.comment)
    try check(m.tourPage == .comment, "page indicator jump")
    m.showWelcomePage(.tabs)
    await pause(450)
    m.advanceWelcome()
    m.leaveWelcome(.skip)
    try check(m.welcomeExit == .proceed && m.showingWelcome, "ignore duplicate welcome actions")
    try await waitFor { m.navigator.canvas?.enclosingScrollView != nil }
    try await capture("entering", launch, delay: 145)
    let editor = m.navigator.canvas?.enclosingScrollView
    let sizeDuringEntry = editor?.frame.size
    try await waitFor { !m.showingWelcome }
    try check(m.welcomeExit == nil && launch.attachedSheet == nil, "enter workspace")
    await pause(120)
    try check(
      editor != nil && editor === m.navigator.canvas?.enclosingScrollView
        && sizeDuringEntry == editor?.frame.size,
      "editor remains in place when the welcome overlay is removed")
    try check(m.tourPage == nil, "clear tour on exit")
    let savedOrigin = editor?.contentView.bounds.origin
    m.showingTourHelp = true
    try await waitFor { launch.attachedSheet != nil }
    if let sheet = launch.attachedSheet {
      defer { m.showingTourHelp = false }
      try await waitFor { sheet.isVisible }
      try await activateTestHost()
      sheet.makeKey()
      try await waitFor { sheet.isKeyWindow }
      try await capture("tour-help", sheet, delay: 510)
      func press(_ character: String, key: UInt16) {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
          context: nil, characters: character, charactersIgnoringModifiers: character,
          isARepeat: false, keyCode: key)!
        NSApp.sendEvent(event)
      }
      press("\u{f703}", key: 124)
      await pause(660)
      press(" ", key: 49)
      let paused = try await snap("tour-paused", sheet, delay: 180)
      let held = try await snap("tour-held", sheet, delay: 680)
      press(" ", key: 49)
      let continued = try await snap("tour-continued", sheet, delay: 1150)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let first = try content(paused)
        try check(first == (try content(held)) && first != (try content(continued)),
                  "Space pauses and resumes the demo in Help")
      }
    }
    m.showingTourHelp = false
    try await waitFor { launch.attachedSheet == nil }
    try check(
      editor === m.navigator.canvas?.enclosingScrollView
        && savedOrigin == editor?.contentView.bounds.origin,
      "replay preserves the editor and scroll position")
    print("Tour pages, bundle, back, skip, folder, exit and Help passed")
  }
}
