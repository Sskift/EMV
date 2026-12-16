import AppKit
import VoiceCore

/// One- and two-step experiments. This is deliberately NOT a CLI for operating arbitrary
/// applications. There is no PID, label, URL or other desktop input argument.
/// All discovery and dispatch are pinned to the child spawned by this instance.
@MainActor final class NativeReplay {
  private let child = Process()
  private let pipe = Pipe()
  private let overlay = Overlay()
  private var serial = 0
  private let twoStep = ProcessInfo.processInfo.environment["EMV_TEST_TWO_STEP"] == "1"
  private let diagnostics = ProcessInfo.processInfo.environment["EMV_TEST_DIAGNOSTICS"] == "1"
  private var applied: (time: Double, filter: String)?
  private let mode =
    OverlapMode(rawValue: ProcessInfo.processInfo.environment["EMV_TEST_STRATEGY"] ?? "") ?? .serial
  private let phrases = PhraseMemory()
  private var base: Scene?
  private func launch() async throws {
    guard AXIsProcessTrusted() else { throw Problem("EMV 未获得辅助功能权限") }
    guard let binary = Bundle.main.executableURL else { throw Problem("无法定位测试程序") }
    child.executableURL = binary
    child.arguments = ["--buttons-child"]
    child.standardOutput = pipe
    try child.run()
    for _ in 0..<60 {
      try await Task.sleep(for: .milliseconds(50))
      guard child.isRunning, let front = NSWorkspace.shared.frontmostApplication,
        front.processIdentifier == child.processIdentifier
      else { continue }
      let pid = front.processIdentifier
      let window = await Task.detached { Desktop.window(of: pid) }.value
      if let window {
        var b = Scene.front(front)
        b.window = window
        b.app = "EMV 任务清单与计数器"
        base = b
        return
      }
    }
    throw Problem("测试子窗口尚未就绪")
  }
  private func close() {
    overlay.clear()
    if child.isRunning { child.terminate() }
  }
  private func checkedBase() throws -> Scene {
    guard child.isRunning, let base, base.pid == child.processIdentifier,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == child.processIdentifier
    else { throw Problem("已离开专用测试窗口，回放停止") }
    return base
  }
  private func observe() throws -> Task<Scene, Error> {
    let pinned = try checkedBase()
    let names = Set(ButtonLab.names)
    return Task.detached(priority: .userInitiated) {
      let t = Latency.now()
      for n in 0...2 {
        try Task.checkCancellation()
        var scene = Desktop.scan(pinned)
        guard let w = pinned.window, let latest = scene.window, CFEqual(w, latest)
        else { throw Problem("测试窗口已更换") }
        scene.targets = scene.targets.filter { $0.role == "AXButton" && names.contains($0.name) }
        if scene.targets.count == names.count, Set(scene.targets.map(\.name)) == names {
          scene.cost = Latency.now() - t
          return scene
        }
        if n < 2 { try await Task.sleep(for: .milliseconds(36)) }
      }
      throw Problem("未找到全部专用测试按钮")
    }
  }
  private func receipt(_ name: String) async throws -> Double {
    let fd = pipe.fileHandleForReading.fileDescriptor
    let text = try await Task.detached { () throws -> String in
      var token = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      guard poll(&token, 1, 1000) > 0 else { throw Problem("测试按钮回执超时") }
      var bytes = [UInt8](repeating: 0, count: 256)
      let n = Darwin.read(fd, &bytes, 256)
      guard n > 0 else { throw Problem("子进程没有回执") }
      return String(decoding: bytes.prefix(n), as: UTF8.self)
    }.value
    let fields = text.split(whereSeparator: { $0.isWhitespace })
    let detail = name == ButtonLab.detailTitle
    guard fields.count == (detail ? 5 : 3), Int(fields[0]) == serial + 1, fields[1] == name,
      let time = Double(fields[2])
    else { throw Problem("回执与请求不符") }
    if detail {
      guard let end = Double(fields[3]), end >= time,
        ButtonLab.filterNames.contains(String(fields[4]))
      else { throw Problem("详情状态回执无效") }
      applied = (end, String(fields[4]))
    }
    serial += 1
    return time
  }

  private final class Clock {
    var plan: PlanningTurn?
    var fence: CorrectionFence?
    var ticket: CorrectionFence.Ticket?
    var lastPartial: String?
    var draw: Double?
    var final: Double?
    var ready: Double?
    var partial: Double?
    var text = ""
    var dispatch: Task<Void, Error>?
    var record: [String: Any] = [:]
  }
  private func followup(
    _ pair: NavigationPair, first: Target, scene: Scene, sent: Double, clock: Clock
  ) async throws {
    applied = nil
    let (next, action) = try await Followup.prepare(pair, after: scene)
    guard case .click(let id) = action, let target = next.targets.first(where: { $0.id == id }),
      target.name == ButtonLab.detailTitle, target.role == "AXButton",
      next.pid == child.processIdentifier
    else { throw Problem("第二步只能查看测试清单详情") }
    _ = try checkedBase()
    if let fence = clock.fence, fence.state(clock.ticket) != .ready { throw Problem("语音已改变，停止第二步") }
    let delivery = try await Desktop.dispatch(action, next, point: target.center) {
      overlay.trail(at: first.center)
      overlay.move(to: target.center, click: true)
    }
    guard let second = delivery.sent, delivery.route == "AXPress", second >= sent else {
      throw Problem("未观察到详情按钮动作")
    }
    let received = try await receipt(target.name)
    guard received >= second, let applied, applied.filter == first.name else {
      throw Problem("详情与实际筛选不符")
    }
    clock.record["second_action"] = "点击 " + target.name
    clock.record["first_to_second_ms"] = second - sent
    clock.record["second_ack_ms"] = received - second
    clock.record["rescan_ms"] = next.cost
    clock.record["first_to_applied_ms"] = applied.time - sent
    clock.record["verified_filter"] = applied.filter
  }
  private func send(
    text: String, scene: Scene, planner: PlannerConfig?, clock: Clock, dry: Bool = false
  ) async throws {
    _ = try checkedBase()
    let action: Action?
    var selected: Step?
    let pair = twoStep ? NavigationPair.parse(text) : nil
    let request = pair?.first ?? text
    if twoStep && (pair?.label != Router.token(ButtonLab.detailTitle) || pair?.click != true) {
      guard diagnostics else { throw Problem("未识别到完整的双步测试指令") }
      clock.plan?.discard()
      clock.record["method"] = "local"
      clock.record["drafts"] = clock.plan?.work.launches ?? 0
      clock.record["route"] = "rejected"
      clock.record["action"] = "未识别双步"
      return
    }
    if dry && pair != nil {
      action = try Router.route("点击今天", in: scene.targets)
      clock.record["method"] = "dry"
    } else if let direct = try Router.route(text, in: scene.targets) {
      clock.plan?.discard()
      action = direct
      clock.record["method"] = "local"
    } else if let view = try ViewIntent.resolve(request, in: scene.targets) {
      clock.plan?.discard()
      action = view
      clock.record["method"] = "local"
      clock.record["source"] = "view"
    } else if let planner, !text.isEmpty, !Desktop.privateName(text) {
      // Only public fixture labels are eligible as context.
      try await Task.detached { try scene.checked() }.value
      _ = try checkedBase()
      let plan = clock.plan ?? PlanningTurn(.serial, memory: phrases, allowRetry: false)
      let t = Latency.now()
      let result: PlanTimes
      do { result = try await plan.resolve(request, in: scene, planner: planner) } catch let e
        as Problem
        where diagnostics
        && (e.errorDescription == "模型未找到确定的操作" || e.errorDescription == TargetCheck.conflict)
      {
        _ = try checkedBase()
        clock.record["route"] = "rejected"
        clock.record["method"] = "deepseek"
        clock.record["source"] = plan.work.source.rawValue
        clock.record["drafts"] = plan.work.launches
        clock.record["action"] = e.errorDescription == TargetCheck.conflict ? "筛选项冲突" : "未找到唯一目标"
        clock.record["plan_wait_ms"] = Latency.now() - t
        return
      }
      clock.record["plan_wait_ms"] = Latency.now() - t
      if let first = result.first { clock.record["model_first_ms"] = first - result.start }
      clock.record["plan_ms"] = result.end - result.start
      clock.record["model_start_from_final_ms"] = result.start - (clock.final ?? t)
      clock.record["model_end_from_final_ms"] = result.end - (clock.final ?? t)
      clock.record["source"] = plan.work.source.rawValue
      clock.record["recovered"] = plan.work.recovered
      clock.record["method"] = "deepseek"
      selected = result.step
      action = result.step.action
    } else {
      throw Problem("未获得可执行的测试指令")
    }
    clock.record["drafts"] = clock.plan?.work.launches ?? 0
    if action == .stop {
      let fd = pipe.fileHandleForReading.fileDescriptor
      let quiet = await Task.detached {
        var token = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&token, 1, 220) == 0
      }.value
      guard quiet else { throw Problem("停止指令收到意外回执") }
      clock.record["route"] = "veto"
      clock.record["action"] = "停止"
      return
    }
    guard case .click(let id) = action, let t = scene.targets.first(where: { $0.id == id }),
      ButtonLab.names.contains(t.name), t.role == "AXButton", scene.pid == child.processIdentifier
    else {
      guard diagnostics else { throw Problem("只接受专用子窗口的固定按钮") }
      clock.record["route"] = "rejected"
      clock.record["action"] = "未执行"
      return
    }
    if let pair {
      try pair.validateFirst(selected ?? Step(.click(id)), in: scene.targets)
      guard ButtonLab.filterNames.contains(t.name) else { throw Problem("首步只能筛选测试任务") }
    }
    if let fence = clock.fence {
      let waiting = Latency.now()
      let ok = try await fence.permits(clock.ticket)
      clock.record["correction_wait_ms"] = Latency.now() - waiting
      if !ok {
        clock.record["route"] = "veto"
        clock.record["action"] = "停止"
        return
      }
    }
    _ = try checkedBase()
    let delivery = try await Desktop.dispatch(.click(id), scene, point: t.center) {
      overlay.move(to: t.center, click: true) { clock.draw = Latency.now() }
    }
    guard let sent = delivery.sent, delivery.route == "AXPress" else {
      throw Problem("未观察到 AXPress")
    }
    let received = try await receipt(t.name)
    guard received >= sent, let end = clock.final else { throw Problem("时间戳不一致") }
    clock.record["action"] = "点击 " + t.name
    clock.record["scan_ms"] = scene.cost
    clock.record["final_to_send_ms"] = sent - end
    clock.record["send_to_receive_ms"] = received - sent
    clock.record["route"] = delivery.route
    if let pair { try await followup(pair, first: t, scene: scene, sent: sent, clock: clock) }
    if let selected { clock.plan?.completed(request, in: scene, step: selected) }
  }
  /// Local verification on the same path, with no Keychain or network access.
  static func dry(onResult: ((String, Double, Double, Double) -> Void)? = nil) async throws {
    let host = NativeReplay()
    defer { host.close() }
    try await host.launch()
    try await Task.sleep(for: .milliseconds(350))
    if host.twoStep {
      let scene = try await host.observe().value
      let c = Clock()
      c.final = Latency.now()
      try await host.send(
        text: "先列出今天的任务，然后点击查看详情", scene: scene, planner: nil, clock: c, dry: true)
      print(try SpeechWire.encode(c.record))
      return
    }
    for name in ButtonLab.counterNames {
      let scene = try await host.observe().value
      let c = Clock()
      c.final = Latency.now()
      try await host.send(text: "点击" + name, scene: scene, planner: nil, clock: c)
      try await Task.sleep(for: .milliseconds(600))
      guard let drew = c.draw, let final = c.final else { throw Problem("未捕获指针首绘") }
      c.record["final_to_draw_ms"] = drew - final
      if let onResult, let sent = c.record["final_to_send_ms"] as? Double,
        let ack = c.record["send_to_receive_ms"] as? Double
      {
        onResult(name, drew - final, sent, ack)
      } else {
        print(try SpeechWire.encode(c.record))
      }
    }
  }
  static func run(paths: [String], key: String, planner: PlannerConfig?, live: Bool) async throws {
    guard (1...20).contains(paths.count) else { throw Problem("请指定 1–20 段合成 PCM") }
    var samples = [Data]()
    var total = 0
    for path in paths {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      total += data.count + (live ? 32000 : 7680)
      guard (3200...320000).contains(data.count), data.count % 2 == 0, total <= 32000 * 60
      else { throw Problem("请使用单段不超过 10 秒，合计包含静音不超过 60 秒的 PCM") }
      samples.append(data)
    }
    let host = NativeReplay()
    defer { host.close() }
    try await host.launch()
    for sample in samples { try await host.turn(sample, key: key, planner: planner, live: live) }
  }
  private func turn(_ data: Data, key: String, planner: PlannerConfig?, live: Bool) async throws {
    let c = Clock()
    c.plan = PlanningTurn(mode, memory: phrases, allowRetry: false)
    let duration = Double(data.count) / 32
    var acoustic = VoiceTail()
    data.withUnsafeBytes { acoustic.observe($0.bindMemory(to: Int16.self), blockEnd: duration) }
    let scan = try observe()
    let start = Latency.now()
    Network.warmPlanner(planner)
    let tail = start + duration
    let audio = ReplayPCM(data, live: live)
    defer {
      audio.cancel()
      scan.cancel()
      c.dispatch?.cancel()
      c.plan?.cancel()
    }
    let requested =
      Int(ProcessInfo.processInfo.environment["EMV_TEST_VAD_MS"] ?? "") ?? SpeechWire.fastSilence
    let silence = SpeechWire.silenceChoices.contains(requested) ? requested : SpeechWire.fastSilence
    c.record["silence_ms"] = live ? silence : 0
    c.fence = live ? CorrectionFence() : nil
    try await Network.transcribe(
      key: key, audio: audio.stream, silence: live ? silence : nil, fence: c.fence
    ) {
      [weak self] event in
      await self?.event(event, c, scan: scan, planner: planner)
    }
    try await c.dispatch?.value
    guard let final = c.final else { throw Problem("未收到完整转写") }
    c.record["text"] = c.text
    c.record["mode"] = live ? "vad" : "release"
    c.record["strategy"] = mode.rawValue
    c.record["audio_ms"] = duration
    c.record["asr_ms"] = final - tail
    if let offset = c.record["model_start_from_final_ms"] as? Double {
      c.record["model_start_from_tail_ms"] = final - tail + offset
    }
    if c.record["route"] as? String == "AXPress" {
      guard let f = c.record["final_to_send_ms"] as? Double,
        let total = c.record["send_to_receive_ms"] as? Double
      else { throw Problem("未收到完整转写与按钮回执") }
      let sent = final + f
      c.record["tail_to_send_ms"] = sent - tail
      c.record["tail_to_receive_ms"] = sent - tail + total
      c.record["start_to_send_ms"] = sent - start
      if let voiceEnd = acoustic.end { c.record["voiced_to_send_ms"] = sent - start - voiceEnd }
      if let applied = c.record["first_to_applied_ms"] as? Double {
        c.record["tail_to_applied_ms"] = sent - tail + applied
        c.record["start_to_applied_ms"] = sent - start + applied
        if let voiceEnd = acoustic.end {
          c.record["voiced_to_applied_ms"] = sent - start - voiceEnd + applied
        }
      }
    }
    if let t = c.ready { c.record["ready_ms"] = t - start }
    if let t = c.partial { c.record["first_partial_ms"] = t - start }
    if c.draw == nil, c.record["route"] as? String == "AXPress" {
      try await Task.sleep(for: .milliseconds(100))
    }
    if let t = c.draw { c.record["tail_to_draw_ms"] = t - tail }
    print(try SpeechWire.encode(c.record))
    fflush(stdout)
  }
  private func event(
    _ e: SpeechEvent, _ c: Clock, scan: Task<Scene, Error>, planner: PlannerConfig?
  ) {
    let now = Latency.now()
    switch e {
    case .ready: c.ready = now
    case .partial(let s):
      if c.partial == nil { c.partial = now }
      overlay.say("合成回放", s, hold: true)
      c.lastPartial = s
      Task {
        guard let scene = try? await scan.value, c.final == nil, c.lastPartial == s,
          (try? checkedBase()) != nil
        else { return }
        do {
          if let direct = try Router.preview(s, in: scene.targets) {
            c.plan?.discard()
            if let t = scene.targets.first(where: { $0.id == direct.id }) {
              overlay.move(to: t.center, draft: true)
            }
          } else if let planner {
            c.plan?.offer(s, in: scene, planner: planner)
          }
        } catch {
          c.plan?.discard()
          overlay.clearDraft()
        }
      }
    case .final(let text):
      guard c.final == nil else { return }
      c.final = now
      c.ticket = c.fence?.ticket()
      overlay.clearDraft()
      c.text = text
      c.dispatch = Task {
        let scene = try await scan.value
        try await send(text: text, scene: scene, planner: planner, clock: c)
      }
    default: break
    }
  }
}
