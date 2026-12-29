// Exercise the framework from the ZIP without starting Diffside or installing anything.
import AppKit
import Sparkle

@MainActor
final class Probe: NSObject, SPUUpdaterDelegate {
  func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
    guard appcast.signingValidationStatus == .succeeded else { exit(1) }
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    print("available \(item.versionString)")
    exit(0)
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
    print("current")
    exit(0)
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    let failure = error as NSError
    guard failure.domain == SUSparkleErrorDomain, failure.code == SUError.appcastParseError.rawValue
    else {
      FileHandle.standardError.write(Data("\(failure)\n".utf8))
      exit(1)
    }
    print("rejected")
    exit(0)
  }
}

@main
struct UpdateCheck {
  @MainActor
  static func main() throws {
    if CommandLine.arguments.count == 1 {
      // The script runs this path only from a throwaway app with its own preferences.
      precondition(Bundle.main.bundleIdentifier == "local.diffside.updatetests")
      let updates = AppUpdates.shared
      updates.start()
      precondition(updates.canCheck && !updates.automatic)
      updates.setAutomatic(true)
      precondition(updates.automatic)
      updates.setAutomatic(false)
      precondition(!updates.automatic)
      return
    }

    let host = Bundle(path: CommandLine.arguments[1])!
    let probe = Probe()
    let driver = SPUStandardUserDriver(hostBundle: host, delegate: nil)
    let updater = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: driver, delegate: probe)
    try updater.start()
    guard !updater.automaticallyChecksForUpdates, !updater.automaticallyDownloadsUpdates else { exit(1) }
    updater.checkForUpdateInformation()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 20))
    exit(1)
  }
}
