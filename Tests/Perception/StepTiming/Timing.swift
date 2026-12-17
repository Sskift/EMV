import Foundation

// This executable has exactly one fake application identity.
enum WindowOwner {
  static func canTarget(_ bundle: String?) -> Bool { bundle == Mock.bundle }
}

private typealias Instant = ContinuousClock.Instant
private func milliseconds(_ duration: Duration) -> Double {
  let c = duration.components
  return Double(c.seconds) * 1_000 + Double(c.attoseconds) / 1e15
}

private struct Scenario {
  let name: String
  let ready: Int?
  let events: [Int]
  var allowEarly = true
  var scan = 0
  var cancel: Int?
}

// Both arms reference the same monotonic readiness boundary. The observer
// has no way to make the target appear. A read snapshots state on entry.
@MainActor private final class Probe {
  let start: Instant
  let test: Scenario
  var reads = 0
  var last = 0
  var regular = 0
  var early = 0

  init(_ test: Scenario, from start: Instant) {
    self.start = start
    self.test = test
  }

  func inspect(_ final: Bool, earlyCount: Int = 0) async throws -> Instant? {
    try Task.checkCancellation()
    let now = ContinuousClock.now
    reads += 1
    precondition(last == 0 && reads <= 5)
    if earlyCount != early {
      precondition(earlyCount == 1 && early == 0 && !final && test.allowEarly)
      early += 1
    } else {
      // A wake cannot consume one of the four ordinary opportunities.
      let earliest = [18, 66, 166, 356][regular]
      precondition(now >= start.advanced(by: .milliseconds(earliest - 1)))
      regular += 1
      precondition(final == (regular == 4))
    }
    if final { last += 1 }
    if test.scan > 0 { try await Task.sleep(for: .milliseconds(test.scan)) }
    try Task.checkCancellation()
    guard let ready = test.ready, now >= start.advanced(by: .milliseconds(ready)) else {
      return nil
    }
    return now
  }

  // Old Controller.runSequence, 1dbdf158, with the same read-only probe.
  func polling() async throws -> Instant? {
    for delay in [18, 48, 100, 190] {
      try await Task.sleep(for: .milliseconds(delay))
      if let proof = try await inspect(delay == 190) { return proof }
    }
    return nil
  }

  func run(_ signal: StepChanges?, stamp: UInt64) async throws -> Double {
    do {
      let evidence: Instant?
      if let signal {
        evidence = try await signal.read(since: stamp, allowEarly: test.allowEarly) { final in
          try await self.inspect(final, earlyCount: signal.earlyReads)
        }
      } else {
        evidence = try await polling()
      }
      let elapsed = milliseconds(start.duration(to: .now))
      precondition(test.cancel == nil, "cancelled transition returned normally")
      if let ready = test.ready {
        guard let evidence else { fatalError("missed ready target") }
        precondition(evidence >= start.advanced(by: .milliseconds(ready)), "false positive")
      } else {
        precondition(evidence == nil && regular == 4 && last == 1, "unsafe or lost fallback")
      }
      return elapsed
    } catch is CancellationError {
      precondition(test.cancel != nil && last == 0)
      return milliseconds(start.duration(to: .now))
    }
  }
}

private struct Pair {
  let old: Double
  let new: Double
  let oldReads: Int
  let newReads: Int
  let early: Int
  var saved: Double { old - new }
}

@main @MainActor
private enum Timing {
  static let repeats = 20
  static let tests =
    [0, 5, 12, 24, 40, 55, 74, 100].map { Scenario(name: "aligned", ready: $0, events: [$0]) }
    + [
      Scenario(name: "late", ready: 24, events: [55]),
      Scenario(name: "after_done", ready: 5, events: [40]),
      Scenario(name: "missing", ready: 40, events: []),
      Scenario(name: "disabled", ready: 40, events: [40], allowEarly: false),
      Scenario(name: "noise", ready: 40, events: [0, 3, 7, 11, 40]),
      Scenario(name: "slow_read", ready: 40, events: [40], scan: 10),
      Scenario(name: "slow_noise", ready: 40, events: [13, 40], scan: 10),
      Scenario(name: "never", ready: nil, events: [0, 1, 3, 5, 7, 9, 40, 75, 100]),
      Scenario(name: "cancel_before", ready: nil, events: [], cancel: 0),
      Scenario(name: "cancel_wait", ready: nil, events: [], cancel: 7),
      Scenario(name: "cancel_noise", ready: nil, events: [0], cancel: 7),
    ]

  static func pair(_ test: Scenario, newFirst: Bool) async throws -> Pair {
    let signaller = StepChanges(pid: Mock.fakePID, window: AXUIElement(Mock.fakePID))
    defer { signaller.stop() }
    let limit = ContinuousClock.now.advanced(by: .seconds(2))
    while signaller.subscriptions == 0 && ContinuousClock.now < limit { await Task.yield() }
    guard signaller.subscriptions == 5, let observer = Mock.last, observer.attached else {
      fatalError("mock registration did not finish")
    }
    let stamp = signaller.revision
    let start = ContinuousClock.now
    let old = Probe(test, from: start)
    let new = Probe(test, from: start)
    if test.events.first == 0 { observer.emit(kAXValueChangedNotification) }
    func baseline() -> Task<Double, Error> { Task { try await old.run(nil, stamp: stamp) } }
    func production() -> Task<Double, Error> {
      Task { try await new.run(signaller, stamp: stamp) }
    }
    let a: Task<Double, Error>
    let b: Task<Double, Error>
    if newFirst {
      b = production()
      a = baseline()
    } else {
      a = baseline()
      b = production()
    }
    // All tasks share the main actor. Awaiting an event allows both arms
    // to run their own real timers. Late events cannot leak into another pair.
    for delay in test.events where delay > 0 {
      try await Task.sleep(until: start.advanced(by: .milliseconds(delay)), clock: .continuous)
      observer.emit(kAXLayoutChangedNotification)
    }
    if let cancel = test.cancel {
      if cancel > 0 {
        try await Task.sleep(until: start.advanced(by: .milliseconds(cancel)), clock: .continuous)
      }
      a.cancel()
      b.cancel()
    }
    let times = try await (a.value, b.value)
    precondition(signaller.revision == stamp + UInt64(test.events.count))
    precondition(new.early == signaller.earlyReads && new.early <= 1 && old.early == 0)
    if !test.allowEarly || test.events.isEmpty { precondition(new.early == 0) }
    if test.events.first == 0 { precondition(new.early == 1) }
    if test.cancel == 0 { precondition(old.reads + new.reads == 0) }
    return Pair(
      old: times.0, new: times.1, oldReads: old.reads, newReads: new.reads, early: new.early)
  }

  static func report(_ test: Scenario, _ rows: [Pair]) {
    func percentile(_ values: [Double], _ p: Int) -> String {
      let index = (values.count * p + 99) / 100 - 1
      return String(format: "%.3f", values.sorted()[index])
    }
    func value(_ n: Int?) -> String { n.map(String.init) ?? "-" }
    let old = rows.map(\.old)
    let new = rows.map(\.new)
    let saved = rows.map(\.saved)
    let faster = saved.filter { $0 > 0 }.count
    func total(_ path: KeyPath<Pair, Int>) -> String {
      String(rows.map { $0[keyPath: path] }.reduce(0, +))
    }
    let fields: [String] = [
      test.name, value(test.ready), String(test.scan), value(test.cancel),
      String(rows.count), percentile(old, 50), percentile(old, 95),
      percentile(new, 50), percentile(new, 95), percentile(saved, 5),
      percentile(saved, 50), percentile(saved, 95), String(faster),
      total(\.oldReads), total(\.newReads), total(\.early),
    ]
    print(fields.joined(separator: ","))
  }

  static func main() async throws {
    DispatchQueue.global().asyncAfter(deadline: .now() + 90) { fatalError("timing suite stalled") }
    var data = tests.map { _ in [Pair]() }
    for round in 0..<repeats {
      for i in tests.indices {
        data[i].append(try await pair(tests[i], newFirst: (i + round).isMultiple(of: 2)))
      }
    }
    let aligned = tests.indices.filter { tests[$0].name == "aligned" }.flatMap { data[$0] }
    // Check for a material directional result, not an exact wall-clock SLA.
    precondition(aligned.filter { $0.saved > 1 }.count >= aligned.count * 3 / 4)
    print(
      "case,ready_ms,scan_ms,cancel_ms,pairs,old_p50_ms,old_p95_ms,step_p50_ms,step_p95_ms,"
        + "saved_p05_ms,saved_p50_ms,saved_p95_ms,faster,old_reads,step_reads,early_reads")
    for i in tests.indices { report(tests[i], data[i]) }
    report(Scenario(name: "aligned_all", ready: nil, events: []), aligned)
  }
}
