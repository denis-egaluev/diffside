import CoreGraphics
import CryptoKit
import Foundation

func desktopAvailable() -> Bool {
  guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
  return session[kCGSessionOnConsoleKey] as? Bool == true
    && session["CGSSessionScreenIsLocked"] as? Bool != true
}

private func digest(_ value: SHA256.Digest) -> String {
  value.map { String(format: "%02x", $0) }.joined()
}

// Do not trust timestamps, Git's stat cache or a list of changed names. A second edit
// to the same path can change the tested code without changing any of those.
private func fileIdentity(_ path: String) throws -> String {
  let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY)
  if fd < 0 && errno == ENOENT { return "deleted" }
  guard fd >= 0 else { throw Problem("Cannot safely read \(path.debugDescription).") }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  defer { try? handle.close() }
  var info = stat()
  guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
    throw Problem("Expected a regular file at \(path.debugDescription).")
  }
  var hash = SHA256()
  while let chunk = try handle.read(upToCount: 128 * 1024), !chunk.isEmpty {
    hash.update(data: chunk)
  }
  return "\(info.st_mode) \(digest(hash.finalize()))"
}

struct Snapshot: Encodable {
  let plan: Plan
  let planDigest: String
  let content: String
  let verifier: String
  let gitVersion: String

  init(git: Git, plan: Plan) throws {
    self.plan = plan
    // A Git exclusion can change the selected checks without changing the bytes of
    // any synchronized Swift source. Keep that scope separate from file identity.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    planDigest = digest(SHA256.hash(data: try encoder.encode(plan)))
    gitVersion = try git.string(["--version"])
    let index = try git.run(["ls-files", "--stage", "-z"])
    let names = try git.run(["ls-files", "--cached", "-z"])
    // Include ignored Swift sources picked up by synchronized folders and the CLT build.
    let extras = try git.run([
      "ls-files", "--others", "-z", "--", "Sources", "Shared", "MCP", "Tests",
      "Packages/DiffsideCore/Sources", "Packages/DiffsideCore/Tests", "scripts/verification",
    ])
    guard
      String(data: names, encoding: .utf8) != nil && String(data: extras, encoding: .utf8) != nil
    else { throw Problem("Unsupported filename encoding in the checkout.") }

    var source = SHA256()
    var tools = SHA256()
    source.update(data: index)
    let paths = Set(
      names.fields + (plan.paths["untracked"] ?? [])
        + extras.fields.filter { $0.hasSuffix(".swift") })
    for path in paths.sorted() {
      let identity = try fileIdentity(path)
      let record = Data("\(path)\0\(identity)\0".utf8)
      source.update(data: record)
      if path == "scripts/verify" || path.hasPrefix("scripts/verification/")
        || path == "scripts/clt-sources.sh" || path == "Tests/check-docs.py"
        || path == "Packages/DiffsideCore/Sources/DiffsideCore/Git.swift"
      {
        tools.update(data: record)
      }
    }
    content = digest(source.finalize())
    verifier = digest(tools.finalize())
  }
}

func checkWhitespace(git: Git, plan: Plan) throws {
  let comparisons =
    (plan.mergeBase.map { [[$0, plan.head]] } ?? []) + [["--cached", plan.head], []]
  for revisions in comparisons {
    _ = try git.diff(revisions, flags: ["--check"])
  }
  for path in plan.paths["untracked"] ?? [] where path.hasSuffix(".md") {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    if text.split(separator: "\n").contains(where: { $0.last == " " || $0.last == "\t" }) {
      throw Problem("Trailing whitespace in \(path.debugDescription).")
    }
  }
}
