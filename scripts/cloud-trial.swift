import AppKit
import CryptoKit
import VoiceCore

// Dedicated synthetic-audio benchmark. This executable is separate from the
// installed application. It does not link EMV's key store or AX executor.
// All clocks below share system uptime. Neither the planner nor the surface
// receives the test case ID, audio file name, expected label or scene name.
struct TrialInput: Decodable {
  var audio: Data
  var sha: String
  var labels: [Label]
  var detail: Bool
  var strategy: String
  var views: Bool
  var mock: [String]?
}

struct TrialPlan: Decodable {
  var base: String?
  var key: String?
  var limit: Int
  var maxBytes: Int
  var tests: [TrialInput]
}

@MainActor final class Allowance {
  var used = 0
  let limit: Int
  let config: PlannerConfig?
  init(_ plan: TrialPlan, live: Bool, speechOnly: Bool) throws {
    guard
      speechOnly
        ? (plan.limit == 0 && plan.key == nil && plan.base == nil) : (1...100).contains(plan.limit),
      (1...9_600_000).contains(plan.maxBytes),
      (1...160).contains(plan.tests.count)
    else { throw Problem("invalid limits") }
    limit = plan.limit
    if live && !speechOnly {
      guard let base = plan.base, let key = plan.key, let url = URL(string: base),
        url.scheme == "https", url.port == nil,
        url.host?.hasSuffix(".cn-beijing.maas.aliyuncs.com") == true,
        url.path == "/compatible-mode/v1"
      else { throw Problem("invalid provider") }
      config = try PlannerConfig(base: base, model: "deepseek-v4.1-flash-1214", key: key)
    } else {
      config = nil
    }
    var total = 0
    for test in plan.tests {
      guard (3200...320000).contains(test.audio.count), test.audio.count.isMultiple(of: 2),
        test.sha == SHA256.hash(data: test.audio).map({ String(format: "%02x", $0) }).joined(),
        (2...28).contains(test.labels.count),
        test.labels.allSatisfy({
          !$0.name.isEmpty && $0.name.count <= 32 && $0.name != details.name
            && ["AXButton", "AXTab", "AXRadioButton", "AXTextField"].contains($0.role)
        }),
        OverlapMode(rawValue: test.strategy) != nil,
        !speechOnly || (test.strategy == "serial" && !test.views && !test.detail),
        live == (test.mock == nil)
      else { throw Problem("bad fixture") }
      total += test.audio.count + 5120  // includes both release packets
    }
    guard total <= plan.maxBytes else { throw Problem("over audio limit") }
  }
  func run(_ proposal: Proposal, in targets: [Target]) async throws -> PlanTimes {
    try Task.checkCancellation()
    guard used < limit else { throw Problem("over request limit") }
    used += 1
    if let config {
      return try await Network.timedPlan(
        config, proposal: proposal, app: "EMV 控件练习", targets: targets, allowRetry: false)
    }
    // No fake model decisions in smoke tests.
    let now = Latency.now()
    return PlanTimes(Step(nil), start: now, first: nil, end: now)
  }
}

struct Partial: Codable {
  var ms: Double
  var text: String
  var drafts: Int
}
struct Timing: Encodable {
  var sha: String
  var last: Double
  var ready: Double?
  var end: Double?
  var drift: Double?
  var final: Double?
  var partials = [Partial]()
  var text = ""
  var source = ""
  var calls = 0
  var launches = 0
  var skipped = 0
  var status = "no_final"
  var modelStart: Double?
  var modelFirst: Double?
  var modelEnd: Double?
  var action: String?
  var send: Double?
  var received: Double?
  var second: Double?
  var done: Double?
}

@MainActor final class Playback {
  let test: TrialInput
  let quota: Allowance
  let surface: Child
  let work: Overlap
  let scene: [Target]
  var origin = 0.0
  var report: Timing
  init(_ test: TrialInput, _ quota: Allowance, _ surface: Child) throws {
    self.test = test
    self.quota = quota
    self.surface = surface
    let track = test.audio
    var detector = VoiceTail()
    track.withUnsafeBytes {
      detector.observe($0.bindMemory(to: Int16.self), blockEnd: Double(track.count) / 32)
    }
    guard let voiced = detector.end, let mode = OverlapMode(rawValue: test.strategy),
      try surface.call(Input(labels: test.labels, detail: test.detail)).status == "ready"
    else { throw Problem("bad fixture") }
    self.scene = controls(test.labels)
    self.work = Overlap(mode, policy: test.views ? .selective : .classic)
    self.report = Timing(sha: test.sha, last: voiced)
  }
  var operation: Overlap.Operation {
    { [quota, scene] p in try await quota.run(p, in: scene) }
  }
  func partial(_ raw: String) {
    let at = Latency.now() - origin
    do {
      if try Router.preview(raw, in: scene) != nil {
        work.discard()
      } else {
        let text = (work.mode == .predict ? NavigationPair.leading(raw) : nil) ?? raw
        if Spoken.eligible(text) {
          work.offer(text, targets: scene, predicted: nil, operation: operation)
        } else {
          work.discard()
        }
      }
    } catch { work.discard() }
    report.partials.append(Partial(ms: at, text: raw, drafts: work.launches))
  }
  func final(_ text: String) async {
    guard report.final == nil else { return }
    report.final = Latency.now() - origin
    report.text = text
    if quota.limit == 0 {
      // Deliver the transcript as soon as the production ASR confirms it.
      // The local selector can work during socket shutdown. No model URL,
      // model credential or application actuator exists on this path.
      report.status = "asr_only"
      let event = try? SpeechWire.encode([
        "event": "transcript", "origin": origin, "at": report.final!, "text": text,
      ])
      print(event ?? "{}")
      fflush(stdout)
      return
    }
    defer { work.cancel() }
    do {
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
      let local = try Bench.decide(text, scene: scene, legacy: !test.views, child: surface)
      if local.status != "fallback" {
        report.source = local.status
        record(local)
        return
      }
      // This harness exercises a single selection and a restricted read-only
      // pair. Never run the general automation loop or a system action.
      guard try Router.route(text, in: scene) == nil else {
        report.status = "unsupported"
        return
      }
      let pair = NavigationPair.parse(text)
      let query = pair?.first ?? text
      guard !Router.requiresApproval(text), Router.safeText(text) else {
        report.status = "reject"
        return
      }
      let v = try await work.resolve(query, sameContext: true, operation: operation)
      report.source = work.source.rawValue
      report.modelStart = v.start - origin
      report.modelFirst = v.first.map { $0 - origin }
      report.modelEnd = v.end - origin
      guard !v.step.more, case .click(let id) = v.step.action, scene.indices.contains(id - 1),
        scene[id - 1].id == id, Bench.isAllowed(scene[id - 1])
      else {
        report.status = "abstain"
        return
      }
      try TargetCheck.verify(v.step, text: query, targets: scene)
      if let pair { try pair.validateFirst(v.step, in: scene) }
      record(
        try Bench.perform(
          id: id, initial: Output(status: "planner", review: true), scene: scene, pair: pair,
          child: surface))
    } catch { report.status = error is Problem ? "reject" : "planner_error" }
  }
  func record(_ value: Output) {
    report.status = value.status
    report.action = value.action.map { $0 + (value.next.map { ">" + $0 } ?? "") }
    report.send = value.first.map { $0 - origin }
    report.received = value.received.map { $0 - origin }
    report.second = value.second.map { $0 - origin }
    report.done = value.completed.map { $0 - origin }
  }
  func event(_ e: SpeechEvent) async {
    switch e {
    case .ready: report.ready = Latency.now() - origin
    case .partial(let s): if report.final == nil { partial(s) }
    case .final(let s): await final(s)
    default: break
    }
  }
  func run(speechKey: String?) async -> Timing {
    let first = quota.used
    Network.warmPlanner(quota.config)
    let audio = test.audio
    if let speechKey {
      let (stream, pipe) = AsyncThrowingStream<Data, Error>.makeStream()
      let clock = ContinuousClock()
      let start = clock.now
      origin = Latency.now()
      let sender = Task.detached(priority: .userInitiated) { () throws -> (Double, Double) in
        var drift = 0.0
        defer { pipe.finish() }
        for i in stride(from: 0, to: audio.count, by: SpeechWire.packetBytes) {
          let end = min(audio.count, i + SpeechWire.packetBytes)
          let when = start.advanced(by: .microseconds(end * 1000 / 32))
          try await Task.sleep(until: when, tolerance: .milliseconds(1), clock: clock)
          let late = when.duration(to: clock.now).components
          drift = max(drift, Double(late.seconds) * 1000 + Double(late.attoseconds) / 1e15)
          pipe.yield(audio.subdata(in: i..<end))
        }
        return (Latency.now(), drift)
      }
      defer {
        sender.cancel()
        pipe.finish()
      }
      do {
        try await Network.transcribe(key: speechKey, audio: stream, silence: nil) { [weak self] e in
          await self?.event(e)
        }
        let (end, worst) = try await sender.value
        report.end = end - origin
        report.drift = worst
      } catch {
        if report.final == nil {
          report.status = "asr_error"
        } else {
          report.status += "_close_error"
        }
      }
    } else if let texts = test.mock, let last = texts.last {
      origin = Latency.now()
      for p in texts.dropLast() {
        partial(p)
        await Task.yield()
      }
      await final(last)
    }
    work.cancel()
    report.calls = quota.used - first
    report.launches = work.launches
    report.skipped = work.skippedViews
    return report
  }
}

@main @MainActor final class CloudTrial: NSObject, NSApplicationDelegate {
  var plan: TrialPlan!
  var allowance: Allowance!
  var panel: NSWindow?
  var field: NSSecureTextField?
  var started = false
  static func main() throws {
    if CommandLine.arguments.dropFirst().first == "--surface" {
      try Bench.main()
      return
    }
    guard CommandLine.arguments.count == 2,
      ["--cloud", "--smoke", "--asr-only", "--asr-smoke"].contains(CommandLine.arguments[1]),
      let line = readLine()
    else { exit(2) }
    let live = ["--cloud", "--asr-only"].contains(CommandLine.arguments[1])
    let speechOnly = CommandLine.arguments[1].hasPrefix("--asr-")
    let app = CloudTrial()
    do {
      app.plan = try JSONDecoder().decode(TrialPlan.self, from: Data(line.utf8))
      app.allowance = try Allowance(app.plan, live: live, speechOnly: speechOnly)
    } catch { exit(3) }
    NSApplication.shared.delegate = app
    NSApp.setActivationPolicy(live ? .accessory : .prohibited)
    withExtendedLifetime(app) { NSApp.run() }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !started }
  func applicationDidFinishLaunching(_ notification: Notification) {
    guard allowance.config != nil || CommandLine.arguments[1] == "--asr-only" else {
      start(nil)
      return
    }
    let box = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 142), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    let input = NSSecureTextField(frame: NSRect(x: 16, y: 66, width: 388, height: 26))
    input.placeholderString = "现有豆包语音 Key · 只在本次进程内使用"
    let button = NSButton(title: "开始合成语音测试", target: self, action: #selector(submit))
    button.frame = NSRect(x: 14, y: 17, width: 185, height: 32)
    let message = NSTextField(labelWithString: "仅限合成样本和隔离按钮，不访问麦克风或钥匙串")
    message.frame = NSRect(x: 16, y: 104, width: 385, height: 24)
    for view in [input, button, message] { box.contentView!.addSubview(view) }
    self.panel = box
    field = input
    box.title = "EMV 语音对照"
    box.center()
    box.makeKeyAndOrderFront(nil)
  }
  @objc func submit() {
    guard !started, let pass = field?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
      (12...512).contains(pass.utf8.count), !pass.contains(where: { $0.isWhitespace })
    else { return }
    field?.stringValue = ""
    panel?.orderOut(nil)
    start(pass)
  }
  func start(_ key: String?) {
    guard !started else { return }
    started = true
    Task { @MainActor in
      do {
        let child = try Child()
        do {
          if allowance.limit == 0 {
            print("{\"event\":\"ready\"}")
            fflush(stdout)
          }
          for test in plan.tests {
            if allowance.limit == 0 {
              while true {
                guard let input = readLine() else {
                  child.close()
                  exit(0)
                }
                if input == "go" { break }
                try emit(Output(status: "pong"))
              }
            }
            let runner = try Playback(test, allowance, child)
            if allowance.limit == 0 {
              print("{\"event\":\"playing\"}")
              fflush(stdout)
            }
            let result = await runner.run(speechKey: key)
            var bytes = try JSONEncoder().encode(result)
            bytes.append(10)
            FileHandle.standardOutput.write(bytes)
            if result.status == "asr_error" { break }
          }
        } catch {
          child.close()
          exit(5)
        }
        child.close()
        exit(0)
      } catch { exit(4) }
    }
  }
}
