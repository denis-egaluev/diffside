import DiffsideReview
import DiffsideCore
import AppKit

extension WindowChecks {
  func refreshTests() async throws {
    let fm = FileManager.default
    let folder = Bundle.main.bundleURL.deletingLastPathComponent()
      .appendingPathComponent("auto-\(UUID().uuidString)")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let git = try Git(folder)
    _ = try git.run(["init", "-q", "-b", "main"])
    _ = try git.run(["config", "--local", "user.name", "Анна Петрова"])
    _ = try git.run(["config", "--local", "user.email", "anna@example.invalid"])
    let file = folder.appendingPathComponent("Trail.swift")
    func write(_ value: String) throws { try Data(value.utf8).write(to: file) }
    try write("let minutes = 42\n")
    let sample = Review()
    sample.showingWelcome = false
    sample.open(folder.path)
    try await waitFor { !sample.busy && sample.preview != nil && sample.pending == nil }
    let first = sample.revision
    guard let profile = sample.discussions.reviewer else { throw Problem("Missing Git profile") }
    try check(profile.identity.initials == "АП", "reviewer loaded from the opened repository")
    let second = Review(library: sample.library)
    second.open(folder.path)
    try await waitFor { !second.busy && second.discussions.reviewer != nil }
    try check(second.discussions.reviewer?.photo === profile.photo, "shared profile across tabs")
    _ = try git.run(["config", "--local", "user.name", "Alex"])
    _ = try git.run(["config", "--local", "user.email", "alex@example.invalid"])
    await sample.checkForChanges()
    try check(
      sample.discussions.reviewer?.identity.name == "Alex"
        && sample.discussions.reviewer?.photo !== profile.photo
        && second.discussions.reviewer?.identity.name == "Анна Петрова",
      "independent tab identity and config-only update")
    second.stop()
    try check(
      sample.checkedAt != nil && sample.refreshHelp.contains(english ? "Last checked" : "Последняя проверка"),
      "last successful check exposed")
    try check(first == sample.revision && !sample.busy, "no reload on unchanged checkout")
    sample.mark()
    sample.newComment()
    sample.discussions.text = "Не потеряй"
    try check(sample.refreshStatus?.contains(english ? "paused" : "паузе") == true, "visible pause")
    try write("let minutes = 120\n")
    await sample.checkForChanges()
    try check(
      sample.discussions.text == "Не потеряй" && sample.revision == first, "pause while writing")
    sample.discussions.reset()
    sample.library.refreshSeconds = 0
    await sample.checkForChanges()
    try check(sample.revision == first, "manual refresh mode")
    sample.library.refreshSeconds = 5
    await sample.checkForChanges()
    try check(
      sample.revision > first && sample.preview?.patch.contains("120") == true && !sample.viewed,
      "live edit updates open file and invalidates mark")
    try check(
      sample.refreshStatus?.contains(
        english ? "Files changed since last refresh" : "Изменено с прошлого обновления") == true,
      "background update status")
    func manualRefresh() async throws {
      sample.refresh()
      try await waitFor { !sample.busy && sample.preview != nil && sample.pending == nil }
    }
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    func save(_ minutes: Int) throws {
      try write("let minutes = \(minutes)\n")
      try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: file.path)
    }
    try save(42)
    await sample.checkForChanges()
    try check(sample.viewed, "background refresh recognizes restored contents")
    try await manualRefresh()
    try check(sample.viewed, "manual refresh agrees on reviewed contents")
    sample.reviewFilter = .unreviewed
    try save(43)
    await sample.checkForChanges()
    try check(
      !sample.viewed && sample.visible == [0] && sample.preview?.patch.contains("43") == true,
      "same-size edit with restored mtime updates the preview and unhides the file")
    try await manualRefresh()
    try check(!sample.viewed, "manual refresh agrees after a same-size edit")
    try save(42)
    try await manualRefresh()
    try check(sample.viewed && sample.visible.isEmpty, "reverting restores the mark and filter")
    sample.reviewFilter = .all
    try Data(count: 8_000_001).write(to: file)
    await sample.checkForChanges()
    sample.mark()
    try check(!sample.viewed && sample.alert != nil, "unverified file stays unreviewed")
    sample.alert = nil
    try write("let minutes = 120\n")
    await sample.checkForChanges()
    let current = sample.revision
    try Data("let title = 0".utf8).write(to: folder.appendingPathComponent("Another.swift"))
    await sample.checkForChanges()
    try check(
      sample.current?.path == "Trail.swift" && sample.files.count == 2
        && current == sample.revision,
      "insertion earlier in the navigator keeps the editor")
    sample.library.advanceAfterMark = true
    sample.mark()
    try await waitFor { sample.current?.path == "Another.swift" && sample.pending == nil }
    _ = try git.run(["add", "."])
    _ = try git.run([
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "commit", "-qm", "base",
    ])
    await sample.checkForChanges()
    try await waitFor { !sample.busy && sample.files.isEmpty }
    _ = try git.run(["switch", "-qc", "feature"])
    try write("let minutes = 180\n")
    await sample.checkForChanges()
    try await waitFor {
      !sample.busy && sample.pending == nil && sample.repo?.info.branch == "feature"
    }
    try check(sample.preview?.patch.contains("180") == true, "branch switch")
    _ = try git.run([
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
      "-c", "commit.gpgsign=false", "commit", "-qam", "feature",
    ])
    await sample.checkForChanges()
    try check(sample.diff?.count == 1 && sample.refreshIssue == nil, "new commit noticed")
    sample.setSplit(true)
    try await waitFor { sample.pending == nil }
    try check(sample.patch.rows.first?.count == 2, "ordinary comparison has two columns")
    try FileManager.default.removeItem(at: file)
    await sample.checkForChanges()
    try check(
      sample.oneSided && sample.patch.rows.first?.count == 1 && sample.prefs.split,
      "one column for deleted file")
    try write("let minutes = 192\n")
    await sample.checkForChanges()
    try check(!sample.oneSided && sample.patch.rows.first?.count == 2, "restore split layout")
    sample.stop()
    print(
      "Background Git refresh, no-op, disabled mode, auto-advance, pending text, branch and commit passed"
    )
  }
}
