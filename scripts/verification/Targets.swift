import Foundation

private typealias Object = [String: Any]
private typealias Membership = [String: [String]]

private let app = "Diffside"
private let harness = "DiffsideHarness"
private let server = "diffside-mcp"
private let testServer = "diffside-test-mcp"
private let quick = "DiffsideTests"
private let windows = "DiffsideWindowTests"
private let ui = "DiffsideUITests"
private let package = "Packages/DiffsideCore"
private let projectFile = "Diffside.xcodeproj/project.xcproj"

// These are directory boundaries, not a second list of application source files.
private let folders = [
  "Sources": [app, harness], "MCP": [server, testServer],
  "Shared": [app, harness, server, testServer, quick],
  "Tests/Harness": [harness], "Tests/Headless": [quick],
  "Tests/Windows": [windows], "Tests/Automation": [ui],
  "\(package)/Tests/DiffsideReviewTests": [quick],
]
private let individual = [
  "Tests/Fixtures.swift": [quick, windows, ui], "Tests/ReviewClient.swift": [harness, quick],
  "Tests/ImageFixture.swift": [], "Tests/AppcastProbe.swift": [], "Icon.swift": [],
]

private func validatePath(_ path: String) throws {
  let parts = path.split(separator: "/", omittingEmptySubsequences: false)
  guard !parts.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }) else {
    throw Problem("Unsafe project path \(path.debugDescription)")
  }
}

// Never traverse arbitrary paths from the project file. Read only the known source roots.
private func sources(_ path: String) throws -> [String] {
  let fm = FileManager.default
  let attributes = try fm.attributesOfItem(atPath: path)
  switch attributes[.type] as? FileAttributeType {
  case .typeDirectory:
    return try fm.contentsOfDirectory(atPath: path)
      .filter { !$0.hasPrefix(".") }.flatMap { try sources(path + "/" + $0) }
  case .typeRegular: return path.hasSuffix(".swift") ? [path] : []
  default:
    throw Problem("Unsupported link or special file \(path.debugDescription) in the source tree.")
  }
}

private func differences(_ label: String, _ expected: Membership, _ actual: Membership) -> [String]
{
  var issues = [String]()
  for path in Set(expected.keys).union(actual.keys).sorted() {
    let want = Set(expected[path] ?? [])
    let got = actual[path] ?? []
    for target in want.union(got).sorted() {
      let count = got.filter { $0 == target }.count
      let name = "\(label) · \(path.debugDescription) · \(target.debugDescription)"
      if !want.contains(target) {
        issues.append("\(name) · remove unintended membership")
      } else if count == 0 {
        issues.append("\(name) · restore missing membership or remove the exclusion")
      } else if count > 1 {
        issues.append("\(name) · remove duplicate membership (\(count) entries)")
      }
    }
  }
  return issues
}

private struct Project {
  var files: Membership
  var compiled: Membership = [:]
  var embedded: Membership = [:]
  var issues: [String] = []

  mutating func inspect(_ object: Object) throws {
    guard let targets = object["targets"] as? [Object], let groups = object["files"] as? [Object]
    else {
      throw Problem("Expected files and targets in \(projectFile).")
    }
    let names = targets.compactMap { $0["name"] as? String }
    for target in [app, harness, server, testServer, quick, windows, ui] {
      guard names.filter({ $0 == target }).count == 1 else {
        throw Problem("Expected one \(target) target in \(projectFile).")
      }
    }
    for entry in targets + [object] {
      let name = entry["name"] as? String ?? "project"
      if let settings = entry["build-settings"] as? Object,
        let key = settings.keys.sorted().first(where: {
          $0.hasPrefix("EXCLUDED_SOURCE_FILE_NAMES") || $0.hasPrefix("INCLUDED_SOURCE_FILE_NAMES")
        })
      {
        throw Problem(
          "Unsupported \(key) on \(name). Check conditional source membership in Xcode.")
      }
      if name == "project" { continue }
      let phases = entry["build-phases"] as? [Any] ?? []
      if !phases.contains(where: { $0 as? String == "compile-sources" }) {
        issues.append("Restore compile-sources on \(name).")
      }
      if name == server || name == testServer {
        let products = (entry["package-product-members"] as? [Object] ?? [])
          .compactMap { $0["product-name"] as? String }
        if products != ["DiffsideCore"] {
          issues.append("Keep \(name) dependent only on the DiffsideCore package product.")
        }
      }
      if name == app || name == harness {
        let helper = name == app ? server : testServer
        if entry["dependencies"] as? [String] != [helper] {
          issues.append("Restore the \(helper) dependency for \(name).")
        }
      }
    }
    try visit(groups, parent: "")
    let helpers = ["<PRODUCTS>/\(server)": [app], "<PRODUCTS>/\(testServer)": [harness]]
    issues += differences("Embed MCP server", helpers, embedded)
  }

  mutating func visit(_ entries: [Object], parent: String) throws {
    for entry in entries {
      let path = [parent, entry["path"] as? String ?? ""].filter { !$0.isEmpty }.joined(
        separator: "/")
      if !path.isEmpty { try validatePath(path) }
      let membership = entry["target-membership"] as? [Any] ?? []
      switch entry["kind"] as? String {
      case "group":
        guard let children = entry["children"] as? [Object] else {
          throw Problem("Unsupported group \(path.debugDescription).")
        }
        try visit(children, parent: path)
      case "folder":
        guard folders[path] != nil, let defaults = membership as? [String] else {
          throw Problem(
            "Unsupported synchronized folder \(path.debugDescription). Check its source boundaries."
          )
        }
        let prefix = path + "/"
        let members = files.keys.filter { $0.hasPrefix(prefix) }
        for file in members { compiled[file, default: []] += defaults }
        if let raw = entry["membership-exceptions"] {
          guard let exceptions = raw as? [Object] else {
            throw Problem("Invalid exceptions for \(path).")
          }
          for item in exceptions { try apply(item, prefix: prefix, members: members) }
        }
      case nil:
        if path.hasPrefix("<PRODUCTS>/") {
          for member in membership {
            let phase = member as? String ?? (member as? Object)?["build-phase"] as? String
            let suffix = "/copy/Embed MCP server"
            if let phase, phase.hasSuffix(suffix) {
              embedded[path, default: []].append(String(phase.dropLast(suffix.count)))
            }
          }
          continue
        }
        guard path.hasSuffix(".swift") else { continue }
        guard files[path] != nil else {
          throw Problem("Missing or unsupported Swift file \(path.debugDescription).")
        }
        for member in membership {
          let phase = member as? String ?? (member as? Object)?["build-phase"] as? String
          guard let phase, phase.hasSuffix("/compile-sources") else {
            throw Problem("Unsupported build phase for \(path.debugDescription).")
          }
          compiled[path, default: []].append(String(phase.dropLast("/compile-sources".count)))
        }
      default: throw Problem("Unsupported project entry \(path.debugDescription).")
      }
    }
  }

  mutating func apply(_ item: Object, prefix: String, members: [String]) throws {
    guard let target = item["target"] as? String,
      Set(item.keys).isSubset(of: ["target", "inclusions", "exclusions"])
    else { throw Problem("Unsupported membership exception in \(prefix).") }
    for key in ["exclusions", "inclusions"] {
      guard let raw = item[key] else { continue }
      guard let paths = raw as? [String] else { throw Problem("Invalid \(key) in \(prefix).") }
      for relative in paths {
        try validatePath(relative)
        let path = prefix + relative
        let matches = members.filter { $0 == path || $0.hasPrefix(path + "/") }
        if matches.isEmpty {
          issues.append("Remove stale \(key) entry \(path.debugDescription) for \(target).")
        }
        for match in matches {
          if key == "exclusions" {
            compiled[match]?.removeAll { $0 == target }
          } else {
            compiled[match, default: []].append(target)
            // Quick deliberately imports a subset of app code, never the entire folder.
            if target == quick && prefix == "Sources/" && path == match {
              files[match, default: []].append(quick)
            }
          }
        }
      }
    }
  }
}

struct TargetReport: Encodable {
  let xcodeFiles: Int
  let cltFiles: Int
  let issues: [String]

  init(inventory: Data) throws {
    let fm = FileManager.default
    for path in [
      "Diffside.xcodeproj", "Packages", package, "\(package)/Sources", "\(package)/Tests", "Tests",
    ] {
      guard try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeDirectory
      else {
        throw Problem("Expected a real directory at \(path).")
      }
    }
    guard try fm.attributesOfItem(atPath: projectFile)[.type] as? FileAttributeType == .typeRegular,
      let object = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: projectFile)), options: .json5Allowed)
        as? Object
    else { throw Problem("Expected a regular Xcode JSON project at \(projectFile).") }

    var expected = individual
    for path in individual.keys.sorted() {
      guard try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeRegular
      else {
        throw Problem("Expected a regular Swift source at \(path).")
      }
    }
    for name in try fm.contentsOfDirectory(atPath: "Tests") where name.hasSuffix(".swift") {
      if individual["Tests/" + name] == nil {
        throw Problem(
          "Unclassified Tests/\(name). Use a test bundle folder or declare its consumers.")
      }
    }
    for (folder, targets) in folders {
      let files = try sources(folder)
      guard !files.isEmpty else { throw Problem("No Swift sources in \(folder).") }
      for file in files { expected[file] = targets }
    }
    var project = Project(files: expected)
    try project.inspect(object)
    var clt: Membership = [:]
    for (path, members) in expected {
      let production = members.filter { $0 == app || $0 == server }
      if !production.isEmpty { clt[path] = production }
    }
    for module in ["DiffsideCore", "DiffsideReview"] {
      let files = try sources("\(package)/Sources/\(module)")
      guard !files.isEmpty else { throw Problem("No Swift sources in \(module).") }
      for path in files { clt[path] = [module] }
    }
    let fields = inventory.fields
    guard !fields.isEmpty, fields.count.isMultiple(of: 2), inventory.last == 0 else {
      throw Problem("Missing or incomplete CLT source inventory.")
    }
    var selected: Membership = [:]
    for i in stride(from: 0, to: fields.count, by: 2) {
      selected[fields[i + 1], default: []].append(fields[i])
    }
    xcodeFiles = project.files.values.filter { !$0.isEmpty }.count
    cltFiles = clt.count
    issues =
      project.issues + differences("Xcode", project.files, project.compiled)
      + differences("CLT", clt, selected)
  }
}
