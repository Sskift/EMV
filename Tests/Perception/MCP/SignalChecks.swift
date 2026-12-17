import Foundation

@main @MainActor
enum SignalChecks {
  final class WeakRef { weak var value: AXWindowSignal? }

  static func waitForRemoval(_ observer: AXObserver) async {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    while observer.attached && ProcessInfo.processInfo.systemUptime < deadline {
      await Task.yield()
    }
    precondition(!observer.attached)
  }

  static func main() async throws {
    var events: [String] = []
    let pid = Mock.fakePID
    let window = AXUIElement(pid)
    func create(_ id: pid_t = Mock.fakePID, _ win: AXUIElement? = nil) async -> AXWindowSignal? {
      await AXWindowSignal(pid: id, window: win ?? window) { incoming in
        precondition(Thread.isMainThread)
        events.append(incoming)
      }
    }
    func deny(_ value: AXWindowSignal?) { precondition(value == nil) }
    deny(await create(0))
    deny(await create(getpid()))
    deny(await create(pid + 1))
    deny(await create(pid, AXUIElement(pid + 1)))
    Mock.trusted = false
    deny(await create())
    Mock.trusted = true
    Mock.bundle = "com.apple.SecurityAgent"
    deny(await create())
    Mock.bundle = "local.example"
    Mock.policy = .accessory
    deny(await create())
    Mock.policy = .regular
    Mock.role = "AXTextField"
    deny(await create())
    Mock.role = "AXWindow"
    precondition(Mock.calls == 0)
    print("PASS unavailable, mismatched PID, protected app, wrong AX role, denied trust")
    Mock.creationFails = true
    deny(await create())
    Mock.creationFails = false
    Mock.reject = true
    deny(await create())
    Mock.reject = false
    Mock.allUnsupported = true
    deny(await create())
    Mock.allUnsupported = false
    Mock.replaceOnAdd = true
    deny(await create())
    Mock.replaceOnAdd = false
    Mock.invalid = true
    deny(await create())
    Mock.invalid = false
    let cancel = Task { @MainActor in await create() }
    cancel.cancel()
    deny(await cancel.value)
    print(
      "PASS failed, all unsupported, PID reused during registration, invalid source, cancellation")
    Mock.unsupported = [kAXLayoutChangedNotification]
    guard let partial = await create(), let first = Mock.last else { fatalError() }
    precondition(
      first.attached && partial.subscribed == Mock.attempted.count - 1
        && !partial.observesCoreChanges)
    first.emit(kAXLayoutChangedNotification)
    first.emit("unknown-private-value")
    precondition(events.isEmpty)
    first.emit(kAXValueChangedNotification)
    precondition(events == [kAXValueChangedNotification])
    Mock.generation += 1
    first.emit(kAXTitleChangedNotification)
    precondition(events.count == 1 && !first.attached && partial.subscribed == 0)
    print("PASS partial registration, accepted names only, PID reuse invalidates")
    Mock.unsupported = []
    let full = await create()!
    let observer = Mock.last!
    precondition(full.subscribedEvents == Mock.attempted && full.subscribedEvents.count == 25)
    precondition(
      [
        "AXSheetCreated", "AXFocusedWindowChanged", "AXValueChanged", "AXLayoutChanged",
        "AXUIElementDestroyed",
      ].allSatisfy(full.subscribedEvents.contains))
    precondition(
      full.observesCoreChanges && full.subscribed == Mock.attempted.count && observer.attached)
    observer.emit(kAXSheetCreatedNotification)
    precondition(events.last == kAXSheetCreatedNotification)
    full.stop()
    full.stop()
    precondition(!observer.attached && full.subscribed == 0 && !full.observesCoreChanges)
    observer.emit(kAXSheetCreatedNotification)
    first.emit(kAXValueChangedNotification)
    precondition(events.count == 2)
    print("PASS \(Mock.attempted.count) accepted, sheet and late delivery after stop")
    let survivor = await create()!
    let current = Mock.last!
    observer.emit(kAXValueChangedNotification)
    precondition(events.count == 2)
    for name in Mock.attempted.sorted() { current.emit(name) }
    precondition(Array(events.dropFirst(2)) == Mock.attempted.sorted())
    events.removeLast(Mock.attempted.count)
    survivor.stop()
    let denied = await create()!
    let revoked = Mock.last!
    Mock.trusted = false
    revoked.emit(kAXValueChangedNotification)
    precondition(!revoked.attached && denied.subscribed == 0 && events.count == 2)
    Mock.trusted = true
    let terminated = await create()!
    let exited = Mock.last!
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.didTerminateApplicationNotification, object: nil,
      userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication(processIdentifier: pid)!])
    await waitForRemoval(exited)
    precondition(!exited.attached && terminated.subscribed == 0)
    var orphan = await create()
    let ref = WeakRef()
    ref.value = orphan
    let released = Mock.last!
    orphan = nil
    released.emit(kAXTitleChangedNotification)
    await waitForRemoval(released)
    precondition(ref.value == nil && !released.attached && events.count == 2)
    print("PASS revocation, app exit, ARC disposal, isolated run-loop source")
    try await checkStepChanges()
  }

  static func checkStepChanges() async throws {
    let pid = Mock.fakePID
    let target = AXUIElement(pid)
    let changes = StepChanges(pid: pid, window: target)
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while changes.subscriptions == 0 && ContinuousClock.now < deadline { await Task.yield() }
    precondition(changes.subscriptions == 5)
    let source = Mock.last!
    let start = changes.revision
    source.emit(kAXFocusedUIElementChangedNotification)
    precondition(changes.revision == start)
    source.emit(kAXLayoutChangedNotification)
    var reads = 0
    let first: Int? = try await changes.read(since: start, allowEarly: true) { final in
      reads += 1
      precondition(!final)
      return 1
    }
    precondition(first == 1 && reads == 1 && changes.earlyReads == 1)

    let stamp = changes.revision
    source.emit(kAXValueChangedNotification)
    reads = 0
    let delayed: Int? = try await changes.read(since: stamp, allowEarly: true) { final in
      reads += 1
      // Chatter cannot consume another early read or displace a scheduled read.
      for _ in 0..<20 { source.emit(kAXValueChangedNotification) }
      return final ? reads : nil
    }
    precondition(delayed == 5 && changes.earlyReads == 2)
    let next = changes.revision
    source.emit(kAXCreatedNotification)
    let noHint: Int? = try await changes.read(since: next, allowEarly: false) { _ in 42 }
    precondition(noHint == 42 && changes.earlyReads == 2)
    let silence: Int? = try await changes.read(since: changes.revision, allowEarly: true) { _ in 1 }
    precondition(silence == 1 && changes.earlyReads == 2)

    let waitStamp = changes.revision
    let wake = Task { @MainActor in
      try await changes.read(since: waitStamp, allowEarly: true) { _ -> Int? in 7 }
    }
    await Task.yield()
    source.emit(kAXSelectedChildrenChangedNotification)
    let received = try await wake.value
    precondition(received == 7 && changes.earlyReads == 3)
    let cancel = Task { @MainActor in
      try await changes.read(since: changes.revision, allowEarly: true) { _ -> Int? in
        fatalError("cancelled wait cannot request an observation")
      }
    }
    cancel.cancel()
    do {
      _ = try await cancel.value
      fatalError("expected cancellation")
    } catch is CancellationError {}
    let stopStamp = changes.revision
    changes.stop()
    source.emit(kAXValueChangedNotification)
    precondition(!source.attached && changes.revision == stopStamp)
    let none = StepChanges(pid: pid, window: nil)
    let fallback: Int? = try await none.read(since: 0, allowEarly: true) { _ in 8 }
    precondition(fallback == 8 && none.earlyReads == 0)
    none.stop()
    print("PASS five step signals, noisy/late notifications, timer fallback and cancellation")
  }
}
