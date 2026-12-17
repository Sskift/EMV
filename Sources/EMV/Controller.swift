import AVFoundation
import AppKit
import SwiftUI
import VoiceCore

enum ReplyPhase: String {
  case idle, thinking, streaming, answer, intent, preview, action, confirmation, error, stopped
}

struct Measurements {
  var asr: Double?
  var plan: Double?
  var fullPlan: Double?
  var firstReply: Double?
  var overlap: ProposalSource?
  var draftCount = 0
  var pointer: Double?
  var dispatched: Double?
  var switched = false
  var usedWindowRead = false
  var afterSwitch: Double?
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
  @Published var canDrive =
    UserDefaults.standard.bool(forKey: "desktopEnabled") && AXIsProcessTrusted()
  {
    didSet {
      UserDefaults.standard.set(canDrive && AXIsProcessTrusted(), forKey: "desktopEnabled")
      if !canDrive && oldValue { stop(silent: true) }
    }
  }
  // NSWorkspace can activate applications without AX. A separate consent
  // must never be promoted to permission to press, type, or read windows.
  @Published var canOpenApps =
    !AXIsProcessTrusted() && UserDefaults.standard.bool(forKey: "launchEnabled")
  {
    didSet {
      UserDefaults.standard.set(canOpenApps && !AXIsProcessTrusted(), forKey: "launchEnabled")
      if !canOpenApps && oldValue { stop(silent: true) }
    }
  }
  @Published var screenGranted = WindowText.permitted
  @Published var replyText = ""
  @Published var replyPhase: ReplyPhase = .idle
  @Published var desktopTarget = ""
  @Published var showReplyPanel =
    UserDefaults.standard.object(forKey: "replyPanel") as? Bool ?? true
  {
    didSet {
      UserDefaults.standard.set(showReplyPanel, forKey: "replyPanel")
      if !showReplyPanel { replyPanel.dismiss() }
    }
  }
  @Published var allowAnswers =
    UserDefaults.standard.object(forKey: "allowAnswers") as? Bool ?? true
  {
    didSet {
      UserDefaults.standard.set(allowAnswers, forKey: "allowAnswers")
      if !allowAnswers && answering { stop() }
    }
  }
  private lazy var replyPanel: ReplyPanel = {
    let panel = ReplyPanel()
    panel.onStop = { [weak self] in self?.stop() }
    return panel
  }()
  private var lastApplication: NSRunningApplication?
  // App/trial lifetime. A new utterance stops the previous command, but
  // must not unsubscribe from foreground changes between commands.
  @MainActor private final class DesktopObservation {
    let center: NotificationCenter
    var tokens: [NSObjectProtocol] = []
    init(_ center: NotificationCenter) { self.center = center }
    deinit {
      for token in tokens { center.removeObserver(token) }
    }
  }
  private var desktopObservation: DesktopObservation?
  private var answering = false
  private(set) var isLab = false
  private var startingPID: pid_t?
  private var utilityTrial: TestUtility?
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
  private let earlyWindow = EarlyWindow<WindowActions.Plan>()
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
  private var numbered: (scene: Scene, suggested: Bool)?
  private var namedTrial: EditorProof?
  private(set) var trialFocusReads: WindowActions.FocusReads?
  private(set) var trialMilestones: [String: Double] = [:]
  // Only the fixed TextEdit test records these points. No titles,
  // input, error strings or application identifiers are included.
  private enum Milestone: String {
    case lookup, selected, feedback, preflight, focused, scanned, validated
    case proof, dispatch
  }
  private func markTrial(_ stage: Milestone) {
    guard namedTrial != nil else { return }
    trialMilestones[stage.rawValue] = Latency.now() - metric.origin
  }
  private var timeline = DispatchTimeline()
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
  private func rememberDesktopApplication(_ app: NSRunningApplication?) {
    guard let app, app.activationPolicy == .regular, app.processIdentifier != getpid(),
      !app.isTerminated, WindowOwner.canTarget(app.bundleIdentifier)
    else { return }
    lastApplication = app
    desktopTarget = app.localizedName ?? ""
  }

  func observeDesktop() {
    guard desktopObservation == nil else { return }
    let workspace = NSWorkspace.shared
    let session = DesktopObservation(workspace.notificationCenter)
    desktopObservation = session
    session.tokens.append(
      session.center.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self, weak session] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        MainActor.assumeIsolated {
          guard let self, let session, self.desktopObservation === session else { return }
          self.rememberDesktopApplication(app)
        }
      })
    session.tokens.append(
      session.center.addObserver(
        forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
      ) { [weak self, weak session] note in
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        MainActor.assumeIsolated {
          guard let self, let session, self.desktopObservation === session,
            app == self.lastApplication
          else { return }
          self.lastApplication = nil
          self.desktopTarget = ""
        }
      })
    // Install both observers before sampling. Activation notifications are
    // never a receipt: each operation still checks the live PID and window.
    rememberDesktopApplication(workspace.frontmostApplication)
  }

  func stopObservingDesktop() {
    desktopObservation = nil
    lastApplication = nil
    desktopTarget = ""
  }
  @discardableResult
  func prepareIdleReply() -> Double? {
    guard showReplyPanel, !showSettings, !working, !listening, !awaitingApproval,
      replyText.isEmpty, replyPhase == .idle, !Task.isCancelled
    else { return nil }
    let begin = Latency.now()
    replyPanel.prewarmIfIdle()
    return Latency.now() - begin
  }
  private func reply(_ text: String, _ phase: ReplyPhase) {
    guard replyText != text || replyPhase != phase else { return }
    replyText = text
    replyPhase = phase
    if showReplyPanel, !text.isEmpty { replyPanel.show(text, phase: phase) }
  }
  private func beginReply() {
    replyPanel.reset()
    replyText = ""
    replyPhase = .idle
  }
  func submitRequest(_ text: String) {
    typed(text, lab: false)
  }
  func openScreenSettings() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    {
      NSWorkspace.shared.open(url)
    }
  }
  func refresh() {
    micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    trusted = AXIsProcessTrusted()
    screenGranted = WindowText.permitted
    if trusted {
      if canOpenApps { canOpenApps = false }
      UserDefaults.standard.set(false, forKey: "launchEnabled")
    } else {
      if canDrive { canDrive = false }
      UserDefaults.standard.set(false, forKey: "desktopEnabled")
    }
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
    let note =
      (error as? Problem)?.errorDescription ?? (error as? WindowReadInProgress)?.errorDescription
      ?? "请求中断（\((error as NSError).code)），检查网络或权限"
    let detail: String
    if note == "模型未找到确定的操作" || note == "模型未返回操作" {
      detail = "没能定位到唯一控件。可以说「显示编号」，再说「点击 2 号」，或明确应用和窗口。"
    } else {
      detail = note
    }
    message = detail
    problem = true
    if answering, replyPhase == .streaming {
      reply(replyText + "\n\n" + detail, .error)
    } else {
      reply(detail, .error)
    }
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
  private func prepare(
    _ lab: Bool, observe: Bool = true, typed: RequestIntent? = nil, forcePlanner: Bool = false
  ) {
    invalidateCommand()
    utterance = UUID()
    invalidated = false
    end = nil
    planning = PlanningTurn(spec ? .predict : .serial, memory: phrases)
    problem = false
    // The EMV window is a global entry point. Only the explicit practice
    // button can create a lab context, even when EMV itself has focus.
    beginReply()
    isLab = lab
    let foreground = NSWorkspace.shared.frontmostApplication
    startingPID = foreground?.processIdentifier
    let app =
      startingPID == getpid() ? lastApplication.flatMap { $0.isTerminated ? nil : $0 } : foreground
    let external = app.flatMap {
      WindowOwner.canTarget($0.bundleIdentifier)
        || practice?.processIdentifier == $0.processIdentifier ? $0 : nil
    }
    initial = lab ? labScene() : external.map(Scene.front)
    if !lab { desktopTarget = external?.localizedName ?? "" }
    observation?.cancel()
    pinned?.cancel()
    observation = nil
    pinned = nil
    if observe, let front = initial, !isLab, trusted {
      let fromDashboard = startingPID == getpid()
      let read =
        typed.map {
          InitialRead.forTyped($0, dashboard: fromDashboard, forcePlanner: forcePlanner)
        } ?? .controls
      guard read != .none else { return }
      let first = Task.detached(priority: .userInitiated) {
        var focus = Desktop.scan(front, budget: 0)
        if fromDashboard { focus.requiredTitle = focus.scannedTitle }
        return focus
      }
      pinned = first
      guard read == .controls else { return }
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
    let intent = lab ? nil : RequestRouter.classify(text)
    prepare(lab, typed: intent, forcePlanner: forcePlanner)
    submit(text, forcePlanner: forcePlanner, typed: intent)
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
    if shareLabels || allowAnswers { loadPlannerIfNeeded() }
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
        if shareLabels || allowAnswers { Network.warmPlanner(planner) }
        let audio = try mic.open(fence: fence) { [weak self] value, tail in
          Task { @MainActor in
            guard self?.session == token else { return }
            self?.meter = min(1, value * 3)
            self?.acousticTail = tail
          }
        }
        message = handsFree ? "连续聆听 · 再按快捷键停止" : "正在听 · 松开提交"
        reply(handsFree ? "我在听。你可以提问，或说出要操作的应用和动作。" : "我在听，松开快捷键后提交。", .thinking)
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
        if shareLabels || allowAnswers { Network.warmPlanner(planner) }
        transcript = ""
      }
    case .ended: end = Latency.now()
    case .partial(let s):
      guard !invalidated else { return }
      transcript = s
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
    earlyWindow.reset()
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
    answering = false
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
      reply("已停止聆听和后续操作。", .stopped)
    } else {
      replyPanel.dismiss()
      if [.streaming, .thinking, .intent, .confirmation].contains(replyPhase) {
        replyPhase = .stopped
        replyText = "已停止。"
      }
    }
  }
  func takeover() {
    if answering { return }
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
    typed("显示编号", lab: false)
  }
  private func numberTargets(in scene: Scene) async throws -> Scene {
    guard trusted else { throw Problem("请先允许 EMV 使用辅助功能，再显示编号。") }
    guard scene.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
      throw Problem("请先切到目标窗口，再按 ⌃⌥N 显示编号。")
    }
    // numberedScene validates the original and the fresh window around
    // its local scan. Do not read the whole set of children twice more.
    let afterActivation = metric.switched && startingPID.map { $0 > 0 && $0 != scene.pid } == true
    let job = Task.detached(priority: .userInitiated) {
      if afterActivation { return await Desktop.numbersAfterActivation(scene) }
      return Desktop.numberedScene(scene)
    }
    let snapshot = await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
    try Task.checkCancellation()
    guard !snapshot.targets.isEmpty else {
      throw Problem("这个窗口没有可安全编号的控件。若能看到文字，可说「指向屏幕文字『详情』」，把详情换成实际文字。")
    }
    guard snapshot.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
      throw Problem("当前应用已变化，请在目标窗口重新显示编号。")
    }
    return snapshot
  }
  private func showNumbers(_ scene: Scene, suggested: Bool = false) {
    numbered = (scene, suggested)
    labelClock = Latency.now()
    overlay.number(scene.targets)
    if suggested, let first = scene.targets.first {
      message = "未点击。没能排除同名控件。请核对标记位置，正确的话在 10 秒内说「点击 \(first.id) 号」。"
      return
    }
    let unnamed = scene.targets.contains { scene.isUnnamedNumber($0.id) }
    message = "请说「点击 \(scene.targets.first?.id ?? 1) 号」"
    reply(
      "已标出 \(scene.app) 的 \(scene.targets.count) 个控件。请在 10 秒内说出编号。"
        + (unnamed ? "没有名称的按钮还需核对位置并确认。" : ""), .action)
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
    guard hypothesis != text else { return }
    hypothesis = text
    let intent = RequestRouter.classify(text)
    if spec && !isLab && trusted && canDrive && !working {
      earlyWindow.offer(intent, now: Latency.now()) { key in
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw CancellationError() }
        return try await WindowActions.prepare(
          .focus, app: key.app, title: key.title, frontPID: nil)
      }
    } else {
      earlyWindow.reset()
    }
    switch intent {
    case .window(let op, let app, _):
      reply(windowIntent(op, app ?? initial?.app) + "，等你说完再确认。", .intent)
    case .answer, .help, .applications:
      reply("我在听。说完后我会给出回答。", .thinking)
    case .desktop(let command, let app, _):
      if let a = try? Router.preview(command), a != .stop {
        reply("准备在\(app ?? initial?.app ?? "目标应用")\(a.title([]))，还没执行。", .intent)
      } else if let app {
        reply("准备定位\(app)里的控件，等你说完。", .intent)
      }
    case .clarify, .stop: reply("我在听，等你说完再判断。", .thinking)
    }
    guard case .desktop(let draftPhrase, nil, nil) = intent,
      !draftPhrase.contains("屏幕文字"), !draftPhrase.contains("屏幕上的文字"),
      (try? ExplicitSequence.parse(draftPhrase)) == nil, let context = initial
    else {
      planning?.discard()
      overlay.clearDraft()
      return
    }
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
      do {
        local =
          try Router.preview(text, in: scene.targets)
          ?? (isLab
            ? nil : LocalizedButton.resolve(text, bundle: scene.bundle, targets: scene.targets))
      } catch {
        planning?.discard()
        overlay.clearDraft()
        return
      }
      if let a = local {
        planning?.discard()
        if let id = a.id, let t = scene.targets.first(where: { $0.id == id }) {
          reply("准备在\(scene.app)\(a.title(scene.targets))，还没执行。", .intent)
          overlay.move(to: t.center, draft: true)
        } else {
          overlay.clearDraft()
        }
        return
      }
      overlay.clearDraft()
      guard spec, let planner, shareLabels || isLab else {
        planning?.discard()
        return
      }
      planning?.offer(text, in: scene, planner: planner)
    }
  }
  private func submit(
    _ raw: String, forcePlanner: Bool = false, byVoice: Bool = false, typed: RequestIntent? = nil
  ) {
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
    let intent: RequestIntent = isLab ? .desktop(text) : (typed ?? RequestRouter.classify(text))
    if intent == .stop {
      stop()
      return
    }
    let context = initial
    let preparedWindow =
      byVoice && spec && trusted && canDrive && !isLab && !working
      ? earlyWindow.take(intent, now: origin) : nil
    if working { invalidateCommand() }
    let id = UUID()
    command = id
    working = true
    answering = intent.isQuestion
    timeline = DispatchTimeline()
    statusChanged?()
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
    // Variants of punctuation and polite prefixes must not disable an
    // already running prediction. Only an identical final may consume it.
    let requestText = text
    let pending: PlanningTurn?
    if byVoice, case .desktop(_, nil, nil) = intent, startingPID != getpid() {
      pending = planning
    } else {
      pending = nil
    }
    if pending == nil { cancelPlanning() }
    let fence = byVoice && live ? liveFence : nil
    let ticket = fence?.ticket()
    let lab = isLab
    let drive = canDrive && !isLab
    let current = observation
    motionTask = Task {
      defer {
        if command == id {
          working = false
          answering = false
          cancelPlanning()
          statusChanged?()
        }
      }
      do {
        try Task.checkCancellation()
        guard command == id else { return }
        let target: String?
        let windowTitle: String?
        let text: String
        switch intent {
        case .window(let kind, let app, let title):
          try await manage(
            kind, app: app, title: title, context: context,
            drive: drive, id: id, fence: fence, ticket: ticket)
          return
        case .answer, .help, .applications:
          try await respond(intent, raw, id: id)
          return
        case .clarify(let explanation): throw Problem(explanation)
        case .stop: return
        case .desktop(let phrase, let owner, let title):
          text = phrase
          target = owner
          windowTitle = title
        }
        let screenRequest = !lab ? try RequestRouter.screenText(text) : nil
        if screenRequest != nil && !WindowText.permitted {
          throw Problem("识别屏幕文字需要为 EMV 开启「屏幕与系统音频录制」。普通窗口和控件操作仍可用。")
        }
        let fast = forcePlanner ? nil : try Router.route(text)
        if fast == .stop {
          stop()
          return
        }
        let selection = lab || forcePlanner ? nil : NumberSelection(text)
        let showingNumbers = InitialRead.displayingNumbers(text)
        if showingNumbers {
          numbered = nil
          overlay.clearLabels()
        }
        var ctx: Scene
        let scoped = !lab && (target != nil || startingPID == getpid())
        if scoped {
          ctx = try await resolveTarget(
            target, title: windowTitle, context: context, drive: drive,
            prepared: preparedWindow, explicitText: forcePlanner ? nil : text,
            needsControls: fast == nil && screenRequest == nil && selection == nil
              && !showingNumbers, id: id,
            fence: fence,
            ticket: ticket)
        } else if let context {
          ctx = context
        } else {
          throw Problem("请说出应用名，或切换到目标窗口再试。")
        }
        try Task.checkCancellation()
        guard command == id else { return }
        var scene = ctx
        if !scoped && (fast != nil || screenRequest != nil || showingNumbers), let pinned, trusted,
          !lab
        {
          scene = await pinned.value
        }
        if fast == nil && screenRequest == nil && !showingNumbers {
          if let selection {
            scene = try selection.resolve(
              in: numbered?.scene, elapsed: Latency.now() - labelClock, context: ctx,
              suggested: numbered?.suggested == true)
          } else {
            if scoped {
              scene = ctx
            } else if let staged {
              scene = staged
            } else {
              scene = await current?.value ?? ctx
            }
            if !lab && trusted && Latency.now() - scene.captured > 1800 {
              scene = await fresh(ctx)
            }
          }
        }
        try Task.checkCancellation()
        if !lab && !scoped, let pin = await pinned?.value {
          guard let w = pin.window, let next = scene.window, CFEqual(w, next),
            pin.scannedTitle.map({ $0 == scene.scannedTitle }) ?? true
          else { throw Problem("目标窗口或文档已变化，已停止") }
        }
        if let screenRequest {
          pending?.discard()
          try await readWindowText(
            screenRequest, scene: scene, drive: drive, id: id, fence: fence, ticket: ticket)
          return
        }
        if showingNumbers {
          pending?.discard()
          let numberedScene = lab ? scene : try await numberTargets(in: scene)
          guard command == id, !Task.isCancelled else { return }
          guard !numberedScene.targets.isEmpty else { throw Problem("没有可编号的可访问控件") }
          showNumbers(numberedScene)
          return
        }
        overlay.clearLabels()
        numbered = nil
        if !lab, fast == nil {
          let steps: ExplicitSequence?
          do {
            steps = try ExplicitSequence.parse(text, bundle: scene.bundle, in: scene.targets)
          } catch {
            // Retry observation only, never an activation, approval or input.
            guard scoped, drive, canDrive, trusted, command == id, metric.switched,
              !forcePlanner, selection == nil, scene.calculatorRead?.gaps.isEmpty == false,
              startingPID.map({ $0 > 0 && $0 != scene.pid }) == true
            else { throw error }
            pending?.discard()
            let before = scene
            let job = Task.detached(priority: .userInitiated) {
              await Desktop.calculatorAfterActivation(text, in: before)
            }
            let replacement = await withTaskCancellationHandler {
              await job.value
            } onCancel: {
              job.cancel()
            }
            try Task.checkCancellation()
            guard command == id, canDrive, trusted else { throw CancellationError() }
            guard let replacement else { throw error }
            scene = replacement
            steps = try ExplicitSequence.parse(text, bundle: scene.bundle, in: scene.targets)
          }
          if let steps {
            pending?.discard()
            try await runSequence(
              steps, initial: scene, drive: drive, id: id, fence: fence, ticket: ticket)
            return
          }
        }
        var local = fast ?? selection?.action
        if local == nil && !forcePlanner { local = try Router.route(text, in: scene.targets) }
        if local == nil && !forcePlanner && !lab {
          local = try LocalizedButton.resolve(text, bundle: scene.bundle, targets: scene.targets)
        }
        if local == nil && !forcePlanner {
          local = try EnglishCommand.route(text, in: scene.targets)
        }
        let pair = local == nil && !lab ? NavigationPair.parse(text) : nil
        let request = pair?.first ?? (target == nil ? requestText : text)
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
        var previousSelection: Delivery.SelectionPin?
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
            guard !scene.targets.isEmpty else {
              throw Problem("没读到\(scene.app) 的具名控件。可先说「显示编号」，有可见文字时也可试试「指向屏幕文字『详情』」。")
            }
            guard lab || shareLabels else {
              throw Problem("未在\(scene.app) 找到唯一目标。可以说「显示编号」，或说「指向屏幕文字『详情』」，把详情换成实际文字。")
            }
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
            reply("我在\(scene.app) 的 \(scene.targets.count) 个控件中查找目标。", .thinking)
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
            message =
              history.isEmpty
              ? "没有找到可执行的目标，未发送操作。可以试试「显示编号」。" : "已结束操作 · " + history.joined(separator: " → ")
            reply(message, history.isEmpty ? .error : .action)
            return
          }
          if let pair { try pair.validateFirst(step, in: scene.targets) }
          let label = action.title(scene.targets)
          guard previous != label else { throw Problem("模型重复上一步，已暂停") }
          previous = label
          let outcome = try await perform(
            action, scene: scene, lab: lab, drive: drive, remote: remote, id: id,
            inferred: inferred, fence: fence,
            ticket: ticket, afterSelection: previousSelection)
          // A sent accelerator is not a verified selection. Do not mark
          // it done for the next model request, cache it or proceed to type.
          guard case .advance(let pin) = outcome, command == id, !Task.isCancelled else { return }
          previousSelection = pin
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
              reply("已在\(scene.app) 发送两步操作，\(message)。" + latencyNote, .action)
            }
            return
          }
          history.append(label)
          guard step.more, drive || lab else { return }
          if index == 4 { throw Problem("已达到单次 5 步上限") }
          if lab {
            scene = labScene()
          } else {
            scene = try await scene.refreshForPlan(
              context: ctx, afterSelection: pin,
              validate: { try await self.validate($0) }, read: { await self.fresh($0) })
            guard command == id, canDrive else { return }
          }
        }
      } catch {
        if command == id && !Task.isCancelled {
          fail(error)
          if !lab, !answering, timeline.count > 0, !(error is CancellationError) {
            reply("已派发 \(timeline.count) 步，后续操作已停止。" + message + latencyNote, .error)
          }
        }
      }
    }
  }
  /// One successful user-visible dispatch per utterance. A switch counts
  /// as the first OS action even when a named control follows it.
  private func recordFirstDispatch(
    _ sent: Double, remote: Bool = false, reviewed: Bool = false, exercise: Bool = false
  ) {
    timeline.record(sent - metric.origin, switching: metric.switched && metric.dispatched == nil)
    if metric.dispatched != nil {
      if metric.switched && metric.afterSwitch == nil { metric.afterSwitch = sent - metric.origin }
      return
    }
    metric.dispatched = sent - metric.origin
    guard metric.useAcousticTail else { return }
    dispatchHistory.record(
      acousticToFinal: metric.asr, finalToSend: metric.dispatched, modelWait: metric.plan,
      live: metric.fromVAD, remote: remote, reviewed: reviewed, exercise: exercise)
  }

  private func readWindowText(
    _ request: (click: Bool, label: String), scene: Scene, drive: Bool, id: UUID,
    fence: CorrectionFence?, ticket: CorrectionFence.Ticket?
  ) async throws {
    guard scene.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
      throw Problem("请先切到目标窗口，再用 ⌃⌥K 或语音指定屏幕文字。")
    }
    numbered = nil
    overlay.clearLabels()
    replyPanel.dismiss()
    message = "正在本机查找指定的窗口文字"
    metric.path = "本机 · 窗口文字"
    let match = try await WindowText.prepare(request.label, in: scene)
    try Task.checkCancellation()
    guard command == id else { return }
    if showReplyPanel { replyPanel.avoid(match.point) }
    metric.pointer = Latency.now() - metric.origin
    overlay.move(to: match.point) { [weak self] in
      guard let self, self.command == id else { return }
      self.metric.draw = Latency.now() - self.metric.origin
    }
    let label = scene.app + "「" + match.label + "」"
    if !request.click || !drive {
      message = "已定位 " + label
      reply(message + (request.click ? "。仅预览，未点击。" : "，没有点击。"), request.click ? .preview : .action)
      return
    }
    guard await confirm("点击窗口文字 " + label + "。请核对指针位置和操作后果。") else {
      throw Problem("已取消文字点击。")
    }
    try Task.checkCancellation()
    if let fence, !(try await fence.permits(ticket)) { throw Problem("检测到续说或边界缺失，已停止。") }
    guard command == id, canDrive else { throw CancellationError() }
    replyPanel.dismiss()
    let sent = try await WindowText.click(match, confirmed: true)
    try Task.checkCancellation()
    guard command == id else { return }
    recordFirstDispatch(sent, reviewed: true)
    overlay.move(to: match.point, click: true)
    message = "已向 " + label + " 发送点击"
    reply(message, .action)
  }

  private func checkSequence(
    _ steps: ExplicitSequence, at index: Int, initial: Scene, current: Scene
  ) throws {
    guard initial.pid == current.pid, initial.bundle == current.bundle,
      let before = initial.window, let now = current.window, CFEqual(before, now),
      initial.scannedTitle == current.scannedTitle
    else { throw Problem("窗口已变化，多步操作停止。") }
    try steps.validateTransition(
      at: index, initial: initial.targets, initialChecked: initial.checkedStates,
      current: current.targets, checked: current.checkedStates
    ) { old, new in
      guard let a = initial.refs[old], let b = current.refs[new] else { return false }
      return CFEqual(a, b)
    }
  }

  private func runSequence(
    _ steps: ExplicitSequence, initial: Scene, drive: Bool, id: UUID, fence: CorrectionFence?,
    ticket: CorrectionFence.Ticket?
  ) async throws {
    try steps.preflight(in: initial.targets, checked: initial.checkedStates)
    let summary = steps.steps.map(\.command).joined(separator: " → ")
    metric.path = "本机 · 多步"
    if !drive {
      message = "仅预览 · 未执行"
      reply("准备在\(initial.app)执行 \(summary)。当前仅预览，打开「允许桌面控制」后重试。", .preview)
      return
    }
    let changes = StepChanges(pid: initial.pid, window: initial.window)
    defer { changes.stop() }
    var scene = initial
    var followUp = initial
    var issued = 0
    for (index, item) in steps.steps.enumerated() {
      try Task.checkCancellation()
      guard command == id, canDrive else { throw CancellationError() }
      try await validate(initial)
      try checkSequence(steps, at: index, initial: initial, current: scene)
      guard
        let action = try steps.action(at: index, in: scene.targets, checked: scene.checkedStates)
      else { continue }
      try TargetCheck.verify(Step(action), text: item.command, targets: scene.targets)
      if index == 0, steps.boundKeypad, !item.requiresApproval, case .click(let key) = action {
        followUp = try scene.bindFirstKey(key)
      }
      message = "第 \(index + 1)/\(steps.steps.count) 步 · " + item.command
      reply("\(scene.app) · " + message, .intent)
      let stamp = changes.revision
      try await perform(
        action, scene: scene, lab: false, drive: true, remote: false, id: id,
        inferred: false, forceReview: item.requiresApproval,
        sequenceReview: (steps, index, initial), fence: fence, ticket: ticket)
      try Task.checkCancellation()
      guard command == id, canDrive else { throw CancellationError() }
      issued += 1
      guard item.selection || index < steps.steps.count - 1 else { break }
      // Always re-read the same window. Only observations may be retried,
      // never repeat a dispatch when a receipt is slow or ambiguous.
      let check = item.selection ? index : index + 1
      let appears = !scene.targets.contains { $0.token == Router.token(steps.steps[check].label) }
      // Existing navigation controls can still be displayed on the previous
      // page. Only wake early for a newly appearing control, an independently
      // verifiable check state, or a bound keypad. Never skip the fresh scan.
      let allowEarly = !item.requiresApproval && (item.selection || appears || steps.boundKeypad)
      let updated: Scene? = try await changes.read(since: stamp, allowEarly: allowEarly) { last in
        try await validate(initial)
        let latest = await fresh(followUp)
        try Task.checkCancellation()
        guard command == id, canDrive else { throw CancellationError() }
        guard let before = initial.window, let after = latest.window, CFEqual(before, after),
          latest.scannedTitle == initial.scannedTitle, !latest.blockingSheet
        else {
          throw Problem("窗口已变化，多步操作停止。")
        }
        do {
          let next = try steps.action(at: check, in: latest.targets, checked: latest.checkedStates)
          if !item.selection || next == nil { return latest }
          if last { throw Problem("未能核实选项已经勾选，后续操作已停止。") }
        } catch { if last { throw error } }
        return nil
      }
      guard let updated else { throw Problem("未能核实下一步的控件状态，已停止。") }
      scene = updated
      if item.selection {
        try checkSequence(steps, at: index, initial: initial, current: scene)
      }
    }
    try Task.checkCancellation()
    guard command == id else { return }
    metric.path = "本机 · 多步"
    message = "已向\(initial.app)发送 \(issued) 次操作"
    reply(message + " · " + summary + latencyNote, .action)
  }

  private func validate(_ scene: Scene) async throws {
    try await Task.detached(priority: .userInitiated) { try scene.checked() }.value
  }
  private func fresh(
    _ scene: Scene, needsControls: Bool = true, activatedCalculator: NSRunningApplication? = nil
  ) async -> Scene {
    // A key, scroll, literal text or explicit OCR request only needs the
    // current window and bounds. Skip the control tree, never the identity checks.
    let job = Task.detached(priority: .userInitiated) {
      if needsControls { return Desktop.scan(scene, activatedCalculator: activatedCalculator) }
      return Desktop.scan(scene, budget: 0)
    }
    return await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
  }
  private var latencyNote: String {
    timeline.note(acousticToFinal: metric.useAcousticTail ? metric.asr : nil)
  }
  private enum StepOutcome {
    case stop
    case advance(Delivery.SelectionPin?)
  }
  @discardableResult private func perform(
    _ action: Action, scene: Scene, lab: Bool, drive: Bool, remote: Bool, id: UUID,
    inferred: Bool, forceReview: Bool = false,
    sequenceReview: (ExplicitSequence, Int, Scene)? = nil,
    previousTarget: Target? = nil, fence: CorrectionFence? = nil,
    ticket: CorrectionFence.Ticket? = nil, afterSelection: Delivery.SelectionPin? = nil
  ) async throws -> StepOutcome {
    try Task.checkCancellation()
    let target = scene.targets.first(where: { $0.id == action.id })
    let unnamed = action.id.flatMap { scene.isUnnamedNumber($0) ? $0 : nil }
    let label: String
    if let unnamed {
      guard !lab, !remote, !inferred, scene.numberedSelection == unnamed else {
        throw Problem("没有名称的按钮只能在显示编号后手动指定。")
      }
      if case .click = action {
        label = "点击无名按钮 \(unnamed) 号"
      } else {
        label = "指向无名按钮 \(unnamed) 号"
      }
    } else {
      label = action.title(scene.targets)
    }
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
    if !lab && drive && scene.pid != NSWorkspace.shared.frontmostApplication?.processIdentifier {
      throw Problem("前台应用已变化")
    }
    if showReplyPanel { replyPanel.avoid(position) }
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
    let needsClick =
      forceReview
      || (clicking && unnamed != nil)
      || ViewIntent.needsClickReview(
        action, targets: scene.targets,
        inferred: inferred || remote, navigationAllowed: canNavigate)
    let needsText =
      remote
      && {
        if case .type = action { return true }
        return false
      }()
    let shown = lab || !drive || needsClick || needsText
    if shown && (lab || scene.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier) {
      draw()
    }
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
    var selectionDelivery: Delivery?
    if lab {
      try await protectContinuousTurn()
      route += " · 练习"
      switch action {
      case .click(let i):
        guard let b = labButtons[i], b.window != nil, b.title == target?.name else {
          throw Problem("请回到练习区")
        }
        // Deliver the same AppKit action as a press, without NSButton's blocking animation.
        guard b.sendAction(b.action, to: b.target) else { throw Problem("练习控件未响应") }
        draw(click: true, markPrevious: false)
      case .type(let s): labText = s
      case .scroll(let dy): labCount = max(0, labCount + (dy > 0 ? 1 : -1))
      default: break
      }
    } else if drive {
      if needsClick {
        let prompt = label + (unnamed == nil ? "" : "。请在编号有效期内核对指针位置和操作后果。")
        guard await confirm(prompt) else { throw Problem("已取消点击") }
      }
      if case .type(let literal) = action, remote {
        guard await confirm("输入「" + literal + "」") else { throw Problem("已取消输入") }
      }
      try Task.checkCancellation()
      try await protectContinuousTurn()
      guard command == id, canDrive else { return .stop }
      if let (steps, index, initial) = sequenceReview, needsClick || fence != nil {
        let reviewed = await fresh(scene)
        try Task.checkCancellation()
        try checkSequence(steps, at: index, initial: initial, current: reviewed)
        guard command == id, canDrive, let original = scene.window, let now = reviewed.window,
          CFEqual(original, now),
          let next = try steps.action(
            at: index, in: reviewed.targets, checked: reviewed.checkedStates),
          let key = next.id, let old = action.id, let prior = scene.refs[old],
          let live = reviewed.refs[key], CFEqual(prior, live)
        else {
          throw Problem("确认期间控件或选项发生变化，已停止。")
        }
      }
      switch action {
      case .open(let bundle):
        draw()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid,
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        else { throw Problem("未找到已安装的应用或前台已切换") }
        let configuration = NSWorkspace.OpenConfiguration()
        let sent = Latency.now()
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard command == id else { return .stop }
        recordFirstDispatch(sent, remote: remote)
        route += " · 启动"
      default:
        markTrial(.proof)
        try namedTrial?.confirm(action, scene: scene)
        // Moving is intent. Pulse only after the OS has acknowledged the
        // attempt. A rejected target must never look like a completed click.
        let delivery: Delivery
        do {
          markTrial(.dispatch)
          delivery = try await Desktop.dispatch(
            action, scene, point: position, afterSelection: afterSelection
          ) {
            draw(markPrevious: !shown)
          }
        } catch let reason as Problem {
          if !remote, !inferred, !needsClick, sequenceReview == nil, previousTarget == nil,
            canDrive, command == id, !Task.isCancelled,
            let suggestion = NumberSelection.suggestion(action, in: scene, error: reason)
          {
            try await validate(suggestion)
            try Task.checkCancellation()
            guard command == id, canDrive else { throw CancellationError() }
            showNumbers(suggestion, suggested: true)
            // The failure and the explicit follow-up are separate turns.
            throw Problem(message)
          }
          throw reason
        }
        if let t = delivery.sent, command == id {
          recordFirstDispatch(
            t, remote: remote, reviewed: needsClick || needsText,
            exercise: practice?.processIdentifier == scene.pid)
          if clicking && !Task.isCancelled { draw(click: true, markPrevious: false) }
        }
        route += " · " + delivery.route
        if delivery.selection != nil { selectionDelivery = delivery }
      }
    } else {
      route += " · 预览"
    }
    guard command == id else { return .stop }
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
    if lab {
      reply("练习区 · " + label + latencyNote, .action)
    } else if !drive {
      reply("将要在\(scene.app)\(label)。仅预览，未发送操作。请打开「允许桌面控制」后重试。", .preview)
    } else if case .point = action {
      reply("已在\(scene.app)\(label)。", .action)
    } else if let selectionReceipt = selectionDelivery?.selection {
      switch selectionReceipt {
      case .verified: message = "已核实\(scene.app)当前编辑区的文字已全部选中。"
      case .alreadySelected: message = "\(scene.app)当前编辑区已经全选，无需重复操作。"
      case .empty: message = "没有从\(scene.app)读到可选文字，未改动选区。"
      case .shortcutOnly: message = "已向\(scene.app)发送全选快捷键，请检查选中范围。"
      }
      reply(message + latencyNote, .action)
    } else {
      reply("已向\(scene.app)发送操作 · " + label + latencyNote, .action)
    }
    if case .key(.selectAll) = action {
      guard selectionDelivery?.selection?.confirmed == true, let pin = selectionDelivery?.pin else {
        return .stop
      }
      return .advance(pin)
    }
    return lab || drive ? .advance(nil) : .stop
  }
  func confirm(_ text: String) async -> Bool {
    reply("请核对后确认 · " + text, .confirmation)
    return await withCheckedContinuation { continuation in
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
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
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

extension Control {
  private func windowIntent(_ kind: WindowOperation, _ app: String?) -> String {
    let name = app ?? "当前应用"
    switch kind {
    case .activate: return "准备打开或切换到\(name)"
    case .focus: return "准备定位\(name)的窗口"
    case .next: return "准备切到\(name)的下一个窗口"
    case .previous: return "准备切到\(name)的上一个窗口"
    case .list: return "正在查找\(name)的窗口"
    case .closeAll: return "准备关闭\(name)的全部普通窗口"
    case .close: return "准备关闭\(name)的一个窗口"
    case .minimize: return "准备最小化\(name)的窗口"
    case .restore: return "准备恢复\(name)的窗口"
    case .zoom: return "准备调整\(name)的窗口大小"
    case .fullscreen: return "准备让\(name)进入全屏"
    }
  }

  private func respond(_ intent: RequestIntent, _ question: String, id: UUID) async throws {
    overlay.clearLabels()
    numbered = nil
    if intent == .applications {
      let names = WindowOwner.running().map(\.name).sorted()
      message = "本机 · 运行中的应用"
      reply(
        names.isEmpty
          ? "暂时没找到其他正在运行的应用。" : "有 \(names.count) 个正在运行的应用，" + names.joined(separator: "、") + "。",
        .answer)
      return
    }
    if intent == .help {
      message = "本机 · 使用帮助"
      let mode =
        canDrive
        ? "现在允许桌面操作，关闭窗口要先确认。"
        : canOpenApps
          ? "现在只能打开或切换应用。管理窗口和控件需要辅助功能。"
          : trusted
            ? "现在仅预览，打开「允许桌面控制」后可执行。"
            : "现在仅预览。可以先开启打开或切换应用。管理窗口和控件需要辅助功能。"
      reply(
        "可以直接问我问题，或说「打开计算器」「在访达里点击下载」「列出 Safari 的窗口」。没有标准控件时，试试「指向屏幕文字 搜索」，这需要屏幕读取权限。按 ⌃⌥Esc 随时停止。"
          + mode, .answer)
      return
    }
    guard allowAnswers else { throw Problem("文字问答已关闭。可在设置中开启，或直接说要操作的应用和动作。") }
    loadPlannerIfNeeded()
    guard let planner else { throw Problem("请在设置中配置推理模型后再提问。") }
    message = "正在回答"
    metric.path = "DeepSeek · 问答"
    reply("正在思考你的问题…", .thinking)
    let start = Latency.now()
    let answer = try await Network.answer(planner, question: question) { [weak self] text in
      await self?.acceptAnswer(text, start: start, id: id)
    }
    try Task.checkCancellation()
    guard command == id, allowAnswers else { return }
    metric.fullPlan = Latency.now() - start
    message = "已回答"
    reply(answer, .answer)
  }

  private func acceptAnswer(_ text: String, start: Double, id: UUID) {
    guard command == id, allowAnswers, answering, !Task.isCancelled else { return }
    if metric.plan == nil {
      metric.plan = Latency.now() - start
      metric.firstReply = Latency.now()
    }
    reply(text, .streaming)
  }

  private func validateAuthority(
    _ id: UUID, fence: CorrectionFence?, ticket: CorrectionFence.Ticket?,
    launchOnly: Bool = false
  ) async throws {
    if let fence, !(try await fence.permits(ticket)) {
      throw Problem("检测到续说或语音边界缺失，停止操作。请按住快捷键一次说完。")
    }
    try Task.checkCancellation()
    guard command == id else { throw CancellationError() }
    if launchOnly {
      guard canOpenApps, !trusted, !AXIsProcessTrusted() else { throw CancellationError() }
    } else {
      guard canDrive, AXIsProcessTrusted() else { throw Problem("需要在系统设置中允许 EMV 使用辅助功能。") }
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == startingPID else {
      throw Problem("操作期间前台应用改变，已停止。")
    }
  }

  private func dashboardWindow(_ pid: pid_t?) async throws -> WindowAnchor<AXUIElement>? {
    guard startingPID == getpid(), let pid, initial?.pid == pid else { return nil }
    guard let pin = await pinned?.value, pin.pid == pid, let window = pin.window else {
      throw Problem("请先切到目标窗口，再提交指令。")
    }
    return WindowAnchor(id: window, title: pin.requiredTitle ?? "")
  }

  private func manage(
    _ kind: WindowOperation, app: String?, title: String?, context: Scene?, drive: Bool, id: UUID,
    fence: CorrectionFence?, ticket: CorrectionFence.Ticket?
  ) async throws {
    numbered = nil
    overlay.clearLabels()
    let background = app == nil && startingPID == getpid()
    if app == nil && context == nil { throw Problem("请说出具体应用名，或切到目标窗口后重试。") }
    let name = app ?? (background || kind == .closeAll ? context?.app : nil)
    let description = windowIntent(kind, app ?? context?.app)
    message = description
    metric.path = "本机 · 窗口"
    let closing = kind == .close || kind == .closeAll
    if !trusted, kind != .activate {
      throw Problem(description + "。请先在系统设置中允许 EMV 使用辅助功能。")
    }
    reply(description + "。", .intent)
    let anchor =
      background && title == nil && ![.activate, .closeAll, .list, .restore].contains(kind)
      ? try await dashboardWindow(context?.pid) : nil
    let plan = try await WindowActions.prepare(
      kind, app: name, title: title, frontPID: context?.pid, anchor: anchor)
    try Task.checkCancellation()
    guard command == id else { return }
    if let utilityTrial, !utilityTrial.accepts(plan) {
      throw Problem("无法确认系统测试应用身份，未启动。")
    }
    if app == nil && plan.pid != context?.pid { throw Problem("目标应用已经变化，请重新指定。") }
    if title == nil, ![.activate, .list, .closeAll, .restore].contains(kind),
      context?.pid == plan.pid, let earlier = await pinned?.value, let first = earlier.window,
      let selected = plan.focusedWindow, !CFEqual(first, selected)
    {
      throw Problem("说话期间该应用已切换窗口，请核对目标后重试。")
    }
    try Task.checkCancellation()
    if kind == .list {
      message = "已检查\(plan.appName)的窗口"
      reply(plan.summary, .answer)
      return
    }
    func draw() {
      guard let rect = plan.targetRect, !rect.isEmpty, let pid = plan.pid,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { return }
      let point = CGPoint(
        x: rect.minX + min(rect.width / 2, 72), y: rect.minY + min(rect.height / 2, 16))
      if showReplyPanel { replyPanel.avoid(point) }
      if metric.pointer == nil { metric.pointer = Latency.now() - metric.origin }
      overlay.move(to: point) { [weak self] in
        guard let self, self.command == id, self.metric.draw == nil else { return }
        self.metric.draw = Latency.now() - self.metric.origin
      }
    }
    let detail = plan.summary + (closing ? "。不会主动退出应用或替你处理保存提示" : "")
    let launchOnly = kind == .activate && !trusted && canOpenApps
    guard drive || launchOnly else {
      draw()
      metric.path += " · 预览"
      message = "仅预览 · 未执行"
      let enable = trusted ? "允许桌面控制" : "打开或切换应用"
      reply(detail + "。当前仅预览，未发送操作。开启「\(enable)」后重试。" + (closing ? "关闭前还会请你确认。" : ""), .preview)
      return
    }
    var confirmed = false
    if plan.requiresConfirmation {
      draw()
      confirmed = await confirm(detail)
      try Task.checkCancellation()
      guard command == id else { return }
      guard confirmed else {
        message = "关闭已取消或超时"
        reply("未关闭\(plan.appName)的任何窗口。", .stopped)
        return
      }
    }
    try await validateAuthority(id, fence: fence, ticket: ticket, launchOnly: launchOnly)
    if !confirmed { draw() }
    let result = try await WindowActions.execute(
      plan, confirmed: confirmed, sourcePID: startingPID,
      allowAXActivation: drive && canDrive && !launchOnly)
    try Task.checkCancellation()
    guard command == id else { return }
    // An accepted final close followed by verified termination has no live
    // window left to inspect. Preserve that distinction in the receipt.
    let finished = result.success || result.finishedByExit
    if let sent = result.sent, finished || result.completed > 0 {
      recordFirstDispatch(sent, reviewed: confirmed)
    }
    problem = !finished
    message = result.message
    reply(result.message + (confirmed ? "" : latencyNote), finished ? .action : .error)
  }

  /// A named app or the previous external app can be addressed while the
  /// dashboard has focus. Preview never raises it. A live switch is itself
  /// an action: check the correction fence before switching and compare the
  /// original AX window with the foreground window before any subsequent input.
  private func resolveTarget(
    _ name: String?, title: String?, context: Scene?, drive: Bool, prepared: WindowActions.Plan?,
    explicitText: String?, needsControls: Bool, id: UUID,
    fence: CorrectionFence?,
    ticket: CorrectionFence.Ticket?
  ) async throws -> Scene {
    guard trusted else { throw Problem("请先在系统设置中允许 EMV 使用辅助功能。") }
    markTrial(.lookup)
    let pid: pid_t
    var focus: WindowActions.Plan?
    if let name {
      let plan: WindowActions.Plan
      // Reuse an early lookup only if execute() will revalidate it before
      // raising another app. Never reuse a partial for a foreground action.
      if drive, let prepared, let ready = prepared.pid, ready != startingPID {
        plan = prepared
        metric.usedWindowRead = true
      } else {
        plan = try await WindowActions.prepare(.focus, app: name, title: title, frontPID: nil)
      }
      guard let owner = plan.pid else { throw Problem("没有找到运行中的指定应用。") }
      pid = owner
      focus = plan
    } else if let context {
      pid = context.pid
    } else {
      throw Problem("请先打开目标应用，或说「在访达里点击下载」来指定目标。")
    }
    guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
      !app.isTerminated, app.activationPolicy == .regular
    else { throw Problem("目标应用已变化。") }
    try Task.checkCancellation()
    guard command == id else { throw CancellationError() }
    var target = Scene.front(app)
    let anchor = title == nil && name == nil ? try await dashboardWindow(pid) : nil
    let original: AXUIElement
    if let focus, let name {
      original = try focus.controlWindow(app: name, title: title, front: startingPID)
      if let exact = focus.controlTitle, !exact.isEmpty { target.requiredTitle = exact }
    } else {
      guard title == nil else { throw Problem("请明确指定文档所属应用。") }
      // Resolving the last document and preparing to raise it can use one
      // snapshot. execute() still reads the complete window set again.
      if drive && pid != startingPID {
        let plan = try await WindowActions.prepare(
          .focus, app: target.app, title: nil, frontPID: nil, anchor: anchor)
        guard plan.pid == pid else { throw Problem("默认目标应用已变化，请重新发出指令。") }
        original = try plan.controlWindow(
          app: target.app, title: nil, front: startingPID, anchor: anchor)
        focus = plan
      } else {
        original = try await WindowActions.actionWindow(pid: pid, anchor: anchor)
      }
      if let anchor, !anchor.title.isEmpty { target.requiredTitle = anchor.title }
    }
    try Task.checkCancellation()
    if title == nil, initial?.pid == pid, let pin = await pinned?.value, pin.pid == pid,
      let earlier = pin.window, !CFEqual(original, earlier)
    {
      throw Problem("目标窗口已变化，请重新发出指令。")
    }
    if drive && (pid != startingPID || title != nil) {
      guard let activation = focus, activation.pid == pid, let expected = activation.targetWindow,
        CFEqual(expected, original)
      else { throw Problem("目标窗口不再唯一，请切到相应窗口重试。") }
      markTrial(.selected)
      try namedTrial?.validate(pid: pid, window: original)
      try await validateAuthority(id, fence: fence, ticket: ticket)
      markTrial(.feedback)
      reply("正在切到\(target.app)，接下来会核对目标窗口。", .intent)
      markTrial(.preflight)
      let result = try await WindowActions.execute(
        activation, confirmed: false, sourcePID: startingPID,
        allowAXActivation: drive && canDrive)
      try Task.checkCancellation()
      guard command == id, canDrive else { throw CancellationError() }
      if namedTrial != nil && result.sent != nil { trialFocusReads = result.focusReads }
      guard result.success else { throw Problem(result.message) }
      markTrial(.focused)
      if let sent = result.sent {
        metric.switched = true
        recordFirstDispatch(sent)
        // Retain the verified focus plan only for an explicit keypad sequence.
        // The plan alone never authorizes an input or a main-window fallback.
        if needsControls, result.focusReads.both > 0, target.bundle == "com.apple.calculator",
          startingPID.map({ $0 > 0 && $0 != pid }) == true,
          activation.owner.instance?.isEqual(app) == true, let title = target.requiredTitle,
          !title.isEmpty, title == activation.controlTitle, let rect = activation.targetRect,
          let explicitText,
          ExplicitSequence.missingCalculatorKeys(explicitText, bundle: target.bundle, in: [])
        {
          target.window = original
          target.rect = rect
        }
      }
    }
    let postActivation =
      drive && metric.switched && target.bundle == "com.apple.calculator"
      && startingPID.map({ $0 > 0 && $0 != pid }) == true
    let scene = await fresh(
      target, needsControls: needsControls, activatedCalculator: postActivation ? app : nil)
    markTrial(.scanned)
    try Task.checkCancellation()
    try scene.verifyResolvedWindow(original, owner: app, drive: drive, enabled: canDrive)
    if drive { try await validate(scene) }
    markTrial(.validated)
    return scene
  }
}

extension Control {
  // Same finalization, intent, feedback and dispatch as the application.
  // No rehearsal of arbitrary actions from files, even for an authorized owner.
  func prepareWorkflow(editor: Bool, fence: CorrectionFence?, answering: Bool) {
    stop(silent: true)
    utilityTrial = nil
    refresh()
    prepare(false, observe: editor)
    live = fence != nil
    liveFence = fence
    if answering {
      loadPlannerIfNeeded()
      Network.warmPlanner(planner)
    }
  }
  func submitWorkflow(
    _ text: String, acoustic: Double, pid: pid_t?, utility: TestUtility? = nil
  ) -> Bool {
    let intent = RequestRouter.classify(text)
    if let pid {
      guard startingPID == pid, initial?.pid == pid, initial?.bundle == "com.apple.TextEdit",
        canDrive, case .desktop(let phrase, nil, nil) = intent,
        case .key(let key) = try? Router.route(phrase), [.selectAll, .top, .bottom].contains(key)
      else { return false }
    } else if let utility {
      guard TestUtility(intent) == utility, canDrive || canOpenApps else { return false }
      utilityTrial = utility
    } else if intent != .answer {
      return false
    }
    acousticTail = acoustic
    submit(text, byVoice: true)
    return true
  }

  // The proof can be constructed only by WorkflowTrial for its private file.
  // The fixed action is classified before any partial or final reaches EMV.
  func submitNamedTrial(_ proof: EditorProof, source: NSRunningApplication, early: Bool)
    async throws -> Double
  {
    guard TestUtility.calculator.matches(source), NSWorkspace.shared.frontmostApplication == source
    else {
      throw Problem("验证起点已变化。")
    }
    prepareWorkflow(editor: false, fence: nil, answering: false)
    let words = "在文本编辑的「\(proof.title)」窗口里，" + proof.phrase
    let intent = RequestRouter.classify(words)
    guard intent == .desktop(proof.phrase, app: "文本编辑", title: proof.title),
      try Router.route(proof.phrase) == .key(proof.key),
      [.selectAll, .top, .bottom].contains(proof.key),
      startingPID == source.processIdentifier, trusted, canDrive
    else { throw Problem("固定指令或前台验证失败。") }
    namedTrial = proof
    trialFocusReads = nil
    trialMilestones.removeAll(keepingCapacity: true)
    defer { namedTrial = nil }
    let begin = Latency.now()
    if early {
      draft(words)
      try await Task.sleep(for: .milliseconds(300))
    }
    guard NSWorkspace.shared.frontmostApplication == source, !invalidated, canDrive else {
      throw Problem("桌面已变化，停止验证。")
    }
    let lead = Latency.now() - begin
    submit(words, byVoice: true)
    await waitForWorkflow()
    return lead
  }
  func waitForWorkflow() async { await motionTask?.value }
}
