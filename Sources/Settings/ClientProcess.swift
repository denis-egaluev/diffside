import Foundation

// A client can fill either pipe before it exits. Drain both against one deadline,
// including when a grandchild inherits a descriptor. Never log client output.
enum ClientProcess {
  static func run(
    _ job: Process, capture: Bool, timeout: Duration = .seconds(8), limit: Int = 16_000_000
  ) throws -> (Bool, Data) {
    let pipes = capture ? [Pipe(), Pipe()] : []
    if capture {
      job.standardOutput = pipes[0]
      job.standardError = pipes[1]
    } else {
      job.standardOutput = FileHandle.nullDevice
      job.standardError = FileHandle.nullDevice
    }
    let done = DispatchSemaphore(value: 0)
    job.terminationHandler = { _ in done.signal() }
    let deadline = ContinuousClock.now + timeout
    try Task.checkCancellation()
    do { try job.run() } catch { throw IntegrationIssue.command }
    defer {
      if job.isRunning {
        job.terminate()
        if done.wait(timeout: .now() + .milliseconds(200)) == .timedOut && job.isRunning {
          kill(job.processIdentifier, SIGKILL)
        }
      }
      for pipe in pipes { try? pipe.fileHandleForReading.close() }
    }

    var streams = pipes.map {
      pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    }
    var output = [Data(), Data()]
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while ContinuousClock.now < deadline {
      try Task.checkCancellation()
      if !streams.contains(where: { $0.fd >= 0 }) {
        if done.wait(timeout: .now() + .milliseconds(50)) == .success {
          let ok = job.terminationStatus == 0
          return (ok, output[ok ? 0 : 1])
        }
        continue
      }
      let ready = poll(&streams, nfds_t(pipes.count), 50)
      if ready < 0 {
        if errno == EINTR { continue }
        throw IntegrationIssue.command
      }
      for i in streams.indices where streams[i].revents != 0 {
        let count = read(streams[i].fd, &buffer, buffer.count)
        if count < 0 {
          if errno == EINTR { continue }
          throw IntegrationIssue.command
        }
        if count == 0 {
          streams[i].fd = -1
          continue
        }
        guard count <= limit - output[i].count else { throw IntegrationIssue.outputLimit }
        output[i].append(contentsOf: buffer.prefix(count))
      }
    }
    throw IntegrationIssue.timeout
  }
}
