import Foundation

enum Risk: String, CaseIterable {
  case docs, verification, ci, swift, mcp, localization, tests, ui, scale, packaging, updates

  // Path rules are a minimum. A caller can add risks, never remove inferred ones.
  static func inferred(from path: String) -> [Risk] {
    if path == "AGENTS.md" || path == "Tests/check-docs.py" { return [.docs, .verification] }
    if path.hasPrefix("scripts/verification/") { return [.verification, .swift] }
    if path == ".github/workflows/ci.yml" || path == ".github/actionlint.yaml" {
      return [.ci, .verification]
    }
    if path.hasPrefix(".github/workflows/") { return [.ci, .updates] }
    if path == "Tests/verification-window.py" { return [.verification, .tests] }
    if path == "scripts/verify" || path == "Tests/verify.py"
      || path.hasPrefix("Tests/verification-") || path.hasPrefix(".agents/")
      || path.hasPrefix(".codex/")
    {
      return [.verification]
    }
    if path == "BRANDING.md" || path == "LICENSE" { return [.docs, .packaging] }
    if path.hasSuffix(".md") || path.hasPrefix("docs/images/") { return [.docs] }
    // This fixture pins its own SDK. It isn't the app's Sparkle lockfile.
    if path.hasPrefix("Tests/SwiftMCP/") { return [.mcp] }
    if path == "Sources/App/AppUpdates.swift" { return [.updates, .ui] }
    if path == "Info.plist" || path == "Sparkle-LICENSE.txt" || path == "Tests/updates.sh"
      || path == "Tests/AppcastProbe.swift"
      || path.hasSuffix("/Package.resolved") || path == "scripts/sign-appcast.sh"
    {
      return [.updates]
    }
    if path == "test.sh" || path.hasSuffix(".xctestplan") { return [.verification, .tests] }
    // Comparisons against older revisions include deletions from the former automation folder.
    if path.hasPrefix("Tests/Windows/") || path.hasPrefix("Tests/Automation/")
      || path == "Tests/fixtures.sh" || path == "Tests/Fixtures.swift"
    {
      return [.tests]
    }
    if path.hasPrefix("Diffside.xcodeproj/") || path == "build.sh" {
      return [.verification, .ui, .localization, .updates]
    }
    if path.hasPrefix("scripts/") || path == "install.sh" || path == "Tests/homebrew.sh"
      || path == "Tests/installation.sh"
    {
      return [.packaging]
    }
    if path.hasPrefix("MCP/") || path.hasPrefix("Shared/") || path == "Tests/ReviewClient.swift"
      || path == "Tests/Headless/SubscriptionTests.swift"
      || path == "Tests/Headless/PaginationTests.swift"
    {
      return [.mcp]
    }
    if path.hasSuffix(".strings") || path == "Tests/check-localizations.py" {
      return [.localization, .ui]
    }
    if path.hasPrefix("Sources/Settings/") { return [.ui, .mcp] }
    if path == "Tests/scale.sh" || path.hasPrefix("Tests/Harness/Scale")
      || path.hasPrefix("Tests/Harness/Benchmark")
    {
      return [.scale]
    }
    if [
      "Sources/Editor/", "Sources/Review/", "Sources/Images/", "Sources/App/Sidebar.swift",
      "Sources/App/TabStrip.swift", "Sources/App/Workspace.swift",
    ].contains(where: path.hasPrefix) {
      return [.ui, .scale]
    }
    if path.hasPrefix("Sources/") || path.hasPrefix("Resources/") || path == "Icon.swift"
      || path.hasPrefix("Tests/Harness/") || path == "Tests/ImageFixture.swift"
      || path == "Tests/tour-shots.sh" || path == "Tests/image-demo.sh"
    {
      return [.ui]
    }
    if path.hasPrefix("Packages/DiffsideCore/Sources/") {
      switch (path as NSString).lastPathComponent {
      case "ReviewStore.swift", "MCPClient.swift", "ReviewTarget.swift": return [.mcp]
      case "Patch.swift", "Repository.swift", "PreviewCache.swift", "ImageComparison.swift",
        "FileRow.swift", "TextMatch.swift":
        return [.ui, .scale]
      default: return [.swift]
      }
    }
    if path == "Packages/DiffsideCore/Package.swift" { return [.swift, .packaging] }
    if path.hasPrefix("Tests/Headless/") || path.hasPrefix("Packages/DiffsideCore/Tests/") {
      return [.swift]
    }
    if path == ".gitignore" || path.hasPrefix(".github/") { return [.verification] }
    return []
  }
}

struct Check: Encodable {
  let id: String
  let action: String
  let requires: String
  let effects: String
  let reasons: [String]
}

struct Plan: Encodable {
  let head: String
  let base: String?
  var baseCommit: String?
  var mergeBase: String?
  var paths: [String: [String]] = [:]
  var gaps: [String] = []
  var checks: [Check] = []

  init(git: Git, base: String?, risks: Set<Risk>) throws {
    self.base = base
    head = try git.commit("HEAD")
    // Disabling rename detection includes both endpoints without similarity scans.
    // Keep layers separate so an unstaged revert cannot hide a staged change.
    func changed(_ revisions: [String]) throws -> [String] {
      try git.diff(revisions, flags: ["--name-only", "-z", "--no-renames"]).fields
    }
    if let base {
      do {
        let tip = try git.commit(base)
        baseCommit = tip
        let ancestor = try git.string(["merge-base", "--all", tip, head])
        if ancestor.contains("\n") {
          gaps.append("Ambiguous merge base. Specify a single ancestor with --base.")
        } else {
          mergeBase = ancestor
          paths["branch"] = try changed([ancestor, head])
        }
      } catch {
        gaps.append(
          "Cannot compare \(base.debugDescription) with HEAD. Check local history or explicitly use --local."
        )
      }
    }
    paths["staged"] = try changed(["--cached", head])
    // With index refresh disabled, --name-only reports files that were
    // merely resaved. Numstat drops these and keeps mode-only changes.
    let rows = try git.diff([], flags: ["--numstat", "-z", "--no-renames"]).fields
    paths["unstaged"] = try rows.map { row in
      let parts = row.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count == 3 else { throw Problem("Unexpected Git numstat output.") }
      return String(parts[2])
    }
    paths["untracked"] = try git.run(["ls-files", "-z", "--others", "--exclude-standard"]).fields
    if !(try git.run(["ls-files", "-z", "--unmerged"])).isEmpty {
      gaps.append("Resolve unmerged paths before relying on this plan.")
    }
    var reasons: [Risk: String] = [:]
    for risk in risks { reasons[risk] = "requested" }
    for path in Set(paths.values.joined()).sorted() {
      let inferred = Risk.inferred(from: path)
      if inferred.isEmpty {
        gaps.append("Unclassified path \(path.debugDescription). Review its risks manually.")
      }
      if Self.containsLink(path) {
        gaps.append(
          "Symbolic link in \(path.debugDescription). Review its destination before running checks."
        )
      }
      for risk in inferred where reasons[risk] == nil { reasons[risk] = path.debugDescription }
    }
    checks = Self.select(reasons)
  }

  private static func containsLink(_ path: String) -> Bool {
    // A deleted path may now sit beneath a link. Stop at the first missing or linked component.
    var prefix = ""
    for part in path.split(separator: "/") {
      prefix += String(part)
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: prefix) else {
        break
      }
      if attributes[.type] as? FileAttributeType == .typeSymbolicLink { return true }
      prefix += "/"
    }
    return false
  }

  private static func select(_ reasons: [Risk: String]) -> [Check] {
    var result: [Check] = []
    let swift: [Risk] = [.swift, .mcp, .localization, .tests, .ui, .scale, .updates]
    let desktop = "Unlocked Mac and exclusive focus"
    let xcode = "Xcode 27.3+ and pinned packages"
    let product = "Replaces .build/Diffside.app"
    func add(_ id: String, _ risks: [Risk], _ action: String, _ requires: String, _ effects: String)
    {
      let why = risks.compactMap { risk -> String? in
        guard let first = reasons[risk] else { return nil }
        return "\(risk.rawValue) → \(first)"
      }
      if !why.isEmpty {
        result.append(
          Check(id: id, action: action, requires: requires, effects: effects, reasons: why))
      }
    }
    add(
      "docs", [.docs], "./scripts/verify docs && git diff --check",
      "Python 3. Inspect committed, staged and untracked documentation as well", "Read only")
    add(
      "ci", [.ci], "actionlint", "Local actionlint installation",
      "Validates workflow definitions offline")
    add(
      "targets", swift + [.packaging, .verification], "./scripts/verify targets",
      "Swift and the checked-out project", "Reads project, source folders and CLT inventory")
    add(
      "verification", [.verification, .packaging, .updates], "./scripts/verify test",
      "Swift, Git and Python 3", "Creates disposable fixtures")
    add("quick", swift, "./test.sh", xcode, "Writes .build/Xcode and uses disposable profiles")
    add(
      "mcp", [.mcp], "Inspect Quick protocol coverage, client availability and docs/mcp.md",
      "Test helper and disposable database", "No live reviews or client changes")
    add(
      "localization", [.localization],
      "Compile the full plan and run python3 Tests/check-localizations.py",
      "Use the extraction command in CONTRIBUTING.md", "Writes .build/Xcode")
    add(
      "windows", [.tests, .ui, .scale], "./test.sh windows-en", desktop,
      "Activates the AppKit test host")
    add(
      "previews-ru", [.tests, .ui, .scale], "./test.sh previews-ru", desktop,
      "Repeats the narrow image comparison in Russian. Saves private test attachments")
    add(
      "visual", [.ui], "Inspect affected behavior in English and Russian at narrow widths",
      "Synthetic examples in the test app",
      "Inspect focus, accessibility and clipping. Keep captures private")
    add(
      "scale", [.scale], "./Tests/scale.sh", desktop,
      "\(product) with a test driver. Restore even on failure")
    add(
      "homebrew", [.packaging, .updates], "./Tests/homebrew.sh", "macOS", "Uses a temporary home")
    add(
      "clt", [.packaging, .updates], "DIFFSIDE_CLT_ONLY=1 ./build.sh && ./Tests/installation.sh",
      "Command Line Tools", "\(product) and tests a temporary installation")
    add(
      "updates", [.updates],
      "./build.sh universal && ./Tests/installation.sh && ./Tests/updates.sh",
      xcode, "\(product), starts a loopback feed and uses a disposable key")
    add("release", swift + [.packaging], "./build.sh", xcode, product)
    return result
  }

  func printSummary() {
    print("Check plan only · \(base?.debugDescription ?? "local only") · HEAD \(head.prefix(12))")
    for layer in ["branch", "staged", "unstaged", "untracked"] {
      if let files = paths[layer], !files.isEmpty { print("  \(layer) · \(files.count) paths") }
    }
    for gap in gaps { print("Incomplete · \(gap)") }
    if checks.isEmpty && gaps.isEmpty { print("No changes or requested risks in scope.") }
    for check in checks {
      print("\n[\(check.id)] \(check.action)")
      print("  \(check.reasons.joined(separator: ", "))")
      print("  \(check.requires) · \(check.effects)")
    }
  }
}
