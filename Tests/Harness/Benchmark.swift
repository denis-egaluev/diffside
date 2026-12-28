import DiffsideCore
import AppKit

// Measure the model update and the start of the first matching AppKit draw separately.
@MainActor
func runBenchmark() async {
  let m = Review.shared
  m.showingWelcome = false
  func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
  func stats(_ samples: [Double]) -> String {
    let v = samples.sorted()
    return String(
      format: "p50 %.2f ms, p95 %.2f ms, max %.2f ms", v[(v.count - 1) / 2],
      v[Int(Double(v.count - 1) * 0.95)], v.last!)
  }
  func wait(_ condition: () -> Bool) async throws {
    let deadline = now() + 12000
    while !condition() {
      if now() > deadline {
        throw Problem(
          "Timeout: \(m.selection as Any) rev \(m.revision) draw \(m.navigator.canvas?.drawnRevision ?? -1)"
        )
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }
  do {
    try await wait { m.revision > 0 && m.navigator.canvas?.drawnRevision == m.revision }
    let list = m.visible.filter { index in
      let file = m.files[index]
      return !file.binary && (1...30_000).contains(file.added + file.removed)
    }
    guard let repo = m.repo, let diff = m.diff, list.count >= 3 else {
      throw Problem("Need at least three text files")
    }
    let sample = Array(list.prefix(16))
    var git = [Double]()
    var parse = [Double]()
    for index in sample {
      let times = try await Task.detached {
        let start = ProcessInfo.processInfo.systemUptime
        let text = try repo.preview(diff.files[index], in: diff, context: 3, ignore: false)
        let middle = ProcessInfo.processInfo.systemUptime
        let patch = Patch(text.patch, split: false)
        if patch.rows.isEmpty { throw Problem("Expected text") }
        return ((middle - start) * 1000, (ProcessInfo.processInfo.systemUptime - middle) * 1000)
      }.value
      git.append(times.0)
      parse.append(times.1)
    }
    print("Repository.preview", stats(git), "Patch", stats(parse))
    for (name, order) in [
      ("forward", Array(sample.dropFirst())), ("back", Array(sample.dropLast().reversed())),
      ("jump", Array(list.reversed().prefix(12))),
    ] {
      var models = [Double]()
      var draws = [Double]()
      var blank = 0
      for i in order where m.selection != i {
        try await Task.sleep(for: .milliseconds(32))
        let previous = m.revision
        let start = now()
        m.select(i)
        if m.preview == nil { blank += 1 }
        try await wait { m.revision > previous }
        let model = now()
        try await wait { m.navigator.canvas?.drawnRevision == m.revision }
        let drawn = now()
        guard m.selection == i else { throw Problem("Unexpected file") }
        models.append(model - start)
        draws.append(drawn - start)
      }
      print(name, models.count, "model", stats(models), "draw", stats(draws), "blank", blank)
    }
    exit(0)
  } catch {
    print("Benchmark error", error.localizedDescription)
    exit(1)
  }
}
