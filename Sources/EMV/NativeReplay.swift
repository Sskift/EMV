import AppKit
import VoiceCore

/// A visible target in a different process. The counter changes only in this
/// process, and its callback sends an acknowledgement over an anonymous pipe.
@MainActor final class ButtonLab: NSObject {
  static let names = ["增加", "减少", "重置"]
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 456, height: 164),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  private let count = NSTextField(labelWithString: "0")
  private var value = 0
  private var serial = 0
  static func run() async throws {
    let lab = ButtonLab()
    lab.show()
    try await Task.sleep(for: .seconds(100))
    withExtendedLifetime(lab) {}
  }
  func show() {
    window.isReleasedWhenClosed = false
    window.title = "EMV · 合成语音回放"
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(srgbRed: 0.05, green: 0.1, blue: 0.12, alpha: 1)
    let note = NSTextField(labelWithString: "独立进程  ·  未使用麦克风")
    note.frame = NSRect(x: 20, y: 105, width: 308, height: 28)
    note.font = .systemFont(ofSize: 16, weight: .semibold)
    note.textColor = .systemMint
    count.frame = NSRect(x: 330, y: 99, width: 104, height: 40)
    count.font = .monospacedDigitSystemFont(ofSize: 27, weight: .bold)
    count.alignment = .right
    window.contentView?.addSubview(note)
    window.contentView?.addSubview(count)
    for (i, name) in Self.names.enumerated() {
      let b = NSButton(title: name, target: self, action: #selector(hit))
      b.tag = i
      b.bezelStyle = .rounded
      b.controlSize = .large
      b.frame = NSRect(x: 15 + 143 * i, y: 32, width: 140, height: 48)
      window.contentView?.addSubview(b)
    }
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc private func hit(_ b: NSButton) {
    let received = Latency.now()
    serial += 1
    value = b.tag == 0 ? value + 1 : b.tag == 1 ? max(0, value - 1) : 0
    count.stringValue = String(value)
    print(serial, b.title, received)
    fflush(stdout)
  }
}

/// One-step experiment. This is deliberately NOT a CLI for operating arbitrary
/// applications. There is no PID, label, URL or other desktop input argument.
/// All discovery and dispatch are pinned to the child spawned by this instance.
@MainActor final class NativeReplay {
  private let child = Process()
  private let pipe = Pipe()
  private let overlay = Overlay()
  private var serial = 0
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
      var scene = Desktop.scan(pinned)
      guard let w = pinned.window, let latest = scene.window, CFEqual(w, latest)
      else { throw Problem("测试窗口已更换") }
      scene.targets = scene.targets.filter { $0.role == "AXButton" && names.contains($0.name) }
      guard scene.targets.count == names.count, Set(scene.targets.map(\.name)) == names else {
        throw Problem("未找到全部三个专用测试按钮")
      }
      return scene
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
    guard fields.count == 3, Int(fields[0]) == serial + 1, fields[1] == name,
      let time = Double(fields[2])
    else { throw Problem("回执与请求不符") }
    serial += 1
    return time
  }

  private final class Clock {
    var draw: Double?
    var final: Double?
    var ready: Double?
    var partial: Double?
    var text = ""
    var dispatch: Task<Void, Error>?
    var record: [String: Any] = [:]
  }
  private func send(text: String, scene: Scene, planner: PlannerConfig?, clock: Clock) async throws
  {
    _ = try checkedBase()
    let action: Action?
    if let direct = try Router.route(text, in: scene.targets) {
      action = direct
      clock.record["method"] = "local"
    } else if let planner, !text.isEmpty, !Desktop.privateName(text) {
      // Only the three public fixture labels are eligible as context.
      try await Task.detached { try scene.checked() }.value
      _ = try checkedBase()
      let t = Latency.now()
      let step = try await Network.plan(
        planner, text: text, app: "EMV 计数器练习区", targets: scene.targets)
      clock.record["plan_ms"] = Latency.now() - t
      clock.record["method"] = "deepseek"
      action = step.action
    } else {
      throw Problem("未获得可执行的测试指令")
    }
    guard case .click(let id) = action, let t = scene.targets.first(where: { $0.id == id }),
      ButtonLab.names.contains(t.name), t.role == "AXButton", scene.pid == child.processIdentifier
    else { throw Problem("只接受专用子窗口的三个按钮") }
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
  }
  /// Local verification on the same path, with no Keychain or network access.
  static func dry(onResult: ((String, Double, Double, Double) -> Void)? = nil) async throws {
    let host = NativeReplay()
    defer { host.close() }
    try await host.launch()
    try await Task.sleep(for: .milliseconds(350))
    for name in ButtonLab.names {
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
    let start = Latency.now()
    let duration = Double(data.count) / 32
    let tail = start + duration
    let scan = try observe()
    let audio = ReplayPCM(data, live: live)
    defer {
      audio.cancel()
      scan.cancel()
      c.dispatch?.cancel()
    }
    try await Network.transcribe(key: key, audio: audio.stream, silence: live ? 320 : nil) {
      [weak self] event in
      await self?.event(event, c, scan: scan, planner: planner)
    }
    try await c.dispatch?.value
    guard let final = c.final, let f = c.record["final_to_send_ms"] as? Double,
      let total = c.record["send_to_receive_ms"] as? Double
    else { throw Problem("未收到完整转写与按钮回执") }
    let sent = final + f
    c.record["text"] = c.text
    c.record["mode"] = live ? "vad" : "release"
    c.record["audio_ms"] = duration
    c.record["asr_ms"] = final - tail
    c.record["tail_to_send_ms"] = sent - tail
    c.record["tail_to_receive_ms"] = sent - tail + total
    c.record["start_to_send_ms"] = sent - start
    if let t = c.ready { c.record["ready_ms"] = t - start }
    if let t = c.partial { c.record["first_partial_ms"] = t - start }
    if c.draw == nil { try await Task.sleep(for: .milliseconds(100)) }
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
      if let q = Router.query(s), let name = ButtonLab.names.first(where: { $0 == q.label }) {
        Task {
          guard let scene = try? await scan.value, c.final == nil,
            let t = scene.targets.first(where: { $0.name == name })
          else { return }
          overlay.move(to: t.center, draft: true)
        }
      }
    case .final(let text):
      guard c.final == nil else { return }
      c.final = now
      c.text = text
      c.dispatch = Task {
        let scene = try await scan.value
        try await send(text: text, scene: scene, planner: planner, clock: c)
      }
    default: break
    }
  }
}
