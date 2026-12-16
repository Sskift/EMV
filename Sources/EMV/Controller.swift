import AVFoundation
import AppKit
import SwiftUI
import VoiceCore

struct Measurements {
  var asr: Double?
  var plan: Double?
  var fullPlan: Double?
  var overlap: ProposalSource?
  var draftCount = 0
  var pointer: Double?
  var dispatched: Double?
  var draw: Double?
  var path: String = "等待指令"
  var origin = Latency.now()
  var fromVAD = false
  var useAcousticTail = false
  var total: Double? { dispatched.map { $0 + (asr ?? 0) } }
}
@MainActor final class Control: ObservableObject {
  @Published var message = "在下方输入指令，或按住快捷键说话"
  @Published var listening = false
  @Published var live = false
  @Published var working = false
  @Published var meter: Float = 0
  @Published var canDrive = false
  @Published var quickNavigation = false
  @Published var hasASR = false
  @Published var hasLLM = false
  @Published var trusted = AXIsProcessTrusted()
  @Published var micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
  @Published var showSettings = false
  @Published var base = UserDefaults.standard.string(forKey: "base") ?? ""
  @Published var model = UserDefaults.standard.string(forKey: "model") ?? "deepseek-v4.1-flash-1214"
  @Published var shareLabels = UserDefaults.standard.bool(forKey: "shareLabels") {
    didSet {
      UserDefaults.standard.set(shareLabels, forKey: "shareLabels")
      if !shareLabels { quickNavigation = false }
      phrases.clear()
      cancelPlanning()
    }
  }
  @Published var silence =
    UserDefaults.standard.integer(forKey: "silence") > 0
    ? UserDefaults.standard.integer(forKey: "silence") : SpeechWire.fastSilence
  {
    didSet { UserDefaults.standard.set(silence, forKey: "silence") }
  }
  @Published var spec = UserDefaults.standard.object(forKey: "spec") as? Bool ?? true {
    didSet {
      UserDefaults.standard.set(spec, forKey: "spec")
      phrases.clear()
      cancelPlanning()
    }
  }
  @Published var transcript = ""
  @Published var metric = Measurements()
  @Published var dispatchHistory = DispatchHistory()
  @Published var labCount = 0
  @Published var labText = ""
  @Published var labButton = ""
  @Published var hotkeyOK = true
  @Published var problem = false
  lazy var commandBar = CommandBar(state: self)
  let overlay = Overlay()
  let mic = Microphone()
  var labButtons: [Int: NSButton] = [:]
  var mainWindow: NSWindow?
  var statusChanged: (() -> Void)?
  var busy: Bool { listening || working || speechTask != nil || awaiting != nil }
  private var speechKey = "", planner: PlannerConfig?
  private var session = UUID()
  private var utterance = UUID()
  private var command = UUID()
  private var speechTask: Task<Void, Never>?
  private var speechLimit: Task<Void, Never>?
  private var motionTask: Task<Void, Never>?
  private var observation: Task<Scene, Never>?
  private var pinned: Task<Scene, Never>?
  private let phrases = PhraseMemory()
  private var planning: PlanningTurn?
  private var rescan: Task<Void, Never>?
  private var refreshed: Scene?
  private var hypothesis: String?
  private var initial: Scene?
  private var practice: Process?
  func openTaskList() {
    stop(silent: true)
    if let child = practice, child.isRunning,
      let running = NSRunningApplication(processIdentifier: child.processIdentifier)
    {
      running.activate(options: .activateAllWindows)
      return
    }
    guard let binary = Bundle.main.executableURL else { return }
    let child = Process()
    child.executableURL = binary
    child.arguments = ["--task-window"]
    do {
      try child.run()
      practice = child
    } catch { fail(Problem("无法打开练习任务清单")) }
  }
  /// Only this process's own running, disposable child, never an app identified
  /// by title, icon, bundle name, URL alone or a PID entered by the user.
  private func isPracticeButton(_ target: Target?, in scene: Scene) -> Bool {
    guard let child = practice, child.isRunning, scene.pid == child.processIdentifier,
      let target, target.role == "AXButton"
    else { return false }
    return ButtonLab.names.contains(target.name) || target.name == ButtonLab.detailTitle
  }
  private var numbered: Scene?
  private var labelClock: Double = 0
  private var end: Double?
  private var acousticTail: Double?
  private var previousFinal: Double = 0
  private var liveFence: CorrectionFence?
  private var approvalPanel: NSPanel?
  private var awaiting: CheckedContinuation<Bool, Never>?
  private var approvalTimeout: Task<Void, Never>?
  private var invalidated = false

  var awaitingApproval: Bool { awaiting != nil }
  var isLab: Bool { initial?.pid == ProcessInfo.processInfo.processIdentifier }
  func refresh() {
    micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    trusted = AXIsProcessTrusted()
    if !trusted { canDrive = false }
  }
  func loadConfigurationStatus() {
    hasASR = Vault.configured(Vault.asr)
    hasLLM = !base.isEmpty && Vault.configured(Vault.modelAccount(base))
  }
  private func loadPlannerIfNeeded() {
    guard hasLLM, planner == nil else { return }
    do {
      planner = try PlannerConfig(
        base: base, model: model, key: Vault.get(Vault.modelAccount(base)))
    } catch {
      hasLLM = false
      fail(error)
    }
  }
  private func loadSpeechIfNeeded() {
    guard hasASR, speechKey.isEmpty else { return }
    do {
      speechKey = try Vault.get(Vault.asr)
      hasASR = !speechKey.isEmpty
    } catch {
      hasASR = false
      fail(error)
    }
  }
  func save(_ asr: String, _ llm: String) {
    phrases.clear()
    stop(silent: true)
    do {
      let url = base.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = model.trimmingCharacters(in: .whitespacesAndNewlines)
      if !asr.isEmpty {
        try Vault.put(asr, for: Vault.asr)
        speechKey = try Vault.get(Vault.asr)
        hasASR = !speechKey.isEmpty
      }
      if !llm.isEmpty || !url.isEmpty {
        _ = try PlannerConfig(base: url, model: name, key: llm.isEmpty ? "check" : llm)
        if !llm.isEmpty { try Vault.put(llm, for: Vault.modelAccount(url)) }
      }
      base = url
      model = name
      UserDefaults.standard.set(url, forKey: "base")
      UserDefaults.standard.set(name, forKey: "model")
      planner = nil
      loadConfigurationStatus()
      if !llm.isEmpty { loadPlannerIfNeeded() }
      if !url.isEmpty && !hasLLM { throw Problem("该地址尚未保存推理 Key") }
      message = "配置已保存到本机"
      problem = false
    } catch { fail(error) }
  }
  func fail(_ error: Error) {
    if error is CancellationError { return }
    let note = (error as? Problem)?.errorDescription ?? "请求中断（\((error as NSError).code)），检查网络或权限"
    message = note
    problem = true
    overlay.say("未执行", note)
  }
  func labScene() -> Scene {
    var scene = Scene(
      pid: ProcessInfo.processInfo.processIdentifier, app: "EMV 练习区", bundle: Vault.service)
    for key in labButtons.keys.sorted() {
      guard let button = labButtons[key], let w = button.window else { continue }
      let r = w.convertToScreen(button.convert(button.bounds, to: nil))
      let p = CGPoint(x: r.minX, y: r.maxY).flipped
      scene.targets.append(Target(key, button.title, "AXButton", CGRect(origin: p, size: r.size)))
    }
    scene.rect = mainWindow?.frame ?? .zero
    return scene
  }
  func laboratory(_ id: Int) {
    guard let button = labButtons[id] else { return }
    labButton = button.title
    if id == 1 { labCount += 1 }
    if id == 2 { labCount = max(0, labCount - 1) }
    if id == 3 {
      labCount = 0
      labText = ""
    }
  }
  private func prepare(_ lab: Bool) {
    invalidateCommand()
    utterance = UUID()
    invalidated = false
    end = nil
    planning = PlanningTurn(spec ? .predict : .serial, memory: phrases)
    problem = false
    initial = lab ? labScene() : NSWorkspace.shared.frontmostApplication.map(Scene.front)
    if isLab { initial = labScene() }
    observation?.cancel()
    pinned?.cancel()
    observation = nil
    pinned = nil
    if let front = initial, !isLab, trusted {
      let first = Task.detached(priority: .userInitiated) {
        var focus = front
        focus.window = Desktop.window(of: front.pid)
        if let w = focus.window { focus.rect = Desktop.frameOf(w) ?? .zero }
        return focus
      }
      pinned = first
      observation = Task.detached(priority: .userInitiated) {
        let focus = await first.value
        if Task.isCancelled { return focus }
        return Desktop.scan(focus)
      }
    }
  }
  func typed(_ text: String, lab: Bool = true, forcePlanner: Bool = false) {
    stop(silent: true, clearNumbers: false)
    refresh()
    prepare(lab)
    submit(text, forcePlanner: forcePlanner)
  }
  func start(live handsFree: Bool) {
    stop(silent: true, clearNumbers: false)
    refresh()
    guard micGranted else {
      fail(Problem("请在 EMV 主面板授权麦克风，快捷键不会申请权限"))
      return
    }
    loadSpeechIfNeeded()
    guard hasASR else {
      showSettings = true
      fail(Problem("请在模型设置里保存豆包语音 Key"))
      return
    }
    guard !(showSettings && NSApp.isActive) else {
      fail(Problem("请先离开模型设置页面"))
      return
    }
    let token = UUID()
    session = token
    prepare(false)
    if shareLabels || isLab { loadPlannerIfNeeded() }
    acousticTail = nil
    previousFinal = 0
    let voice = speechKey
    let fence = handsFree ? CorrectionFence() : nil
    liveFence = fence
    listening = true
    live = handsFree
    transcript = ""
    message = "正在打开麦克风"
    statusChanged?()
    speechTask = Task {
      do {
        guard session == token, listening, !Task.isCancelled else { return }
        if shareLabels || isLab { Network.warmPlanner(planner) }
        let audio = try mic.open(fence: fence) { [weak self] value, tail in
          Task { @MainActor in
            guard self?.session == token else { return }
            self?.meter = min(1, value * 3)
            self?.acousticTail = tail
          }
        }
        message = handsFree ? "连续聆听 · 再按快捷键停止" : "正在听 · 松开提交"
        overlay.say(handsFree ? "连续" : "聆听", message, hold: true)
        speechLimit = Task { [weak self] in
          try? await Task.sleep(for: .seconds(handsFree ? 180 : 35))
          guard !Task.isCancelled, self?.session == token else { return }
          if handsFree { self?.stop() } else { self?.release() }
        }
        try await Network.transcribe(
          key: voice, audio: audio, silence: handsFree ? silence : nil, fence: fence
        ) {
          [weak self] event in
          await self?.receive(event, token: token)
        }
        if token == session && transcript.isEmpty && !working { throw Problem("没有听清，请再试一次") }
      } catch {
        guard session == token, !Task.isCancelled else { return }
        invalidateCommand()
        fail(error)
      }
      if token == session { finishSpeech() }
    }
  }
  private func finishSpeech() {
    liveFence = nil
    mic.stop()
    meter = 0
    listening = false
    live = false
    speechLimit?.cancel()
    speechLimit = nil
    speechTask = nil
    statusChanged?()
  }
  func release() {
    guard listening && !live else { return }
    end = Latency.now()
    if !mic.isActive {
      stop()
      return
    }
    mic.stop()
    meter = 0
    listening = false
    message = "正在收尾"
    statusChanged?()
  }
  private func receive(_ event: SpeechEvent, token: UUID) {
    guard token == session else { return }
    switch event {
    case .began:
      if live {
        prepare(false)
        if shareLabels || isLab { Network.warmPlanner(planner) }
        transcript = ""
      }
    case .ended: end = Latency.now()
    case .partial(let s):
      guard !invalidated else { return }
      transcript = s
      overlay.say("聆听", s, hold: true)
      if (try? Router.preview(s)) == .stop {
        stop()
        return
      }
      draft(s)
    case .final(let s):
      guard !invalidated else { return }
      submit(s, byVoice: true)
    default: break
    }
  }
  private func cancelPlanning() {
    planning?.cancel()
    planning = nil
    hypothesis = nil
    rescan?.cancel()
    rescan = nil
    refreshed = nil
  }
  func invalidateCommand() {
    command = UUID()
    motionTask?.cancel()
    motionTask = nil
    working = false
    cancelPlanning()
    resolve(false)
    overlay.clearDraft()
  }
  func stop(silent: Bool = false, clearNumbers: Bool = true) {
    session = UUID()
    speechTask?.cancel()
    finishSpeech()
    observation?.cancel()
    observation = nil
    pinned?.cancel()
    pinned = nil
    invalidated = true
    invalidateCommand()
    if clearNumbers {
      numbered = nil
      overlay.clear()
    }
    if !silent {
      message = "已停止"
      problem = false
      overlay.say("EMV", message)
    }
  }
  func takeover() {
    if working || awaitingApproval || (speechTask != nil && (!listening || hypothesis != nil)) {
      stop()
    }
  }
  func demonstrate() {
    guard !busy else { return }
    refresh()
    guard trusted else {
      fail(Problem("请先授予 EMV 辅助功能权限"))
      return
    }
    stop(silent: true)
    let token = command
    working = true
    problem = false
    message = "正在验证独立窗口的三个按钮"
    motionTask = Task {
      defer { if command == token { working = false } }
      do {
        try await NativeReplay.dry { [weak self] name, firstDraw, sent, receipt in
          guard let self, self.command == token else { return }
          self.metric = Measurements(dispatched: sent, draw: firstDraw, path: "自检 · AXPress")
          self.transcript = "点击 " + name + " · 调用到回执 " + String(format: "%.2f ms", receipt)
        }
        guard token == command else { return }
        message = "指针自检通过 · 独立窗口收到 3 次点击"
      } catch {
        if token == command { fail(error) }
      }
    }
  }
  func numbers() {
    stop(silent: true)
    refresh()
    prepare(false)
    let id = command
    motionTask = Task {
      guard let scene = await observation?.value ?? initial, command == id else { return }
      if scene.targets.isEmpty {
        fail(Problem("当前没有可编号的控件，请检查辅助功能权限"))
        return
      }
      showNumbers(scene)
    }
  }
  private func showNumbers(_ scene: Scene) {
    numbered = scene
    labelClock = Latency.now()
    overlay.number(scene.targets)
    message = "请说「点击 2 号」"
    overlay.say("编号", "\(scene.targets.count) 个控件 · 10 秒内说出编号")
  }
  // Refresh a potentially stale AX snapshot while the user is still speaking.
  // A slow rescan never blocks an otherwise fresh result at finalization.
  private func refreshDuringSpeech(_ scene: Scene, turn: UUID) {
    guard rescan == nil, !isLab, trusted, Latency.now() - scene.captured > 1050 else { return }
    rescan = Task { [weak self] in
      guard let self else { return }
      let next = await self.fresh(scene)
      guard !Task.isCancelled, turn == utterance, !working, !invalidated else { return }
      rescan = nil
      guard let w = scene.window, let n = next.window, CFEqual(w, n) else {
        planning?.discard()
        return
      }
      if !scene.sameSurface(next) { planning?.discard() }
      refreshed = next
    }
  }
  private func draft(_ text: String) {
    guard let context = initial, hypothesis != text else { return }
    hypothesis = text
    let turn = utterance
    let current = observation
    let pin = pinned
    Task {
      let startScene = await current?.value ?? context
      let focus = await pin?.value
      guard turn == utterance, hypothesis == text, !invalidated, !working else { return }
      let scene = refreshed ?? startScene
      if !isLab {
        guard let w = focus?.window, let now = scene.window, CFEqual(w, now),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid
        else {
          planning?.discard()
          overlay.clearDraft()
          return
        }
      }
      refreshDuringSpeech(scene, turn: turn)
      let local: Action?
      do { local = try Router.preview(text, in: scene.targets) } catch {
        planning?.discard()
        overlay.clearDraft()
        return
      }
      if let a = local {
        planning?.discard()
        if let id = a.id, let t = scene.targets.first(where: { $0.id == id }) {
          overlay.move(to: t.center, draft: true)
        } else {
          overlay.clearDraft()
        }
        return
      }
      overlay.clearDraft()
      guard spec, let planner, shareLabels || isLab, appRequest(text) == nil else {
        planning?.discard()
        return
      }
      planning?.offer(text, in: scene, planner: planner)
    }
  }
  private func submit(_ raw: String, forcePlanner: Bool = false, byVoice: Bool = false) {
    let origin = Latency.now()
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      cancelPlanning()
      overlay.clearDraft()
      return
    }
    if (try? Router.route(text)) == .stop {
      stop()
      return
    }
    guard let ctx = initial else {
      fail(Problem("没有活动应用"))
      return
    }
    if working { invalidateCommand() }
    let id = UUID()
    command = id
    working = true
    problem = false
    transcript = text
    let detected = acousticTail.flatMap { t -> Double? in
      guard byVoice, t > previousFinal, t <= origin, origin - t < 10000 else { return nil }
      return t
    }
    if byVoice { previousFinal = origin }
    metric = Measurements(
      asr: (detected ?? end).map { max(0, origin - $0) }, origin: origin, fromVAD: live,
      useAcousticTail: detected != nil)
    end = nil
    hypothesis = nil
    overlay.clearDraft()
    let staged = refreshed
    rescan?.cancel()
    rescan = nil
    let pending = byVoice ? planning : nil
    let fence = byVoice && live ? liveFence : nil
    let ticket = fence?.ticket()
    let lab = isLab
    let drive = canDrive && !isLab
    let current = observation
    motionTask = Task {
      defer {
        if command == id {
          working = false
          cancelPlanning()
          statusChanged?()
        }
      }
      do {
        let fast = forcePlanner ? nil : try Router.route(text)
        var scene = ctx
        if fast != nil, let pinned, trusted, !lab { scene = await pinned.value }
        if fast == nil {
          if let n = numbered, Latency.now() - labelClock < 10000, n.pid == ctx.pid,
            let q = Router.query(text), Router.number(q.label) != nil
          {
            scene = n
          } else {
            if let staged { scene = staged } else { scene = await current?.value ?? ctx }
            if !lab && trusted && Latency.now() - scene.captured > 1800 {
              scene = await fresh(ctx)
            }
          }
        }
        try Task.checkCancellation()
        if !lab, let pin = await pinned?.value, let w = pin.window,
          let next = scene.window, !CFEqual(w, next)
        {
          throw Problem("目标窗口已变化，已停止")
        }
        if ["显示编号", "显示数字", "编号", "shownumbers"].contains(Router.token(text)) {
          guard !scene.targets.isEmpty else { throw Problem("没有可编号的可访问控件") }
          showNumbers(scene)
          return
        }
        if !lab, let q = Router.query(text), Router.number(q.label) != nil {
          guard numbered?.pid == scene.pid, Latency.now() - labelClock < 10000 else {
            throw Problem("请先用 ⌃⌥N 显示编号")
          }
        }
        overlay.clearLabels()
        numbered = nil
        var local = fast
        if local == nil && !forcePlanner { local = try Router.route(text, in: scene.targets) }
        if local == nil && !forcePlanner { local = appRequest(text) }
        let pair = local == nil && !lab ? NavigationPair.parse(text) : nil
        let request = pair?.first ?? text
        let inferred: Bool
        if local == nil && !forcePlanner && !lab && (pair == nil || shareLabels),
          let view = try ViewIntent.resolve(request, in: scene.targets)
        {
          local = view
          inferred = true
        } else {
          inferred = false
        }
        if local != nil { pending?.discard() }
        var history = [String]()
        var previous: String?
        for index in 0..<5 {
          try Task.checkCancellation()
          guard command == id else { return }
          let step: Step
          let remote: Bool
          if let local {
            step = Step(local)
            remote = false
          } else {
            guard !Desktop.privateName(text) else { throw Problem("可能含私密内容，已阻止发送到推理服务") }
            guard lab || shareLabels else { throw Problem("请在模型设置允许发送可见控件名称") }
            loadPlannerIfNeeded()
            guard let planner else { throw Problem("本机未匹配指令，请检查目标或配置 DeepSeek") }
            if !lab {
              try await validate(scene)
              try Task.checkCancellation()
            }
            if let q = Router.query(text), Router.number(q.label) != nil {
              throw Problem("编号不存在，请刷新编号")
            }
            let start = Latency.now()
            message = "DeepSeek 正在定位控件"
            overlay.say("推理", message, hold: true)
            if index == 0, let pending {
              let result = try await pending.resolve(request, in: scene, planner: planner)
              try Task.checkCancellation()
              guard command == id else { return }
              step = result.step
              metric.fullPlan = result.end - result.start
              metric.overlap = pending.work.source
              metric.draftCount = pending.work.launches
            } else {
              step = try await Network.plan(
                planner, text: request, app: scene.app, targets: scene.targets, history: history)
              if index == 0 { try TargetCheck.verify(step, text: request, targets: scene.targets) }
            }
            try Task.checkCancellation()
            guard command == id else { return }
            if index == 0 { metric.plan = Latency.now() - start }
            remote = true
          }
          guard !Task.isCancelled, command == id else { return }
          guard let action = step.action else {
            message = "规划结束"
            overlay.say("EMV", message)
            return
          }
          if let pair { try pair.validateFirst(step, in: scene.targets) }
          let label = action.title(scene.targets)
          guard previous != label else { throw Problem("模型重复上一步，已暂停") }
          previous = label
          try await perform(
            action, scene: scene, lab: lab, drive: drive, remote: remote, id: id,
            inferred: inferred, fence: fence,
            ticket: ticket)
          guard command == id, !Task.isCancelled else { return }
          if index == 0, remote, metric.dispatched != nil, spec, lab || shareLabels {
            pending?.completed(request, in: scene, step: step)
          }
          if let pair {
            guard drive, canDrive, shareLabels else { return }
            let (next, followup) = try await Followup.prepare(pair, after: scene)
            try Task.checkCancellation()
            guard command == id, canDrive, shareLabels else { return }
            let firstTarget = scene.targets.first(where: { $0.id == action.id })
            try await perform(
              followup, scene: next, lab: false, drive: true, remote: false, id: id, inferred: true,
              previousTarget: firstTarget, fence: fence, ticket: ticket)
            if command == id {
              message = label + " → " + followup.title(next.targets)
              overlay.say("完成", message + latencyNote)
            }
            return
          }
          history.append(label)
          guard step.more, drive || lab else { return }
          if index == 4 { throw Problem("已达到单次 5 步上限") }
          if lab {
            scene = labScene()
          } else {
            let old = scene.targets
            for delay in [25, 65, 130] {
              try await Task.sleep(for: .milliseconds(delay))
              try await validate(scene)
              scene = await fresh(ctx)
              if scene.targets != old { break }
            }
          }
        }
      } catch {
        if command == id && !Task.isCancelled { fail(error) }
      }
    }
  }
  private func validate(_ scene: Scene) async throws {
    try await Task.detached(priority: .userInitiated) { try scene.checked() }.value
  }
  private func fresh(_ scene: Scene) async -> Scene {
    let job = Task.detached(priority: .userInitiated) { Desktop.scan(scene) }
    return await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
  }
  private func appRequest(_ text: String) -> Action? {
    let s = Router.token(text)
    let apps = [
      "访达": "com.apple.finder", "finder": "com.apple.finder", "谷歌浏览器": "com.google.Chrome",
      "chrome": "com.google.Chrome", "safari": "com.apple.Safari", "备忘录": "com.apple.Notes",
      "计算器": "com.apple.calculator", "文本编辑": "com.apple.TextEdit", "日历": "com.apple.iCal",
      "设置": "com.apple.systempreferences", "系统设置": "com.apple.systempreferences",
      "微信": "com.tencent.xinWeChat", "飞书": "com.electron.lark",
    ]
    for prefix in ["打开", "启动", "切换到", "open"] where s.hasPrefix(prefix) {
      let app = String(s.dropFirst(prefix.count))
      if let bundle = apps[app] { return .open(bundle) }
    }
    return nil
  }
  private var latencyNote: String {
    guard let total = metric.total, metric.useAcousticTail else { return "" }
    return "  ·  首步 " + String(format: "%.0f ms", total)
  }
  private func perform(
    _ action: Action, scene: Scene, lab: Bool, drive: Bool, remote: Bool, id: UUID,
    inferred: Bool,
    previousTarget: Target? = nil, fence: CorrectionFence? = nil,
    ticket: CorrectionFence.Ticket? = nil
  ) async throws {
    try Task.checkCancellation()
    let label = action.title(scene.targets)
    let target = scene.targets.first(where: { $0.id == action.id })
    let mouse = NSEvent.mouseLocation.flipped
    let position: CGPoint
    if let t = target {
      position = t.center
    } else if lab {
      position = scene.targets.first?.center ?? mouse
    } else if !scene.rect.isEmpty && !scene.rect.contains(mouse) {
      position = CGPoint(x: scene.rect.midX, y: scene.rect.midY)
    } else {
      position = mouse
    }
    if !lab && scene.pid != NSWorkspace.shared.frontmostApplication?.processIdentifier {
      throw Problem("前台应用已变化")
    }
    let clicking: Bool
    if case .click = action { clicking = true } else { clicking = false }
    func draw(click: Bool = false, markPrevious: Bool = true) {
      if markPrevious, let previousTarget { overlay.trail(at: previousTarget.center) }
      if metric.pointer == nil { metric.pointer = Latency.now() - metric.origin }
      overlay.move(to: position, click: click) { [weak self] in
        guard let self, self.command == id, self.metric.draw == nil else { return }
        self.metric.draw = Latency.now() - self.metric.origin
      }
    }
    let canNavigate =
      shareLabels
      && ((quickNavigation && Router.navigation(target)) || isPracticeButton(target, in: scene))
    let needsClick = ViewIntent.needsClickReview(
      action, targets: scene.targets,
      inferred: inferred || remote, navigationAllowed: canNavigate)
    let needsText =
      remote
      && {
        if case .type = action { return true }
        return false
      }()
    let firstDispatch = metric.dispatched == nil
    let shown = lab || !drive || needsClick || needsText
    if shown { draw() }
    func protectContinuousTurn() async throws {
      guard let fence else { return }
      if case .point = action { return }
      guard try await fence.permits(ticket) else {
        throw Problem("检测到续说或语音边界缺失，已停止。长句可按住快捷键说完后松开")
      }
      try Task.checkCancellation()
      guard command == id else { throw CancellationError() }
    }
    var route = remote ? "DeepSeek" : (inferred ? "本机 · 视图定位" : "本机")
    if lab {
      try await protectContinuousTurn()
      route += " · 练习"
      switch action {
      case .click(let i):
        guard let b = labButtons[i], b.window != nil, b.title == target?.name else {
          throw Problem("请回到练习区")
        }
        // Deliver the same AppKit action as a press, without NSButton's blocking animation.
        draw(click: true, markPrevious: false)
        guard b.sendAction(b.action, to: b.target) else { throw Problem("练习控件未响应") }
      case .type(let s): labText = s
      case .scroll(let dy): labCount = max(0, labCount + (dy > 0 ? 1 : -1))
      default: break
      }
    } else if drive {
      if needsClick {
        guard await confirm(label) else { throw Problem("已取消点击") }
      }
      if case .type(let literal) = action, remote {
        guard await confirm("输入「" + literal + "」") else { throw Problem("已取消输入") }
      }
      try Task.checkCancellation()
      try await protectContinuousTurn()
      guard command == id, canDrive else { return }
      switch action {
      case .open(let bundle):
        draw()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid,
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        else { throw Problem("未找到已安装的应用或前台已切换") }
        let configuration = NSWorkspace.OpenConfiguration()
        let sent = Latency.now()
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard command == id else { return }
        if metric.dispatched == nil { metric.dispatched = sent - metric.origin }
        route += " · 启动"
      default:
        let delivery = try await Desktop.dispatch(action, scene, point: position) {
          draw(click: clicking, markPrevious: !shown)
        }
        if let t = delivery.sent, metric.dispatched == nil, command == id {
          metric.dispatched = t - metric.origin
        }
        route += " · " + delivery.route
      }
    } else {
      route += " · 预览"
    }
    guard command == id else { return }
    if firstDispatch, !lab, drive, metric.useAcousticTail, metric.dispatched != nil {
      dispatchHistory.record(
        acousticToFinal: metric.asr, finalToSend: metric.dispatched, modelWait: metric.plan,
        live: metric.fromVAD, remote: remote, reviewed: needsClick || needsText,
        exercise: practice?.processIdentifier == scene.pid)
    }
    // A preview or pointer-only command must not count as a desktop action.
    if lab, metric.dispatched == nil {
      switch action {
      case .click, .type, .scroll: metric.dispatched = Latency.now() - metric.origin
      default: break
      }
    }
    if let overlap = metric.overlap {
      switch overlap {
      case .phrases: route += " · 预测命中"
      case .branches: route += " · 分支命中"
      case .alternatives, .quantity: route += " · 候选命中"
      case .exact: route += " · 临时稿命中"
      case .final: if metric.draftCount > 0 { route += " · 按终稿重算" }
      }
    }
    metric.path = route
    message = label
    overlay.say(lab ? "练习" : drive ? "EMV" : "预览", label + latencyNote)
  }
  func confirm(_ text: String) async -> Bool {
    await withCheckedContinuation { continuation in
      self.awaiting = continuation
      objectWillChange.send()
      statusChanged?()
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 460, height: 190),
        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered,
        defer: false)
      panel.titleVisibility = .hidden
      panel.titlebarAppearsTransparent = true
      panel.isFloatingPanel = true
      panel.level = .floating
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      // Pure presentation binding: approval state, timeout and dispatch remain here.
      panel.contentView = NSHostingView(
        rootView: ApprovalView(text: text, resolve: { accepted in self.resolve(accepted) }))
      panel.center()
      panel.orderFrontRegardless()
      approvalPanel = panel
      approvalTimeout = Task {
        try? await Task.sleep(for: .seconds(15))
        if !Task.isCancelled { resolve(false) }
      }
    }
  }
  func resolve(_ accepted: Bool) {
    let wasAwaiting = awaiting != nil
    approvalTimeout?.cancel()
    approvalTimeout = nil
    approvalPanel?.orderOut(nil)
    approvalPanel = nil
    awaiting?.resume(returning: accepted)
    awaiting = nil
    if wasAwaiting {
      objectWillChange.send()
      statusChanged?()
    }
  }
}
