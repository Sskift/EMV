import AppKit
import VoiceCore

/// A bounded integration check. The only supported OS inputs are Select All,
/// document start and document end in the disposable TextEdit document that
/// this process created. App-switch verification can only activate three
/// named Apple utilities, never send events to them or read their contents.
/// No PID, shortcut, window name or text argument.
@MainActor final class WorkflowTrial {
  enum Mode: String {
    case classify = "--classify-replay"
    case answer = "--answer-replay"
    case editor = "--editor-replay"
    case liveEditor = "--editor-replay-live"
    case apps = "--apps-replay"
    case liveApps = "--apps-replay-live"
    var edits: Bool { self == .editor || self == .liveEditor }
    var switches: Bool { self == .apps || self == .liveApps }
    var live: Bool { self == .liveEditor || self == .liveApps }
  }
  private let controller = Control()
  private var editor: EditorDocument?
  private let mode: Mode
  private var final: Double?
  private var firstPartial: Double?
  private var text: String?
  private var began = 0.0
  private var tail = 0.0
  private var expected: Shortcut?
  private var utility: TestUtility?
  private var previous: NSRunningApplication?
  private var finished: Double?
  private var before: CFRange?
  private var outcome = "no-final"
  private var fence: CorrectionFence?

  init(_ mode: Mode) { self.mode = mode }

  func run(_ paths: [String]) async throws {
    guard (1...48).contains(paths.count) else { throw Problem("请指定 1 至 48 段合成 PCM。") }
    if mode.switches {
      guard paths.count <= 12, controller.canDrive || controller.canOpenApps else {
        throw Problem("请在 EMV 内允许打开或切换应用，每批最多 12 条。")
      }
    }
    var total = 0
    let files = try paths.map { path -> Data in
      let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
      defer { try? input.close() }
      guard let data = try input.read(upToCount: 320001), data.count.isMultiple(of: 2),
        (3200...320000).contains(data.count)
      else { throw Problem("只支持不超过 10 秒的合成 PCM16。") }
      total += data.count + (mode.live ? 32000 : 5120)
      guard total <= 32000 * 120 else { throw Problem("测试音频总时长超过两分钟。") }
      return data
    }
    let key = try Vault.get(Vault.asr)
    guard !key.isEmpty else { throw Problem("尚未配置语音服务") }
    if mode == .answer {
      controller.loadConfigurationStatus()
      guard controller.allowAnswers && controller.hasLLM else { throw Problem("请先在应用中启用问答。") }
    }
    if mode.edits {
      guard AXIsProcessTrusted(), controller.canDrive else { throw Problem("请先在应用中启用桌面控制。") }
    }
    let desktop = mode.edits || mode.switches
    if mode != .classify { controller.prepareIdleReply() }
    if desktop { controller.observeDesktop() }
    defer { if desktop { controller.stopObservingDesktop() } }
    if mode.edits { editor = try await EditorDocument.open() }
    defer { controller.stop(silent: true) }
    for (index, audio) in files.enumerated() {
      try Task.checkCancellation()
      if let editor { before = try editor.range() }
      try await turn(audio, key: key, index: index)
    }
    // Leave the visibly named, unchanged test document open for inspection.
    // Never choose Close, Save or Discard on the user's behalf.
  }

  private func turn(_ audio: Data, key: String, index: Int) async throws {
    var detector = VoiceTail()
    let duration = Double(audio.count) / 32
    audio.withUnsafeBytes { detector.observe($0.bindMemory(to: Int16.self), blockEnd: duration) }
    guard let end = detector.end else { throw Problem("合成文件没有检测到语音。") }
    final = nil
    firstPartial = nil
    text = nil
    expected = nil
    finished = nil
    outcome = "no-final"
    utility = nil
    previous = mode.switches ? NSWorkspace.shared.frontmostApplication : nil
    fence = mode.live ? CorrectionFence() : nil
    if mode != .classify {
      controller.prepareWorkflow(editor: editor != nil, fence: fence, answering: mode == .answer)
    }
    began = Latency.now()
    tail = began + end
    let playback = ReplayPCM(audio, live: fence != nil)
    defer { playback.cancel() }
    try await Network.transcribe(
      key: key, audio: playback.stream,
      silence: fence == nil ? nil : SpeechWire.fastSilence, fence: fence
    ) { [weak self] event in await self?.accept(event) }
    var measuredSelection: CFRange?
    if outcome == "started" {
      await controller.waitForWorkflow()
      if let editor, let expected {
        for _ in 0..<48 {
          let after = try editor.range()
          measuredSelection = after
          if editor.accepts(after, for: expected) {
            finished = Latency.now()
            if let before, before.location == after.location && before.length == after.length {
              outcome = "unchanged"
            } else {
              outcome = "verified"
            }
            break
          }
          try await Task.sleep(for: .milliseconds(8))
        }
        if outcome == "started" { outcome = "not-observed" }
        if controller.metric.dispatched == nil || controller.problem { outcome = "not-sent" }
      } else if let utility {
        let active = NSWorkspace.shared.frontmostApplication
        if controller.problem || controller.metric.dispatched == nil {
          outcome = previous.map(utility.matches) == true ? "unchanged" : "not-sent"
        } else if let active, utility.matches(active), controller.replyPhase == .action {
          finished = Latency.now()
          outcome = previous == active ? "unchanged" : "verified"
        } else {
          outcome = "not-observed"
        }
      } else if mode == .answer {
        outcome = controller.replyPhase == .answer ? "answered" : "no-answer"
      }
    }
    var record: [String: Any] = [
      "index": index, "mode": mode.rawValue, "status": outcome,
      "duration_ms": duration, "voiced_ms": end, "transcript": text ?? "",
    ]
    // Only release numeric offsets in the document generated by this trial.
    // The independent scorer can check the original prompt even if the ASR
    // was valid but said the wrong direction. No file names or text content.
    if let editor, let before {
      record["document_length"] = editor.characterCount
      record["before_location"] = before.location
      record["before_length"] = before.length
      if let measuredSelection {
        record["after_location"] = measuredSelection.location
        record["after_length"] = measuredSelection.length
      }
    }
    if let text { record["route"] = String(describing: RequestRouter.classify(text)) }
    if let final { record["asr_ms"] = final - tail }
    if let firstPartial { record["first_partial_ms"] = firstPartial - began }
    if let utility { record["utility"] = utility.rawValue }
    if mode != .classify, expected != nil || utility != nil || outcome == "answered" {
      let m = controller.metric
      record["path"] = m.path
      if let final, let sent = m.dispatched {
        record["voiced_to_send_ms"] = m.origin + sent - tail
        record["start_to_send_ms"] = m.origin + sent - began
        record["final_to_send_ms"] = m.origin + sent - final
      }
      if let finished { record["voiced_to_observed_ms"] = finished - tail }
      if let value = m.plan { record["model_first_ms"] = value }
      if let value = m.fullPlan { record["model_total_ms"] = value }
      if let first = m.firstReply { record["voiced_to_reply_ms"] = first - tail }
      if mode == .answer { record["answer"] = controller.replyText }
    }
    print(try SpeechWire.encode(record))
    fflush(stdout)
  }

  private func accept(_ event: SpeechEvent) async {
    if case .partial = event, firstPartial == nil { firstPartial = Latency.now() }
    guard case .final(let recognized) = event, final == nil else { return }
    final = Latency.now()
    text = recognized
    outcome = "rejected"
    let intent = RequestRouter.classify(recognized)
    switch mode {
    case .classify:
      outcome = "classified"
      return
    case .answer:
      guard intent == .answer else { return }
    case .apps, .liveApps:
      guard let previous, previous == NSWorkspace.shared.frontmostApplication,
        let target = TestUtility(intent)
      else { return }
      utility = target
    case .editor, .liveEditor:
      guard let editor, case .desktop(let phrase, nil, nil) = intent,
        case .key(let shortcut) = try? Router.route(phrase),
        [.selectAll, .top, .bottom].contains(shortcut),
        (try? editor.range()) != nil
      else { return }
      expected = shortcut
    }
    if controller.submitWorkflow(recognized, acoustic: tail, pid: editor?.pid, utility: utility) {
      outcome = "started"
    }
  }
}

/// The diagnostic accepts neither arbitrary bundle IDs nor file paths.
enum TestUtility: String, CaseIterable {
  case calculator = "com.apple.calculator"
  case clock = "com.apple.clock"
  case dictionary = "com.apple.Dictionary"

  init?(_ intent: RequestIntent) {
    guard case .window(.activate, let name?, nil) = intent,
      let bundle = WindowOwner.aliases[WindowOwner.key(name)]
    else { return nil }
    self.init(rawValue: bundle)
  }

  var location: URL {
    let name: String
    switch self {
    case .calculator: name = "Calculator"
    case .clock: name = "Clock"
    case .dictionary: name = "Dictionary"
    }
    return URL(fileURLWithPath: "/System/Applications/\(name).app", isDirectory: true)
      .resolvingSymlinksInPath().standardizedFileURL
  }

  func matches(_ app: NSRunningApplication) -> Bool {
    app.bundleIdentifier == rawValue && !app.isTerminated
      && app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == location
  }

  func accepts(_ plan: WindowActions.Plan) -> Bool {
    plan.kind == .activate && plan.owner.bundle == rawValue
      && plan.owner.url?.resolvingSymlinksInPath().standardizedFileURL == location
      && (plan.owner.instance.map(matches) ?? (plan.pid == nil))
  }
}

@MainActor private final class EditorDocument {
  let pid: pid_t
  private let file: URL
  private let count: Int
  var characterCount: Int { count }
  private var pinned: AXUIElement?
  private init(pid: pid_t, file: URL, count: Int) {
    self.pid = pid
    self.file = file
    self.count = count
  }
  static func open() async throws -> EditorDocument {
    let bundle = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    guard Bundle(url: bundle)?.bundleIdentifier == "com.apple.TextEdit" else {
      throw Problem("找不到系统文本编辑。")
    }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "EMV-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    // Keep the disposable title distinguishable from a numeric credential.
    let code = UUID().uuidString.prefix(8)
    let file = temp.appendingPathComponent(
      "EMV-verification-\(code.prefix(4))X\(code.suffix(4)).txt")
    let contents = (1...96).map { "EMV keyboard verification / row \($0)" }.joined(separator: "\n")
    try Data(contents.utf8).write(to: file, options: .withoutOverwriting)
    let config = NSWorkspace.OpenConfiguration()
    config.addsToRecentItems = false
    config.activates = true
    let app = try await NSWorkspace.shared.open(
      [file], withApplicationAt: bundle, configuration: config)
    guard
      app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL
        == bundle.resolvingSymlinksInPath().standardizedFileURL
    else { throw Problem("无法确认系统文本编辑身份。") }
    let doc = EditorDocument(pid: app.processIdentifier, file: file, count: contents.utf16.count)
    for _ in 0..<70 {
      if (try? doc.range()) != nil { return doc }
      try await Task.sleep(for: .milliseconds(50))
    }
    _ = try doc.range()
    return doc
  }

  private func read(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success ? result : nil
  }

  func range() throws -> CFRange {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      let window = Desktop.window(of: pid), pinned.map({ CFEqual($0, window) }) != false
    else {
      throw Problem("已离开临时文档，停止验证。")
    }
    guard let document = read(window, "AXDocument") as? String, let url = URL(string: document),
      url.isFileURL,
      url.resolvingSymlinksInPath().standardizedFileURL
        == file.resolvingSymlinksInPath().standardizedFileURL
    else {
      throw Problem("无法核实临时文档的路径，停止验证。")
    }
    pinned = window
    let root = AXUIElementCreateApplication(pid)
    guard let focused = read(root, "AXFocusedUIElement"),
      CFGetTypeID(focused) == AXUIElementGetTypeID(),
      let editor = focused as! AXUIElement?, read(editor, "AXRole") as? String == "AXTextArea",
      let raw = read(editor, "AXSelectedTextRange"), CFGetTypeID(raw) == AXValueGetTypeID(),
      read(editor, "AXNumberOfCharacters") as? Int == count
    else {
      throw Problem("临时文档的编辑焦点或长度已变化，停止验证。")
    }
    var selection = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &selection) else {
      throw Problem("无法读取选择范围。")
    }
    return selection
  }
  func accepts(_ value: CFRange, for key: Shortcut) -> Bool {
    switch key {
    case .selectAll: return value.location == 0 && value.length == count
    case .bottom: return value.location == count && value.length == 0
    case .top: return value.location == 0 && value.length == 0
    default: return false
    }
  }
}

// A fixed, local diagnostic. It accepts no input files, app names, transcripts
// or commands. Only a newly created document can be the destination.
@MainActor struct EditorProof {
  private let document: EditorDocument
  let key: Shortcut
  let phrase: String
  let title: String

  fileprivate init(document: EditorDocument, key: Shortcut, phrase: String, title: String) {
    self.document = document
    self.key = key
    self.phrase = phrase
    self.title = title
  }

  func validate(pid: pid_t, window: AXUIElement?) throws {
    guard let window else { throw Problem("无法核实本轮临时窗口。") }
    try document.validate(pid: pid, window: window)
  }
  func confirm(_ action: Action, scene: Scene) throws {
    guard action == .key(key), [.selectAll, .top, .bottom].contains(key) else {
      throw Problem("临时文档测试只允许选择与定位。")
    }
    try validate(pid: scene.pid, window: scene.window)
    _ = try document.range()
  }
}

extension EditorDocument {
  fileprivate func validate(pid current: pid_t, window: AXUIElement) throws {
    guard pid == current, let pinned, CFEqual(pinned, window),
      let path = read(window, "AXDocument") as? String, let currentURL = URL(string: path),
      currentURL.isFileURL,
      currentURL.resolvingSymlinksInPath().standardizedFileURL
        == file.resolvingSymlinksInPath().standardizedFileURL
    else { throw Problem("目标与本轮临时文档不符，停止验证。") }
  }

  fileprivate func test(
    _ control: Control, startingFrom utility: NSRunningApplication, prewarmMS: Double?
  ) async throws
  {
    let id = file.deletingPathExtension().lastPathComponent
    let goals: [(Shortcut, String)] = [(.selectAll, "全选"), (.bottom, "跳到文档末尾"), (.top, "跳到文档开头")]
    for i in 0..<6 {
      try Task.checkCancellation()
      guard control.canDrive, AXIsProcessTrusted(), !utility.isTerminated else {
        throw Problem("权限或测试应用已变化。")
      }
      let (key, phrase) = goals[i % 3]
      let before = try range()
      let start = try await WindowActions.prepare(.activate, app: "计算器", title: nil, frontPID: nil)
      guard TestUtility.calculator.accepts(start), start.owner.instance == utility,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { throw Problem("请在独立时段保持测试窗口处于前台。") }
      let activated = try await WindowActions.execute(
        start, confirmed: false, sourcePID: pid, allowAXActivation: control.canDrive)
      guard activated.success, NSWorkspace.shared.frontmostApplication == utility else {
        throw Problem("无法核实计算器已在前台。")
      }
      let warm = !i.isMultiple(of: 2)
      let proof = EditorProof(document: self, key: key, phrase: phrase, title: id)
      let lead = try await control.submitNamedTrial(proof, source: utility, early: warm)
      let m = control.metric
      var row: [String: Any] = [
        "index": i, "prepare": warm, "reused": m.usedWindowRead, "lead_ms": lead,
        "document_length": count, "before_location": before.location,
        "before_length": before.length, "milestones_ms": control.trialMilestones,
        "panel_enabled": control.showReplyPanel, "prewarmed": prewarmMS != nil,
        "panel_setup_ms": i == 0 ? prewarmMS ?? 0 : 0,
      ]
      if let reads = control.trialFocusReads {
        row["focus_reads"] = [
          "snapshots": reads.snapshots, "transient": reads.transient,
          "front": reads.frontTarget, "focus": reads.focusTarget, "both": reads.both,
          "main_only": reads.mainOnly, "missing": reads.missing,
        ]
      }
      var ok = false
      if let front = m.dispatched, let target = m.afterSwitch, m.switched, target >= front {
        row["final_to_switch_ms"] = front
        row["final_to_key_ms"] = target
        for _ in 0..<50 {
          // Retain the receipt even if AX stops returning a selection.
          // A receipt alone does not establish an effect.
          guard !control.problem, let after = try? range() else { break }
          row["after_location"] = after.location
          row["after_length"] = after.length
          if accepts(after, for: key),
            before.location != after.location || before.length != after.length
          {
            row["final_to_range_ms"] = Latency.now() - m.origin
            ok = true
            break
          }
          try await Task.sleep(for: .milliseconds(8))
        }
      }
      if !ok {
        row["stage"] = !m.switched ? "window" : m.afterSwitch == nil ? "key" : "range"
      }
      row["verified"] = ok
      print(try SpeechWire.encode(row))
      fflush(stdout)
      guard ok else { throw Problem("没有核实目标选区，测试停止。") }
    }
  }
}

extension WorkflowTrial {
  static func namedEditor(prewarm: Bool) async throws {
    let control = Control()
    guard AXIsProcessTrusted(), control.canDrive else { throw Problem("请先允许 EMV 控制桌面。") }
    // Probe.run bypasses AppDelegate. Keep the same workspace subscription
    // as the resident application across all six alternating commands.
    control.observeDesktop()
    defer { control.stopObservingDesktop() }
    let matching = NSRunningApplication.runningApplications(
      withBundleIdentifier: TestUtility.calculator.rawValue)
    guard matching.count == 1, let calc = matching.first, TestUtility.calculator.matches(calc)
    else {
      throw Problem("请先打开一份系统计算器。")
    }
    let setup = prewarm ? control.prepareIdleReply() : nil
    let doc = try await EditorDocument.open()
    defer { control.stop(silent: true) }
    try await doc.test(control, startingFrom: calc, prewarmMS: setup)
  }
}
