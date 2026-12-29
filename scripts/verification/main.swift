import Foundation

let usage = """
  Usage
  ./scripts/verify plan [--base REF | --local] [--risk NAME ...] [--json]
  ./scripts/verify run [plan options] [--headless] [--timeout SECONDS]
  ./scripts/verify report [--json]
  ./scripts/verify drift [--commit FULL_SHA]
  ./scripts/verify handoff --decision TEXT --risk TEXT --next TEXT
  ./scripts/verify resume FILE
  ./scripts/verify queue {add,list,tick,cancel,review} --help
  ./scripts/verify targets [--json]
  ./scripts/verify docs
  ./scripts/verify test

  Compare against the merge base with origin/main by default. --local omits branch commits.
  Add a --risk for each extra concern: \(Risk.allCases.map(\.rawValue).joined(separator: ", ")).
  Planning does not run the checks. Exit 1 indicates findings, 2 an incomplete plan or error.
  """

func json(_ value: some Encodable) throws {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func run() throws -> Int32 {
  var args = CommandLine.arguments.dropFirst()
  let action = args.popFirst()
  if action == "--help" || action == "-h" {
    print(usage)
    return 0
  }
  if action == "targets" && (args.isEmpty || Array(args) == ["--json"]) {
    let report = try TargetReport(inventory: FileHandle.standardInput.readDataToEndOfFile())
    if !args.isEmpty {
      try json(report)
    } else if report.issues.isEmpty {
      print(
        "Source membership passed · \(report.xcodeFiles) Xcode files · \(report.cltFiles) CLT files"
      )
    } else {
      for issue in report.issues { print(issue) }
    }
    return report.issues.isEmpty ? 0 : 1
  }
  if action == "_desktop" { return desktopAvailable() ? 0 : 2 }
  if action == "_objects", let commit = args.popFirst(), args.isEmpty {
    let git = try Git(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    guard try git.commit(commit) == commit else {
      throw Problem("Expected a full local commit ID.")
    }
    let entries = try git.run(["ls-tree", "-r", "-l", "-z", commit]).fields
    var total = 0
    for row in entries {
      let parts = row.prefix { $0 != "\t" }.split(separator: " ")
      guard parts.count == 4, ["100644", "100755"].contains(parts[0]),
        let size = Int(parts[3]), size <= 32_000_000, size >= 0
      else { throw Problem("Unsupported entry in candidate tree.") }
      total += size
    }
    guard !entries.isEmpty, entries.count <= 10_000, total <= 256_000_000 else {
      throw Problem("Candidate exceeds the static check budget.")
    }
    try json(git.string(["rev-parse", "--path-format=absolute", "--git-path", "objects"]))
    return 0
  }
  guard action == "plan" || action == "_snapshot" || action == "_whitespace" else {
    throw Problem(usage)
  }
  var local = false
  var base: String?
  var machine = false
  var risks = Set<Risk>()
  while let option = args.popFirst() {
    switch option {
    case "--base" where !local && base == nil:
      guard let ref = args.popFirst(), !ref.isEmpty, !ref.hasPrefix("-") else {
        throw Problem(usage)
      }
      base = ref
    case "--local" where base == nil && !local: local = true
    case "--json" where !machine: machine = true
    case "--risk":
      guard let name = args.popFirst(), let risk = Risk(rawValue: name) else {
        throw Problem(usage)
      }
      risks.insert(risk)
    default: throw Problem(usage)
    }
  }
  let git = try Git(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
  guard try git.string(["rev-parse", "--show-prefix"]).isEmpty else {
    throw Problem("Run from the root of a Git worktree.")
  }
  let plan = try Plan(git: git, base: local ? nil : (base ?? "origin/main"), risks: risks)
  if action == "_snapshot" {
    try json(Snapshot(git: git, plan: plan))
    return 0
  }
  if action == "_whitespace" {
    try checkWhitespace(git: git, plan: plan)
    return 0
  }
  if machine { try json(plan) } else { plan.printSummary() }
  return plan.gaps.isEmpty ? 0 : 2
}

do {
  exit(try run())
} catch {
  FileHandle.standardError.write(Data("verify: \(error.localizedDescription)\n".utf8))
  exit(2)
}
