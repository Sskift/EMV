import AVFoundation
import AppKit
import VoiceCore

/// Standalone diagnostics. No mic or global hotkeys. Desktop trials are
/// restricted to dedicated fixtures or a self-created TextEdit document.
@MainActor final class Probe: NSObject {
  let button = NSButton(title: "增加", target: nil, action: nil)
  var hits = 0
  var observed: Double = 0
  let targets = [
    Target(1, "增加", "AXButton", CGRect(x: 20, y: 20, width: 84, height: 34)),
    Target(2, "减少", "AXButton", CGRect(x: 120, y: 20, width: 84, height: 34)),
    Target(3, "重置", "AXButton", CGRect(x: 220, y: 20, width: 84, height: 34)),
  ]
  @objc func hit() {
    hits += 1
    observed = Latency.now()
  }
  override init() {
    super.init()
    button.target = self
    button.action = #selector(hit)
  }
  static func run(_ args: [String]) async throws {
    let test = Probe()
    if let arg = args.first, let mode = WorkflowTrial.Mode(rawValue: arg) {
      try await WorkflowTrial(mode).run(Array(args.dropFirst()))
      return
    }
    switch args.first {
    case "--calculator-inspect":
      guard args.count == 1, AXIsProcessTrusted(),
        UserDefaults.standard.bool(forKey: "desktopEnabled"),
        let app = NSWorkspace.shared.frontmostApplication, TestUtility.calculator.matches(app)
      else { throw Problem("请先启用桌面控制，并将系统计算器放到前台。") }
      let context = Scene.front(app)
      let data = try await Task.detached { try Desktop.keypadReadout(context) }.value
      guard app == NSWorkspace.shared.frontmostApplication, TestUtility.calculator.matches(app)
      else { throw Problem("计算器已不在前台。") }
      print(try SpeechWire.encode(data))
    case "--named-editor-check", "--named-editor-cold":
      guard args.count == 1 else { throw Problem("此验证不接受额外参数。") }
      try await WorkflowTrial.namedEditor(prewarm: args.first == "--named-editor-check")
    case "--configure-planner":
      let data = FileHandle.standardInput.readDataToEndOfFile()
      guard let input = try JSONSerialization.jsonObject(with: data) as? [String: String],
        let base = input["base"], let model = input["model"], let key = input["key"]
      else { throw Problem("invalid input") }
      _ = try PlannerConfig(base: base, model: model, key: key)
      try Vault.put(key, for: Vault.modelAccount(base))
      UserDefaults.standard.set(base, forKey: "base")
      UserDefaults.standard.set(model, forKey: "model")
      UserDefaults.standard.synchronize()
      guard try Vault.get(Vault.modelAccount(base)) == key else {
        throw Problem("Keychain readback failed")
      }
      print("Planner configured. Keychain readback OK.")
    case "--screen-status":
      print("windowText=\(WindowText.permitted)")
    case "--doctor":
      let asr = (try? Vault.get(Vault.asr)) ?? ""
      print(
        "speech=\(!asr.isEmpty) planner=\((try? config()) != nil) accessibility=\(AXIsProcessTrusted()) microphone=\(AVCaptureDevice.authorizationStatus(for:.audio) == .authorized) micStatus=\(AVCaptureDevice.authorizationStatus(for:.audio).rawValue)"
      )
    case "--fixture-child":
      let child = Fixture()
      child.run()
      try await Task.sleep(for: .seconds(20))
      withExtendedLifetime(child) {}
    case "--native-check": try await Fixture.test()
    case "--buttons-child": try await ButtonLab.run()
    case "--task-window": try await ButtonLab.run(interactive: true)
    case "--native-dry": try await NativeReplay.dry()
    case "--native-replay", "--native-replay-live":
      let key = try Vault.get(Vault.asr)
      guard !key.isEmpty else { throw Problem("没有豆包语音 Key") }
      let paths = Array(args.dropFirst())
      try await NativeReplay.run(
        paths: paths, key: key, planner: try? config(), live: args.first == "--native-replay-live")
    case "--bench": try test.local()
    case "--plan":
      let config = try config()
      for text in args.dropFirst() {
        let start = Latency.now()
        let result = try await Network.plan(
          config, text: text, app: "EMV 练习区", targets: test.targets)
        print(
          "action=\(result.action?.title(test.targets) ?? "end") more=\(result.more) plan_ms=\(Int(Latency.now()-start))"
        )
      }
    case "--replay", "--replay-live":
      let speech = try Vault.get(Vault.asr)
      guard !speech.isEmpty else { throw Problem("没有豆包语音 Key") }
      let planner = try? config()
      var total = 0
      for filename in args.dropFirst() {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: filename))
        total += bytes.count
        guard bytes.count >= 3200, bytes.count <= 32000 * 20, bytes.count % 2 == 0,
          total <= 32000 * 150
        else { throw Problem("请使用 16 kHz、单声道、PCM16 裸音频文件，单条不超过 20 秒") }
        let trace = Trace()
        try await trace.run(
          bytes, speech: speech, planner: planner, live: args.first == "--replay-live", bench: test)
        fflush(stdout)
      }
    default:
      throw Problem(
        "Use --doctor, --bench, --plan <text>, --replay <pcm16 files>, --replay-live <pcm16 files> or --menu-only. Native tests: --native-check, --native-dry, --native-replay, --native-replay-live."
      )
    }
  }
  private static func config() throws -> PlannerConfig {
    guard let base = UserDefaults.standard.string(forKey: "base"),
      let model = UserDefaults.standard.string(forKey: "model")
    else { throw Problem("尚未配置推理服务") }
    return try PlannerConfig(base: base, model: model, key: Vault.get(Vault.modelAccount(base)))
  }
  private func local() throws {
    var times = [Double]()
    let controls = (1...100).map { Target($0, $0 == 88 ? "增加" : "按钮\($0)", "AXButton", .zero) }
    for _ in 0..<1000 {
      let start = Latency.now()
      guard try Router.route("点击增加。", in: controls) == .click(88),
        button.sendAction(button.action, to: self)
      else { throw Problem("control failed") }
      times.append(observed - start)
    }
    guard hits == 1000 else { throw Problem("missing action") }
    print(
      String(
        format: "AppKit sendAction, 100 controls, n=%d cold=%.4f p50=%.4f p95=%.4f ms", hits,
        times[0], Latency.percentile(times, 0.5), Latency.percentile(times, 0.95)))
  }
  @MainActor final class Trace {
    var start = 0.0
    var tail = 0.0
    var handshake: Double?
    var first: Double?
    var partial: String?
    var matching: Double?
    var final: Double?
    var text = ""
    var count = 0
    var actionWork: Task<Void, Error>?
    var method = "local"
    var planned: Double?
    var elapsed: Double?
    var action: Action?
    func event(_ e: SpeechEvent, planner: PlannerConfig?, bench: Probe) {
      let t = Latency.now()
      switch e {
      case .ready: handshake = t - start
      case .partial(let s):
        count += 1
        if first == nil { first = t - start }
        if partial != Router.token(s) {
          partial = Router.token(s)
          matching = t
        }
      case .final(let s):
        guard final == nil else { return }
        text = s
        final = t
        if partial != Router.token(s) { matching = nil }
        actionWork = Task {
          if let a = try Router.route(s, in: bench.targets) {
            action = a
          } else if let planner, !s.isEmpty {
            method = "deepseek"
            let begin = Latency.now()
            let step = try await Network.plan(
              planner, text: s, app: "EMV 练习区", targets: bench.targets)
            planned = Latency.now() - begin
            action = step.action
          }
          if case .click(let n) = action, let target = bench.targets.first(where: { $0.id == n }) {
            bench.button.title = target.name
            let before = bench.hits
            guard bench.button.sendAction(bench.button.action, to: bench), bench.hits == before + 1
            else { throw Problem("AppKit action failed") }
          }
          elapsed = Latency.now() - t
        }
      default: break
      }
    }
    func run(_ d: Data, speech: String, planner: PlannerConfig?, live: Bool, bench: Probe)
      async throws
    {
      start = Latency.now()
      tail = start + Double(d.count) / 32
      let source = ReplayPCM(d, live: live)
      let stream = source.stream
      defer { source.cancel() }
      try await Network.transcribe(
        key: speech, audio: stream, silence: live ? SpeechWire.fastSilence : nil
      ) { e in
        await self.event(e, planner: planner, bench: bench)
      }
      do { try await actionWork?.value } catch {
        method = "rejected"
        elapsed = Latency.now() - (final ?? Latency.now())
      }
      guard let final, let elapsed else { throw Problem("未返回定稿") }
      var result: [String: Any] = [
        "audio_ms": Int(d.count / 32), "asr_ms": Int(final - tail),
        "mode": live ? "vad" : "release", "partials": count, "text": text, "method": method,
        "action": action?.title(bench.targets) ?? "none",
        "dispatch_ms": Int(final - tail + elapsed), "post_final_ms": elapsed,
      ]
      if let handshake { result["ready_ms"] = Int(handshake) }
      if let first { result["first_ms"] = Int(first) }
      if let matching { result["last_correct_partial_ms"] = Int(matching - tail) }
      if let planned { result["plan_ms"] = Int(planned) }
      print(try SpeechWire.encode(result))
    }
  }
}

/// Playback uses the same real-time packet schedule for both benchmarks.
struct ReplayPCM {
  let stream: PCMStream
  private let continuation: PCMStream.Continuation
  private let sender: Task<Void, Error>
  init(_ d: Data, live: Bool) {
    let (stream, yield) = PCMStream.makeStream()
    var audio = d
    if live { audio.append(Data(count: 32000)) }
    let sample = audio
    self.stream = stream
    self.continuation = yield
    sender = Task { @MainActor in
      let clock = ContinuousClock()
      let begin = clock.now
      for i in stride(from: 0, to: sample.count, by: SpeechWire.packetBytes) {
        let end = min(i + SpeechWire.packetBytes, sample.count)
        try await Task.sleep(
          until: begin.advanced(by: .microseconds(Int(Double(end) * 1000 / 32))), clock: clock)
        yield.yield(sample[i..<end])
      }
      yield.finish()
    }

  }
  func cancel() {
    sender.cancel()
    continuation.finish()
  }
}
