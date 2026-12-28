import DiffsideCore
import Foundation

// Keep reading requests and polling subscriptions while Launch Services starts
// the app. Only the server loop emits replies, including the final acknowledgement.
struct Presentation {
  let target: ReviewTarget
  let response: JSON

  func launch(id: Any, db: ReviewStore) throws -> PendingPresentation {
    let token = try db.enqueue(target)
    do {
      let task = try opener(token)
      try task.run()
      return PendingPresentation(
        id: id, token: token, task: task, response: response, deadline: .now + .seconds(6))
    } catch {
      _ = try? db.consume(token)
      throw error
    }
  }

  private func opener(_ token: String) throws -> Process {
    #if UI_TEST
      // The protocol test owns a disposable database and stands in for the app.
      if ProcessInfo.processInfo.environment["DIFFSIDE_TEST_QUEUE_ONLY"] == "1" {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        return task
      }
    #endif
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let bundle = executable.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    #if UI_TEST
      let identifier = "local.diffside.mac.tests"
    #else
      let identifier = "local.diffside.mac"
    #endif
    guard bundle.pathExtension == "app", Bundle(url: bundle)?.bundleIdentifier == identifier,
      executable == bundle.appendingPathComponent("Contents/MacOS/\(ReviewTarget.helperName)")
    else {
      throw Problem(String(localized: "Чтобы открыть окно, запустите сервер MCP из установленного приложения Diffside.app."))
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var options = ["-a", bundle.path]
    #if UI_TEST
      if let path = ProcessInfo.processInfo.environment["DIFFSIDE_TEST_DB"] {
        options += ["--env", "DIFFSIDE_TEST_DB=" + path]
      }
    #endif
    task.arguments = options + ["-u", "\(ReviewTarget.scheme)://show/\(token)"]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    return task
  }
}

struct PendingPresentation {
  let id: Any
  let token: String
  let task: Process
  let response: JSON
  let deadline: ContinuousClock.Instant

  func acknowledged(in db: ReviewStore) throws -> Bool {
    if !task.isRunning, task.terminationStatus == 0, try !db.pending(token) { return true }
    guard .now < deadline, task.isRunning || task.terminationStatus == 0 else {
      throw Problem(String(localized: "Diffside не подтвердил получение запроса. Проверьте версию приложения и перезапустите клиент."))
    }
    return false
  }

  func cancel(in db: ReviewStore) {
    if task.isRunning { task.terminate() }
    _ = try? db.consume(token)
  }
}
