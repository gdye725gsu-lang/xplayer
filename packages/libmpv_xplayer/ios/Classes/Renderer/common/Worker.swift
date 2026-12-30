// https://stackoverflow.com/questions/49043257/how-to-ensure-to-run-some-code-on-same-background-thread/49075382#49075382
class Worker {
  public typealias Job = () -> Void

  private enum Action {
    case run(Job)
    case cleanupAndExit(Job?)
    case idle
  }

  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSRecursiveLock()
  private var thread: Thread!
  private var queue = [Job]()
  private var cleanupJob: Job?
  private var canceled: Bool = false

  init() {
    thread = Thread { [weak self] in
      self?.loop()
    }
    thread.start()
  }

  public func cancel() {
    let shouldSignal = locked { () -> Bool in
      if canceled { return false }
      canceled = true
      queue.removeAll()
      return true
    }
    if shouldSignal {
      semaphore.signal()
    }
    thread.cancel()
  }

  /// Drops queued jobs, executes `cleanup` on the worker's dedicated thread
  /// after any currently running job finishes, and terminates the worker thread.
  public func shutdown(cleanup: @escaping Job) {
    let alreadyCanceled = locked { () -> Bool in
      if canceled { return true }
      canceled = true
      queue.removeAll()
      cleanupJob = cleanup
      return false
    }
    if alreadyCanceled {
      cleanup()
      return
    }
    semaphore.signal()
    thread.cancel()
  }

  public func enqueue(_ job: @escaping Job) {
    let accepted = locked { () -> Bool in
      if canceled { return false }
      queue.append(job)
      return true
    }
    if accepted {
      semaphore.signal()
    }
  }

  private func loop() {
    while true {
      semaphore.wait()

      switch nextAction() {
      case .run(let job):
        job()
      case .cleanupAndExit(let cleanup):
        cleanup?()
        return
      case .idle:
        continue
      }
    }
  }

  private func nextAction() -> Action {
    return locked {
      if canceled {
        let cleanup = cleanupJob
        cleanupJob = nil
        queue.removeAll()
        return .cleanupAndExit(cleanup)
      }
      if queue.isEmpty {
        return .idle
      }
      return .run(queue.removeFirst())
    }
  }

  private func locked<T>(do block: () -> T) -> T {
    lock.lock()
    defer {
      lock.unlock()
    }

    return block()
  }
}
