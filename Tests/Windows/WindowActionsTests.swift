import ApplicationServices
import Foundation
import VoiceCore

/// No Accessibility calls, app launches, real process lookup, or event posting.
/// Synthetic windows have integer identities, including across title changes.
private final class Simulation: WindowDriver {
  typealias ID = Int
  typealias Item = ManagedWindow<ID>
  typealias Plan = WindowPlan<ID>

  static let chrome = WindowOwner(
    pid: 71, name: "Google Chrome", bundle: "com.google.Chrome", url: nil,
    launch: Date(timeIntervalSince1970: 1000))
  static let other = WindowOwner(
    pid: 72, name: "Super Editor", bundle: "local.test.editor",
    url: URL(fileURLWithPath: "/Applications/Editor.app"), launch: nil)
  static let offline = WindowOwner(
    pid: nil, name: "离线工具", bundle: "local.test.offline",
    url: URL(fileURLWithPath: "/Applications/Tool.app"), launch: nil)

  static func item(_ id: ID, _ name: String) -> Item {
    Item(
      id: id, title: name, frame: CGRect(x: id * 10, y: 5, width: 80, height: 100),
      minimized: false, fullscreen: false)
  }

  var running = [chrome, other]
  var front: pid_t? = other.pid
  var state = WindowSnapshot(
    items: [item(1, "Alpha"), item(2, "Beta"), item(3, "Gamma")], focused: 1)
  var events: [ID] = []
  var launches = 0
  var reads = 0
  var buttonReads: [ID] = []
  var duringButtonRead: ((Simulation, ID) throws -> Void)?
  var duringRead: ((Simulation) -> Void)?
  var beforeSend: ((Simulation) -> Void)?
  var betweenSends: ((Simulation) -> Void)?
  var afterSend: ((Simulation) throws -> Void)?
  var denyRead = false
  var transientReads = 0
  var ineffective = false
  var preflightBlocked = false
  var activeOwner: WindowOwner?
  var terminated: WindowOwner?
  var exitReads = 0
  var onExitRead: ((Simulation) -> Void)?

  func isCurrent(_ owner: WindowOwner) -> Bool { running.contains(owner) }
  func exitObservation(_ owner: WindowOwner) -> WindowExitObservation {
    exitReads += 1
    onExitRead?(self)
    guard !denyRead else { return .permissionDenied }
    guard terminated == owner else { return .unavailable }
    if running.contains(where: {
      owner.couldReplace(pid: $0.pid, name: $0.name, bundle: $0.bundle, url: $0.url)
    }) {
      return .replacement
    }
    return .terminated
  }

  func terminateTarget() {
    terminated = activeOwner
    running.removeAll { $0 == terminated }
  }

  func installed(named name: String) throws -> WindowOwner? {
    try WindowOwner.match(name, among: [Self.offline])
  }

  func snapshot(_ owner: WindowOwner) throws -> WindowSnapshot<ID> {
    reads += 1
    duringRead?(self)
    if denyRead { throw Problem("模拟无权限") }
    if transientReads > 0 {
      transientReads -= 1
      throw WindowReadInProgress()
    }
    return state
  }

  func prepareButton(_ kind: WindowOperation, to item: Item, in owner: WindowOwner) throws
    -> WindowButtonPress
  {
    buttonReads.append(item.id)
    try duringButtonRead?(self, item.id)
    return { try self.send(kind, to: item, in: owner, markSent: $0) }
  }

  private func beginMutation(_ markSent: () throws -> Void) throws {
    beforeSend?(self)
    try markSent()
    if let betweenSends {
      betweenSends(self)
      try markSent()
    }
  }

  func activate(_ owner: WindowOwner, markSent: () throws -> Void) async throws -> pid_t {
    try beginMutation(markSent)
    launches += 1
    let destination = owner.pid ?? 73
    front = destination
    activeOwner = owner
    try afterSend?(self)
    return destination
  }

  func send(
    _ kind: WindowOperation, to item: Item, in owner: WindowOwner, markSent: () throws -> Void
  ) throws {
    guard !preflightBlocked else { throw Problem("模拟目标按钮已禁用") }
    guard let index = state.items.firstIndex(where: { $0.id == item.id }) else {
      throw Problem("没有目标身份")
    }
    try beginMutation(markSent)
    events.append(item.id)
    activeOwner = owner
    if !ineffective {
      switch kind {
      case .close, .closeAll: state.items.remove(at: index)
      case .focus, .next, .previous:
        front = owner.pid
        state.items[index].minimized = false
        state.focused = item.id
        state.items.insert(state.items.remove(at: index), at: 0)  // Simulate AX recency ordering.
      case .minimize: state.items[index].minimized = true
      case .restore:
        state.items[index].minimized = false
        state.items[index].fullscreen = false
      case .fullscreen: state.items[index].fullscreen = true
      case .zoom: state.items[index].frame?.size.width = 160
      case .list, .activate: fatalError("unexpected window event")
      }
    }
    try afterSend?(self)
  }

  func prepare(_ kind: WindowOperation, app: String? = "Chrome", title: String? = nil) throws
    -> Plan
  {
    try Plan.prepare(kind, app: app, title: title, frontPID: front, using: self)
  }

  func execute(_ plan: Plan, confirmed: Bool = false, sourcePID: pid_t? = nil) async throws
    -> WindowActions.Result
  {
    try await plan.execute(confirmed: confirmed, using: self, sourcePID: sourcePID, verifyMS: 0)
  }
}

/// Only value-level AX status codes are used here. No native objects, trust
/// checks, processes or observers are involved in the activation trace.
private final class ActivationTrace {
  var events = [String]()
  var current = true
  var trusted = true
  var writable = true
  var moved = false
  var status = AXError.success
  var nativeAccepted = true
  var onProbe: ((ActivationTrace) throws -> Void)?

  func run(_ policy: WindowActivation) throws -> WindowActivation.Delivery {
    try policy.request(
      targetPID: 71, hostPID: 70, current: { self.current },
      trusted: {
        self.events.append("trust")
        return self.trusted
      },
      prepareAX: {
        self.events.append("probe")
        try self.onProbe?(self)
        guard self.writable else { return nil }
        return {
          self.events.append("ax")
          return self.status
        }
      },
      markSent: {
        guard !self.moved else { throw Problem("模拟前台变动") }
        self.events.append("stamp")
      },
      native: {
        self.events.append("native")
        return self.nativeAccepted
      })
  }
}

private final class Suite {
  var count = 0

  func check(_ ok: Bool, _ context: String, line: UInt = #line) {
    guard ok else { fatalError("L\(line) \(context)") }
    count += 1
  }

  func rejects(_ context: String, _ run: () async throws -> Void) async throws {
    do {
      try await run()
      fatalError(context)
    } catch is Problem {
      count += 1
    }
  }

  @MainActor func speechReadAhead() async throws {
    for dashboard in [true, false] {
      for phrase in ["解释一下窗户为什么结露", "你能做什么", "别动", "列出所有应用"] {
        check(
          InitialRead.forTyped(
            RequestRouter.classify(phrase), dashboard: dashboard, forcePlanner: false)
            == .none, "no AX request for \(phrase)")
      }
      for phrase in [
        "在计算器里点击数字七", "最小化当前窗口", "在文本编辑里跳转到文档末尾", "指向屏幕文字「本机示例」",
        "全选", "回到文首", "向下滚动", "点击 3 号", "输入 EMV",
        "显示编号", "显示数字", "编号", "show numbers",
      ] {
        check(
          InitialRead.forTyped(
            RequestRouter.classify(phrase), dashboard: dashboard, forcePlanner: false)
            == .window, "pin without a redundant control scan for \(phrase)")
      }
      for phrase in ["点击增加", "点击等号", "点一下搜索"] {
        check(
          InitialRead.forTyped(
            RequestRouter.classify(phrase), dashboard: dashboard, forcePlanner: false)
            == (dashboard ? .window : .controls), "target needs exactly one scan for \(phrase)")
      }
    }
    check(
      InitialRead.forTyped(.desktop("全选"), dashboard: false, forcePlanner: true) == .controls,
      "explicit planner still needs the UI")
    let state = EarlyWindow<Simulation.Plan>()
    let original = RequestRouter.classify("在 Chrome 的「Beta」窗口里，点击")
    let corrected = RequestRouter.classify("在 Chrome 的「Beta」窗口里，点击刷新。")
    let other = RequestRouter.classify("在 Chrome 的「Gamma」窗口里点击刷新")
    let sim = Simulation()
    var ready = 0
    func read(_ key: SpokenWindow) throws -> Simulation.Plan {
      defer { ready += 1 }
      return try sim.prepare(.focus, app: key.app, title: key.title)
    }
    func waitFor(_ n: Int) async {
      for _ in 0..<500 where ready < n { await Task.yield() }
      check(ready == n, "read happened once")
    }
    for phrase in ["全选", "跳到文档末尾", "跳到文档开头", "跳转到文档开头", "跳转到文档末尾"] {
      let input = "在文本编辑的「EMV-verification-E9A4BCD2」窗口里，" + phrase
      let intent = RequestRouter.classify(input)
      check(SpokenWindow(intent)?.app == "文本编辑", "fixed named editor scope")
      check(SpokenWindow(intent)?.title == "EMV-verification-E9A4BCD2", "fixed named editor title")
    }
    let named = SpokenWindow(original)
    check(named?.app == "Chrome" && named?.title == "Beta", "recognize partial named document")
    for phrase in [
      "只看未读", "停止", "在 Chrome 里点击屏幕文字保存", "在访达里点击删除", "在访达里指向密码",
      "切换到计算器", "在文本编辑里输入 Hello", "关闭 Chrome 的全部窗口", "在访达里点击下载，然后点击照片",
      "为什么打不开计算器", "在 Chrome 里，先别点击刷新", "点击下一页",
    ] {
      let intent = RequestRouter.classify(phrase)
      state.offer(intent, now: 15, read: read)
      check(state.reads == 0, "ineligible partial \(phrase)")
    }
    state.offer(original, now: 30, read: read)
    state.offer(corrected, now: 45, read: read)
    await waitFor(1)
    check(state.reads == 1 && sim.events.isEmpty && sim.launches == 0, "partial is read only")
    guard let plan = state.take(corrected, now: 779.99) else {
      fatalError("warm read lost")
    }
    check(state.take(corrected, now: 779.99) == nil, "single use")
    let id = try plan.controlWindow(app: "Chrome", title: "Beta", front: sim.front)
    check(id == 2 && plan.controlTitle == "Beta", "final pins the same document")
    check(
      (try? plan.controlWindow(app: "Other", title: "Beta", front: sim.front)) == nil,
      "changed owner")
    check(
      (try? plan.controlWindow(app: "Chrome", title: "Gamma", front: sim.front)) == nil,
      "changed title")
    let readsBefore = sim.reads
    var readsAtSend = 0
    sim.beforeSend = { readsAtSend = $0.reads - readsBefore }
    let action = try await sim.execute(plan)
    check(action.success && sim.events == [2] && sim.launches == 0, "just one raise on the final")
    check(readsAtSend == 1 && sim.reads - readsBefore == 2, "one fresh preflight and a receipt")
    for (intent, at) in [(other, 51.0), (corrected, 801.0), (corrected, 49.0), (.stop, 51.0)] {
      let n = ready
      state.offer(original, now: 50, read: read)
      await waitFor(n + 1)
      check(state.take(intent, now: at) == nil, "mismatch, timeout, reversed clock or cancellation")
    }
    // A slow lookup returns after cancellation while another lookup is ready.
    var resume: CheckedContinuation<Void, Never>?
    state.offer(original, now: 120) { key in
      await withCheckedContinuation { resume = $0 }
      return try read(key)
    }
    for _ in 0..<500 where resume == nil { await Task.yield() }
    check(resume != nil, "slow read started")
    let oldCount = ready
    state.offer(other, now: 125, read: read)
    await waitFor(oldCount + 1)
    resume?.resume()
    await waitFor(oldCount + 2)
    check(state.take(other, now: 130)?.targetWindow == 3, "ignore late completion")
    state.offer(original, now: 500, read: read)
    check(state.take(corrected, now: 500) == nil, "never wait for an unfinished partial")
    for i in 0..<7 {
      state.offer(i.isMultiple(of: 2) ? original : other, now: Double(i), read: read)
    }
    check(state.reads == 3, "at most three attempts per utterance")
    state.reset()
    check(state.reads == 0 && state.take(original, now: 7) == nil, "turn isolation")

    for change: (Simulation) -> Void in [
      { $0.running.append(Simulation.chrome) },
      { $0.state.items[0] = Simulation.item(1, "Late rewrite") },
      { $0.state.modal = true },
      { $0.state.items[0].minimized = true },
      { $0.denyRead = true },
      { $0.running.removeAll() },
    ] {
      let moved = Simulation()
      moved.state.items = [Simulation.item(1, "Demo")]
      let early = try moved.prepare(.focus)
      check(
        try early.controlWindow(app: "Chrome", title: nil, front: moved.front) == 1, "unique target"
      )
      change(moved)
      do { _ = try await moved.execute(early) } catch is Problem {}
      check(moved.events.isEmpty && moved.launches == 0, "recheck before raising stale window")
    }
    let mini = Simulation()
    mini.state.items = [Simulation.item(1, "Demo")]
    mini.state.items[0].minimized = true
    let invalid = try mini.prepare(.focus)
    check(
      (try? invalid.controlWindow(app: "Chrome", title: nil, front: mini.front)) == nil,
      "no implicit restore")
    check(sim.events == [2], "no extra activity from stale lookups")
  }

  func names() async throws {
    let sim = Simulation()
    for name in [" Chrome ", "Ｇｏｏｇｌｅ Ｃｈｒｏｍｅ", "谷歌浏览器", "Google Chrome.app", "COM.GOOGLE.CHROME"] {
      check(try sim.prepare(.list, app: name).pid == 71, "alias \(name)")
    }
    for name in ["Super Editor", "Editor", "local.test.editor"] {
      check(try sim.prepare(.list, app: name).pid == 72, "arbitrary app \(name)")
    }
    for name in ["", "Chr", "Google", "浏览器", "/Applications/Fake.app", "https://example.invalid"] {
      try await rejects("unsafe name \(name)") { _ = try sim.prepare(.activate, app: name) }
    }
    let impostor = WindowOwner(
      pid: 99, name: "Chrome", bundle: "org.unrelated", url: nil, launch: nil)
    sim.running = [impostor]
    try await rejects("wrong bundle") { _ = try sim.prepare(.list) }
    sim.running = [
      .init(pid: 99, name: "Chrome", bundle: "com.google.Chrome", url: nil, launch: nil),
      Simulation.chrome,
    ]
    try await rejects("duplicate bundle") { _ = try sim.prepare(.list) }
    check(sim.events.isEmpty && sim.launches == 0, "no implicit focus or launch")
  }

  func closeBatch() async throws {
    let sim = Simulation()
    let request = RequestRouter.classify("现在把我的 Chrome 窗口都关掉。")
    guard case .window(let kind, let app, let title) = request, kind == .closeAll else {
      fatalError("screenshot utterance did not route to closeAll")
    }
    let plan = try sim.prepare(kind, app: app, title: title)
    check(plan.requiresConfirmation && plan.count == 3 && plan.pid == 71, "close scope")
    check(
      plan.summary.contains("3") && plan.summary.contains("Google Chrome"), "confirmation summary")
    check(plan.targetRect == sim.state.items[0].frame, "pointer target")
    try await rejects("unconfirmed close") { _ = try await sim.execute(plan) }
    check(sim.events.isEmpty && sim.front == 72, "confirmation is read-only")
    sim.state.items.reverse()
    let start = Latency.now()
    let result = try await sim.execute(plan, confirmed: true)
    check(result.success && result.completed == 3 && result.total == 3, "verified batch")
    check(
      result.acceptedCloseRequests == 3 && !result.observedTermination && !result.finishedByExit
        && sim.exitReads == 0, "verified by window IDs without an exit inference")
    check(
      (result.sent ?? 0) >= start && (result.sent ?? 0) <= Latency.now(), "first event timestamp")
    check(sim.events == [1, 2, 3] && sim.activeOwner == Simulation.chrome, "only approved ids")
    check(sim.front == 72 && sim.launches == 0, "no focus stealing")
    try await rejects("replayed confirmation") { _ = try await sim.execute(plan, confirmed: true) }
    try await rejects("all without named app") { _ = try sim.prepare(.closeAll, app: nil) }
    check(sim.events.count == 3, "no extra sends")
  }

  func closeTransition() async throws {
    let pair = WindowOwner(pid: 71, name: "EMVPair", bundle: "test.pair", url: nil, launch: nil)
    func fixture() -> Simulation {
      let sim = Simulation()
      sim.front = pair.pid
      sim.running[0] = pair
      sim.state.items = [Simulation.item(1, "晴天"), Simulation.item(2, "晴天归档")]
      sim.afterSend = { $0.state.focused = $0.state.items.first?.id }
      return sim
    }
    func confirm(_ sim: Simulation, _ ms: Double = 900) async throws -> WindowActions.Result {
      let plan = try sim.prepare(.closeAll, app: pair.name)
      return try await plan.execute(confirmed: true, using: sim, sourcePID: 71, verifyMS: ms)
    }

    // Read 1 selects the pair, read 2 checks the first window, read 3
    // confirms its disappearance. Only read 4 and later may recover here.
    for failing in ["none", "list", "button", "both", "exit"] {
      let sim = fixture()
      let plan = try sim.prepare(.closeAll, app: pair.name)
      sim.duringRead = {
        if $0.reads == 4 && ["list", "both", "exit"].contains(failing) { $0.transientReads = 1 }
      }
      sim.duringButtonRead = {
        if $1 == 2 && $0.buttonReads.count == 2 && ["button", "both"].contains(failing) {
          throw WindowReadInProgress()
        }
      }
      if failing == "exit" {
        sim.afterSend = { if $0.events == [1, 2] { $0.terminateTarget() } }
      }
      try await rejects("unconfirmed pair") { _ = try await sim.execute(plan) }
      check(sim.reads == 1 && sim.buttonReads.isEmpty && sim.events.isEmpty, "no early action")
      let result = try await plan.execute(confirmed: true, using: sim, sourcePID: 71)
      check(sim.events == [1, 2] && result.acceptedCloseRequests == 2, "one press each \(failing)")
      check(!result.interrupted && result.finishedByExit == (failing == "exit"), "exit evidence")
      check(result.completed == (failing == "exit" ? 1 : 2), "do not count exit as AX close")
      if failing == "none" { check(sim.reads == 5 && sim.buttonReads == [1, 2], "fast path") }
      if failing == "list" { check(sim.reads == 6 && result.success, "recover the fourth read") }
      if failing == "button" {
        check(sim.reads == 6 && sim.buttonReads == [1, 2, 2], "full recheck for a stale button")
      }
      try await rejects("one approval consumed") {
        _ = try await sim.execute(plan, confirmed: true)
      }
    }

    // The foreground fixture loses the next AX snapshot five times.
    // In the background the app has no AX focus, returns the reverse order,
    // and stalls twice for the native 120 ms timeout. A fully valid read
    // then takes 60 ms. Neither pattern permits a second press on a window.
    for foreground in [true, false] {
      let sim = fixture()
      let order = foreground ? [1, 2] : [2, 1]
      if !foreground {
        sim.front = 72
        sim.state.items.reverse()
        sim.state.focused = nil
        sim.afterSend = nil
      }
      let misses = foreground ? 5 : 2
      sim.duringRead = {
        if (4..<(4 + misses)).contains($0.reads) {
          if !foreground { Thread.sleep(forTimeInterval: 0.12) }
          $0.transientReads = 1
        } else if !foreground && $0.reads == 4 + misses {
          Thread.sleep(forTimeInterval: 0.06)
        }
      }
      let plan = try sim.prepare(.closeAll, app: pair.name)
      let result = try await plan.execute(confirmed: true, using: sim, sourcePID: sim.front)
      check(result.success && result.acceptedCloseRequests == 2, "recover a busy snapshot")
      check(
        sim.reads == 5 + misses && sim.events == order && sim.buttonReads == order,
        "complete reread, one dispatch per approved window")
    }

    // A newly available read after the old retry limit still has to pass
    // the full policy. In particular, never wait out an observed sheet.
    let sheet = fixture()
    sheet.duringRead = {
      if (4...8).contains($0.reads) { $0.transientReads = 1 }
      $0.state.modal = $0.reads == 9
    }
    let interrupted = try await confirm(sheet)
    check(
      interrupted.interrupted && interrupted.completed == 1 && sheet.reads == 9
        && sheet.events == [1] && sheet.buttonReads == [1], "stop on a late save sheet")

    for stale in [false, true] {
      let sim = fixture()
      sim.duringButtonRead = { _, id in
        if id == 2 { throw WindowReadInProgress(site: .button, invalidated: stale) }
      }
      let result = try await confirm(sim, 0)
      check(
        result.interrupted && result.message.contains("关闭按钮")
          && result.message.contains(stale ? "引用已失效" : "未能读取")
          && !result.message.contains("晴天") && sim.events == [1], "anonymous stage of failure")
    }

    // A successful but late retry is not usable for dispatch.
    let late = fixture()
    late.duringRead = {
      if $0.reads == 4 { $0.transientReads = 1 }
      if $0.reads == 5 { Thread.sleep(forTimeInterval: 0.08) }
    }
    let expired = try await confirm(late, 60)
    check(expired.interrupted && expired.completed == 1 && late.events == [1], "elapsed budget")

    let changes: [(String, (Simulation) -> Void)] = [
      ("sheet", { $0.state.modal = true }),
      ("title", { $0.state.items[0] = Simulation.item(2, "新文档") }),
      ("identity", { $0.state.items[0] = Simulation.item(7, "晴天归档") }),
      ("extra", { $0.state.items.append(Simulation.item(3, "其他窗口")) }),
      ("disabled", { $0.state.items[0].closable = false }),
      ("permission", { $0.denyRead = true }),
      ("exit", { $0.terminateTarget() }),
      (
        "replacement",
        {
          $0.running[0] = WindowOwner(
            pid: 71, name: "EMVPair", bundle: pair.bundle, url: nil, launch: Date())
        }
      ),
      ("other front", { $0.front = 72 }),
      ("missing front", { $0.front = nil }),
    ]
    for (scenario, change) in changes {
      let sim = fixture()
      sim.duringButtonRead = {
        if $1 == 2 && $0.buttonReads.count == 2 {
          change($0)
          throw WindowReadInProgress()
        }
      }
      let result = try await confirm(sim)
      check(
        result.interrupted && result.completed == 1 && result.acceptedCloseRequests == 1
          && !result.observedTermination && sim.exitReads == 0, "stop on \(scenario)")
      check(sim.events == [1] && sim.buttonReads == [1, 2], "changed scope \(scenario)")
    }
    for ms in [0.0, 900.0] {
      let sim = fixture()
      sim.duringRead = { if $0.reads >= 4 { $0.transientReads = 1 } }
      let result = try await confirm(sim, ms)
      check(sim.events == [1] && result.interrupted && result.completed == 1, "bounded retries")
      check(ms == 0 ? sim.reads == 4 : (5...10).contains(sim.reads), "bounded read count")
    }
    let first = fixture()
    first.duringRead = { if $0.reads == 2 { $0.transientReads = 1 } }
    do {
      _ = try await confirm(first)
      fatalError("retries cannot start before a verified close")
    } catch is WindowReadInProgress {
      check(first.reads == 2 && first.events.isEmpty, "first close still fails closed")
    }
    let rejected = fixture()
    rejected.duringButtonRead = { _, id in if id == 2 { throw Problem("按钮不可用") } }
    let rejectedResult = try await confirm(rejected)
    check(
      rejectedResult.interrupted && rejected.buttonReads == [1, 2] && rejected.events == [1],
      "a permanent button failure never retries")
    let attempted = fixture()
    attempted.afterSend = { if $0.events.count == 2 { throw WindowReadInProgress() } }
    let unknown = try await confirm(attempted)
    check(
      unknown.interrupted && unknown.completed == 1 && unknown.acceptedCloseRequests == 1
        && attempted.events == [1, 2] && attempted.buttonReads == [1, 2] && attempted.reads == 4,
      "same error after dispatch is not a retryable observation")
    let stopped = try await Task {
      let sim = fixture()
      sim.duringRead = {
        if $0.reads == 4 {
          $0.transientReads = 1
          withUnsafeCurrentTask { $0?.cancel() }
        }
      }
      do { _ = try await confirm(sim) } catch is CancellationError {
        return sim.events == [1] && sim.reads == 4
      }
      return false
    }.value
    check(stopped, "cancel during transition")
  }

  func closeExit() async throws {
    let request = RequestRouter.classify("现在把我的 EMVLocalPanel 窗口都关掉。")
    guard case .window(.closeAll, let app?, nil) = request else { fatalError("local panel scope") }
    let panel = WindowOwner(
      pid: 91, name: "EMVLocalPanel", bundle: "local.test.panel",
      url: URL(fileURLWithPath: "/Applications/TestPanel.app"), launch: nil)
    func fixture(_ n: Int = 1) -> Simulation {
      let sim = Simulation()
      sim.running[0] = panel
      sim.state.items = Array(sim.state.items.prefix(n))
      return sim
    }
    for kind in [WindowOperation.close, .closeAll] {
      let sim = fixture()
      let plan = try sim.prepare(kind, app: app)
      sim.afterSend = { $0.terminateTarget() }
      try await rejects("unconfirmed last window") { _ = try await sim.execute(plan) }
      check(sim.events.isEmpty && sim.exitReads == 0 && sim.isCurrent(panel), "preview only")
      let result = try await sim.execute(plan, confirmed: true)
      check(result.finishedByExit && result.observedTermination && !result.interrupted, "last exit")
      check(!result.success && result.completed == 0 && result.total == 1, "no AX readback")
      check(result.acceptedCloseRequests == 1 && result.sent != nil, "dispatch was accepted")
      check(
        result.message.contains("已发送关闭请求") && result.message.contains("原应用已退出")
          && !result.message.contains("已核实关闭") && !result.message.contains("0/1"),
        "neutral last-window receipt")
      try await rejects("replayed exit") { _ = try await sim.execute(plan, confirmed: true) }
      check(sim.events == [1] && sim.exitReads == 1, "no retry after exit")
    }
    for step in 1...3 {
      let sim = fixture(3)
      sim.afterSend = { if $0.events.count == step { $0.terminateTarget() } }
      let result = try await sim.execute(sim.prepare(.closeAll, app: app), confirmed: true)
      check(result.completed == step - 1 && result.acceptedCloseRequests == step, "partial counts")
      check(!result.success && result.observedTermination && result.total == 3, "no inferred close")
      check(result.interrupted == (step < 3) && result.finishedByExit == (step == 3), "exit scope")
      check(sim.events == Array(1...step) && sim.exitReads == 1, "do not continue after exit")
    }
    let single = fixture(2)
    single.afterSend = { $0.terminateTarget() }
    let partial = try await single.execute(
      single.prepare(.close, app: app, title: "Alpha"), confirmed: true)
    check(
      partial.total == 1 && partial.observedTermination && partial.interrupted
        && !partial.finishedByExit && single.events == [1], "named window with others remaining")

    for replacement in [
      WindowOwner(pid: 91, name: "Elsewhere", bundle: nil, url: nil, launch: Date()),
      WindowOwner(pid: 92, name: "Other", bundle: "LOCAL.TEST.PANEL", url: nil, launch: nil),
      WindowOwner(pid: 93, name: "Other", bundle: nil, url: panel.url, launch: nil),
      WindowOwner(pid: 94, name: "EMV Local Panel.app", bundle: nil, url: nil, launch: nil),
    ] {
      let sim = fixture()
      sim.afterSend = {
        $0.terminateTarget()
        $0.running.append(replacement)
      }
      let result = try await sim.execute(sim.prepare(.closeAll, app: app), confirmed: true)
      check(
        result.interrupted && !result.finishedByExit && !result.observedTermination, "successor")
      check(result.completed == 0 && result.message.contains("变化") && sim.events == [1], "no retry")
    }

    for mode in ["missing", "denied", "sendError", "readError", "midRead", "modal", "transient"] {
      let sim = fixture()
      sim.afterSend = { s in
        switch mode {
        case "missing": s.running.removeFirst()  // Absence alone is not proof of termination.
        case "denied":
          s.terminateTarget()
          s.denyRead = true
        case "sendError":
          s.terminateTarget()
          throw Problem("模拟 AXPress 失败")
        default:
          s.duringRead = {
            $0.terminateTarget()
            $0.denyRead = mode == "readError"
            $0.state.modal = mode == "modal"
            $0.transientReads = mode == "transient" ? 1 : 0
          }
        }
      }
      let plan = try sim.prepare(.closeAll, app: app)
      let result = try await plan.execute(confirmed: true, using: sim, verifyMS: 300)
      let neutral = mode == "midRead" || mode == "transient"
      check(
        result.finishedByExit == neutral && result.interrupted != neutral, "exit evidence \(mode)")
      check(
        result.completed == 0 && !result.success && result.sent != nil && sim.events == [1],
        "never fabricate a readback or retry \(mode)")
      check(result.acceptedCloseRequests == (mode == "sendError" ? 0 : 1), "acceptance \(mode)")
      if mode == "sendError" || mode == "readError" || mode == "modal" {
        check(sim.exitReads == 0, "do not override AX failure or modal \(mode)")
      }
      if mode == "denied" { check(result.message.contains("权限"), "preserve permission issue") }
    }
    let minimize = fixture()
    minimize.afterSend = { $0.terminateTarget() }
    let lost = try await minimize.execute(minimize.prepare(.minimize, app: app))
    check(
      lost.interrupted && !lost.finishedByExit && lost.acceptedCloseRequests == 0
        && minimize.exitReads == 0, "do not extend exit handling to unrelated operations")

    for relaunched in [false, true] {
      let sim = fixture()
      sim.afterSend = { $0.running.removeFirst() }
      sim.onExitRead = {
        guard $0.exitReads == 2 else { return }
        $0.terminateTarget()
        if relaunched {
          $0.running.append(
            WindowOwner(pid: 95, name: panel.name, bundle: nil, url: nil, launch: nil))
        }
      }
      let plan = try sim.prepare(.closeAll, app: app)
      let result = try await plan.execute(confirmed: true, using: sim, verifyMS: 300)
      check(result.finishedByExit != relaunched && result.interrupted == relaunched, "delayed exit")
      check(sim.events == [1] && sim.exitReads == 2, "only retry missing lifecycle evidence")
    }
  }

  func stalePlan() async throws {
    let changes: [(Simulation) -> Void] = [
      { $0.state.items.append(Simulation.item(4, "Delta")) },
      { $0.state.items.removeLast() },
      { $0.state.items[0] = Simulation.item(8, "Alpha") },
      { $0.state.items[1] = Simulation.item(2, "new document") },
      { $0.state.modal = true },
      { $0.state.items[0].closable = false },
      { $0.state.items[2].closable = false },
      { $0.state.items[2] = $0.state.items[0] },
      {
        $0.running.append(
          WindowOwner(
            pid: 104, name: "Google Chrome", bundle: "com.google.Chrome",
            url: nil, launch: nil))
      },
      { $0.running.removeFirst() },
      {
        $0.running[0] = WindowOwner(
          pid: 71, name: "Google Chrome", bundle: "com.google.Chrome",
          url: nil, launch: Date(timeIntervalSince1970: 2000))
      },
      { $0.denyRead = true },
      { $0.preflightBlocked = true },
    ]
    for (i, change) in changes.enumerated() {
      let sim = Simulation()
      let plan = try sim.prepare(.closeAll)
      change(sim)
      try await rejects("stale scope \(i)") { _ = try await sim.execute(plan, confirmed: true) }
      check(sim.events.isEmpty, "stale scope caused no events \(i)")
    }
    let sim = Simulation()
    sim.state.items[2].closable = false
    try await rejects("unclosable group") { _ = try sim.prepare(.closeAll) }
    sim.state.items[2] = sim.state.items[1]
    try await rejects("duplicates") { _ = try sim.prepare(.closeAll) }
    sim.state.items.removeAll()
    try await rejects("no windows") { _ = try sim.prepare(.closeAll) }
    check(try sim.prepare(.list).count == 0, "empty list")
  }

  func interrupted() async throws {
    let sim = Simulation()
    sim.afterSend = { $0.state.items.append(Simulation.item(5, "unexpected")) }
    let changed = try await sim.execute(sim.prepare(.closeAll), confirmed: true)
    check(!changed.success && changed.completed == 1 && sim.events == [1], "new windows stop batch")
    check(changed.message.contains("1/3"), "partial progress")
    let one = Simulation()
    one.afterSend = { $0.state.items.append(Simulation.item(4, "new window")) }
    let replaced = try await one.execute(one.prepare(.close, title: "Alpha"), confirmed: true)
    check(!replaced.success && replaced.completed == 1 && one.events == [1], "last window replaced")
    for mode in 0...3 {
      let blocked = Simulation()
      blocked.afterSend = { s in
        switch mode {
        case 0: s.state.modal = true
        case 1: s.ineffective = true
        case 2: s.running.removeFirst()
        default: throw Problem("模拟 AX 结果不明")
        }
      }
      let receipt = try await blocked.execute(blocked.prepare(.closeAll), confirmed: true)
      check(!receipt.success && receipt.sent != nil, "interruption \(mode)")
      check(blocked.events == (mode == 1 ? [1, 2] : [1]), "no retry \(mode)")
    }
    let delayed = Simulation()
    delayed.afterSend = { $0.transientReads = 1 }
    let plan = try delayed.prepare(.close, title: "Beta")
    let receipt = try await plan.execute(confirmed: true, using: delayed, verifyMS: 300)
    check(receipt.success && delayed.events == [2], "retry read without resending close")
    let dialog = Simulation()
    dialog.afterSend = { $0.state.modal = true }
    let uncertain = try await dialog.execute(dialog.prepare(.close, title: "Beta"), confirmed: true)
    check(
      !uncertain.success && uncertain.completed == 0 && uncertain.message.contains("对话框"),
      "modal after disappearance")
    let cancel = Simulation()
    cancel.afterSend = { _ in throw CancellationError() }
    do {
      _ = try await cancel.execute(cancel.prepare(.closeAll), confirmed: true)
      fatalError("cancellation swallowed")
    } catch is CancellationError {
      check(cancel.events == [1], "cancellation stops batch")
    }
  }

  func minimizedDocument() async throws {
    let sim = Simulation()
    sim.state.items = [Simulation.item(1, "Alpha")]
    sim.afterSend = {
      $0.state.focused = nil
      $0.state.items[0].restoreOnly = true
      $0.state.items[0].closable = false
    }
    check(try await sim.execute(sim.prepare(.minimize)).success, "same ID is now minimized")
    let list = try sim.prepare(.list)
    check(list.count == 1 && list.summary.contains("已最小化"), "list the minimized window")
    for kind: WindowOperation in [
      .close, .closeAll, .focus, .next, .previous, .zoom, .fullscreen, .minimize,
    ] {
      try await rejects("minimized auxiliary \(kind)") { _ = try sim.prepare(kind) }
    }
    try await rejects("cannot target minimized dialog by name") {
      _ = try sim.prepare(.focus, title: "Alpha")
    }
    try await rejects("cannot click minimized dialog") {
      _ = try sim.state.actionWindow(title: "Alpha", foreground: false)
    }
    let before = sim.state
    let stale = try sim.prepare(.restore)
    sim.state.items[0].restoreOnly = false
    try await rejects("role changed before restore") { _ = try await sim.execute(stale) }
    sim.state = before
    var other = Simulation.item(2, "Beta")
    other.minimized = true
    sim.state.items.append(other)
    try await rejects("two possible minimized windows") { _ = try sim.prepare(.restore) }
    try await rejects("do not mix a minimized dialog into close all") {
      _ = try sim.prepare(.closeAll)
    }
    check(sim.events == [1], "no other mutation")
    sim.afterSend = {
      $0.state.items[0].restoreOnly = false
      $0.state.items[0].closable = true
    }
    check(try await sim.execute(sim.prepare(.restore, title: "Alpha")).success, "restore by title")
    check(
      sim.state.items[0].minimized == false && sim.state.items[1].minimized == true,
      "restore targets the original window")
    sim.state = before
    sim.afterSend = nil
    check(
      try await sim.execute(sim.prepare(.restore)).success == false,
      "needs ordinary document role after restore")
  }

  func pendingActivation() async throws {
    for scenario in ["ok", "unfocused", "main-only", "title", "wrong-window", "other-app", "sheet"]
    {
      let sim = Simulation()
      sim.afterSend = {
        switch scenario {
        case "unfocused": $0.state.focused = nil
        case "main-only": $0.state.mainOnly = true
        case "title": $0.state.items[0] = Simulation.item(2, "Replaced")
        case "wrong-window": $0.state.focused = 3
        case "other-app": $0.front = 72
        case "sheet": $0.state.modal = true
        default: break
        }
        throw WindowRaisePending()
      }
      let result = try await sim.execute(sim.prepare(.focus, title: "Beta"))
      check(result.success == (scenario == "ok"), "AXRaise needs actual focus \(scenario)")
      check(sim.events == [2], "no retry on \(scenario)")
      let reads = result.focusReads
      check(reads.both == (scenario == "ok" ? 1 : 0), "do not merge separate focus receipts")
      if scenario == "other-app" {
        check(reads.focusTarget == 1 && reads.frontTarget == 0, "stale front observation")
      }
      if scenario == "main-only" {
        check(reads.mainOnly == 1 && reads.focusTarget == 0, "main alone is not focus")
      }
      if scenario == "unfocused" {
        check(reads.missing == 1 && reads.frontTarget == 1, "absent focus, correct foreground")
      }
    }
    let retry = Simulation()
    retry.afterSend = { $0.transientReads = 1 }
    let delayed = try await retry.prepare(.focus, title: "Beta").execute(
      confirmed: false, using: retry, verifyMS: 300)
    check(delayed.success && delayed.focusReads.transient == 1, "transient read only")
    check(
      delayed.focusReads.snapshots == 1 && delayed.focusReads.both == 1 && retry.events == [2],
      "one raise, one simultaneous front and focus receipt")
    let foreground = Simulation()
    foreground.front = 71
    foreground.state.mainOnly = true
    let result = try await foreground.execute(foreground.prepare(.focus, title: "Alpha"))
    check(
      !result.success && result.sent != nil && foreground.events == [1],
      "main window alone cannot authorize an already-focused shortcut or receipt")
    let stale = Simulation()
    stale.afterSend = { $0.terminateTarget() }
    let activated = try await stale.execute(stale.prepare(.activate), sourcePID: 72)
    check(
      !activated.success && stale.launches == 1 && stale.front == 71,
      "a stale foreground PID without the original instance is not a receipt")
  }

  func activationRouting() async throws {
    let sim = Simulation()
    let focus = try sim.prepare(.focus, title: "Beta")
    let allowed = focus.activation(allowAX: true, sourcePID: 72)
    let activate = try sim.prepare(.activate)
    check(activate.activation(allowAX: true, sourcePID: 72).allowAX, "named running activation")
    let launch = try sim.prepare(.activate, app: "离线工具")
    let implicit = try sim.prepare(.activate, app: nil)
    let minimize = try sim.prepare(.minimize, title: "Alpha")
    for policy in [
      activate.activation(allowAX: false, sourcePID: 72),
      launch.activation(allowAX: true, sourcePID: 72),
      implicit.activation(allowAX: true, sourcePID: 72),
      minimize.activation(allowAX: true, sourcePID: 72),
      focus.activation(allowAX: true, sourcePID: nil),
      focus.activation(allowAX: true, sourcePID: 0),
      focus.activation(allowAX: true, sourcePID: 70),
      focus.activation(allowAX: true, sourcePID: 71),
    ] {
      let trace = ActivationTrace()
      check(try trace.run(policy) == .requested, "native request delivered")
      check(trace.events == ["stamp", "native"], "no AX probe for native route")
    }
    let denied = ActivationTrace()
    denied.trusted = false
    _ = try denied.run(allowed)
    check(denied.events == ["trust", "stamp", "native"], "no AX access without trust")
    let unsupported = ActivationTrace()
    unsupported.writable = false
    _ = try unsupported.run(allowed)
    check(unsupported.events == ["trust", "probe", "stamp", "native"], "read-only falls back once")
    let rejected = ActivationTrace()
    rejected.nativeAccepted = false
    try await rejects("native refusal") {
      _ = try rejected.run(focus.activation(allowAX: false, sourcePID: 72))
    }
    check(rejected.events == ["stamp", "native"], "native refusal cannot escalate")
    for status in [AXError.success, .cannotComplete, .failure, .apiDisabled, .attributeUnsupported]
    {
      let trace = ActivationTrace()
      trace.status = status
      switch status {
      case .success: check(try trace.run(allowed) == .requested, "AX request delivered")
      case .cannotComplete, .failure:
        check(try trace.run(allowed) == .uncertain, "ambiguous result requires observation")
      default:
        try await rejects("failed AX request") { _ = try trace.run(allowed) }
      }
      check(
        trace.events == ["trust", "probe", "trust", "stamp", "ax"],
        "no duplicate, no native fallback after AX write \(status)")
    }
    for scenario in ["owner", "trust", "source", "probe"] {
      let trace = ActivationTrace()
      trace.onProbe = {
        switch scenario {
        case "owner": $0.current = false
        case "trust": $0.trusted = false
        case "source": $0.moved = true
        default: throw Problem("模拟属性查询超时")
        }
      }
      try await rejects("lost authorization during probe \(scenario)") {
        _ = try trace.run(allowed)
      }
      check(
        !trace.events.contains("stamp") && !trace.events.contains("native")
          && !trace.events.contains("ax"),
        "no send after \(scenario) change")
    }
    let cancelled = try await Task {
      let trace = ActivationTrace()
      trace.onProbe = { _ in withUnsafeCurrentTask { $0?.cancel() } }
      do { _ = try trace.run(allowed) } catch is CancellationError {
        return trace.events == ["trust", "probe"]
      }
      return false
    }.value
    check(cancelled, "cancel during probe before dispatch stamp")
  }

  func targetAndState() async throws {
    let sim = Simulation()
    try await rejects("ambiguous background") { _ = try sim.prepare(.close) }
    try await rejects("ambiguous title") { _ = try sim.prepare(.close, title: "a") }
    try await rejects("unknown title") { _ = try sim.prepare(.focus, title: "unknown") }
    try await rejects("empty title") { _ = try sim.prepare(.close, title: " ") }
    try await rejects("title with all") { _ = try sim.prepare(.closeAll, title: "Alpha") }
    let target = try sim.prepare(.focus, title: "eTa")
    check(!target.requiresConfirmation && target.count == 1, "unique title fragment")
    check(
      try await sim.execute(target).success && sim.front == 71 && sim.events == [2],
      "cross-app focus")
    for (kind, id) in [(WindowOperation.next, 3), (.next, 1), (.previous, 3)] {
      let action = try sim.prepare(kind)
      check(try await sim.execute(action).success && sim.events.last == id, "stable window cycle")
    }
    for kind in [WindowOperation.minimize, .restore, .zoom, .fullscreen, .restore] {
      let action = try sim.prepare(kind, title: "Alpha")
      check(try await sim.execute(action).success && sim.events.last == 1, "window state \(kind)")
    }
    let noop = try await sim.execute(sim.prepare(.restore, title: "Alpha"))
    check(noop.success && noop.sent == nil, "no-op has no latency event")
    let stale = try sim.prepare(.close, app: nil)
    sim.state.focused = 2
    try await rejects("changed focus") { _ = try await sim.execute(stale, confirmed: true) }
    let switched = try sim.prepare(.close, app: nil)
    sim.front = 72
    try await rejects("changed front PID") { _ = try await sim.execute(switched, confirmed: true) }
    sim.front = nil
    try await rejects("no front app") { _ = try sim.prepare(.focus, app: nil) }
    let explicit = try sim.prepare(.close, title: "Alpha")
    check(
      try await sim.execute(explicit, confirmed: true).success && sim.events.last == 1,
      "title close")
  }

  func dashboardSelection() async throws {
    let sim = Simulation()
    let anchor = WindowAnchor(id: 1, title: "Alpha")
    func plan(_ kind: WindowOperation) throws -> Simulation.Plan {
      try Simulation.Plan.prepare(
        kind, app: "Chrome", title: nil, frontPID: 71, anchor: anchor, using: sim)
    }
    check(try sim.state.actionWindow(title: nil, foreground: false, anchor: anchor) == 1, "pinned")
    check(try plan(.focus).targetWindow == 1, "focus from EMV")
    check(try plan(.minimize).targetWindow == 1, "minimize from EMV")
    check(try plan(.next).targetWindow == 2, "cycle from last window")
    check(try plan(.close).requiresConfirmation, "closing captured document requires confirmation")
    try await rejects("anchor cannot widen scope") { _ = try plan(.closeAll) }
    let original = try plan(.close)
    sim.state.focused = 2
    try await rejects("background focus changed") { _ = try plan(.focus) }
    try await rejects("focus changed at confirmation") {
      _ = try await sim.execute(original, confirmed: true)
    }
    sim.state.focused = 1
    sim.state.items[0] = Simulation.item(1, "changed tab")
    try await rejects("tab replaced") { _ = try plan(.close) }
    sim.state.items[0] = Simulation.item(1, "Alpha")
    sim.state.items[0].minimized = true
    try await rejects("hidden document") { _ = try plan(.close) }
    sim.state.items[0].minimized = false
    sim.state.modal = true
    try await rejects("sheet") { _ = try plan(.focus) }
    check(sim.events.isEmpty, "blocked actions must produce no events")
    sim.state.modal = false
    let receipt = try await sim.execute(plan(.focus))
    check(receipt.success && sim.front == 71 && sim.events == [1], "raise pinned document")
  }

  func dashboardPlanReuse() async throws {
    func prepare(_ sim: Simulation, _ pin: WindowAnchor<Int>) throws -> Simulation.Plan {
      try Simulation.Plan.prepare(
        .focus, app: "Chrome", title: nil, frontPID: nil, anchor: pin, using: sim)
    }
    for count in [1, 3, 40] {
      let pin = WindowAnchor(id: count, title: "Plan")
      let state = WindowSnapshot(
        items: (1...count).map { Simulation.item($0, "Plan") }, focused: count)
      // Count complete window-list reads on the former two-lookup path.
      let reference = Simulation()
      reference.state = state
      let originallySelected = try reference.snapshot(Simulation.chrome).actionWindow(
        title: nil, foreground: false, anchor: pin)
      let oldPlan = try prepare(reference, pin)
      let oldResult = try await reference.execute(oldPlan, sourcePID: reference.front)
      check(oldResult.success && reference.reads == 4, "two initial reads, preflight and receipt")

      let sim = Simulation()
      sim.state = state
      let plan = try prepare(sim, pin)
      let chosen = try plan.controlWindow(app: "Chrome", title: nil, front: sim.front, anchor: pin)
      check(
        plan.pid == Simulation.chrome.pid && chosen == originallySelected && chosen == pin.id
          && plan.controlTitle == pin.title, "same pinned document among \(count) identical titles")
      check(sim.reads == 1 && sim.events.isEmpty, "only one read for dashboard selection")
      for invalid in [
        nil, WindowAnchor(id: 99, title: "Plan"), WindowAnchor(id: count, title: "New"),
      ] {
        try await rejects("dropped or changed dashboard pin") {
          _ = try plan.controlWindow(app: "Chrome", title: nil, front: sim.front, anchor: invalid)
        }
      }
      var preflightReads = 0
      sim.beforeSend = { preflightReads = $0.reads }
      let result = try await sim.execute(plan, sourcePID: sim.front)
      check(
        result.success && preflightReads == 2 && sim.reads == 3 && sim.events == [pin.id],
        "saves one enumeration, retains both live checks and sends once")
    }
    let plain = Simulation()
    plain.state.items = [Simulation.item(1, "Alpha")]
    let standalone = try plain.prepare(.focus)
    let pin = WindowAnchor(id: 1, title: "Alpha")
    try await rejects("cannot retrofit an anchor to an ordinary plan") {
      _ = try standalone.controlWindow(app: "Chrome", title: nil, front: plain.front, anchor: pin)
    }
    for mutation: (Simulation) -> Void in [
      { $0.state.focused = 2 },
      { $0.state.items[0] = Simulation.item(1, "Changed") },
      { $0.state.items[0] = Simulation.item(4, "Alpha") },
      { $0.state.items[0].minimized = true },
      { $0.state.items[0].restoreOnly = true },
      { $0.state.modal = true },
      { $0.front = 71 },
      { $0.running.removeFirst() },
    ] {
      let sim = Simulation()
      let plan = try prepare(sim, pin)
      _ = try plan.controlWindow(app: "Chrome", title: nil, front: sim.front, anchor: pin)
      let source = sim.front
      mutation(sim)
      try await rejects("changed dashboard context still needs a clean preflight") {
        _ = try await sim.execute(plan, sourcePID: source)
      }
      check(sim.events.isEmpty && sim.launches == 0, "stale plan cannot mutate the desktop")
    }
  }

  func exactFocus() async throws {
    for (query, title, other) in [
      ("项目", "项目", "项目归档"), (" Ｐｌａｎ ", "Plan", "My plan"), ("report", "REPORT", "Reports"),
    ] {
      let sim = Simulation()
      sim.state.items = [Simulation.item(1, other), Simulation.item(2, title)]
      let plan = try sim.prepare(.focus, title: query)
      let id = try plan.controlWindow(app: "Chrome", title: query, front: sim.front)
      check(id == 2 && plan.controlTitle == title, "prefer a unique full title for focus")
      for kind in [WindowOperation.close, .minimize, .restore, .zoom, .fullscreen] {
        try await rejects("no title precedence for \(kind)") {
          _ = try sim.prepare(kind, title: query)
        }
      }
      check(sim.events.isEmpty, "title selection cannot send an event")
      let receipt = try await sim.execute(plan, sourcePID: sim.front)
      check(receipt.success && sim.events == [2], "verify the same exact title after raising")
    }
    for duplicate in ["Plan", "ＰＬＡＮ", "plan ", " Plan"] {
      let sim = Simulation()
      sim.state.items = [Simulation.item(1, "Plan copy"), Simulation.item(2, "Plan")]
      let plan = try sim.prepare(.focus, title: "Plan")
      sim.state.items.append(Simulation.item(3, duplicate))
      try await rejects("duplicate full titles remain ambiguous") {
        _ = try sim.prepare(.focus, title: "Plan")
      }
      try await rejects("new duplicate before raising") { _ = try await sim.execute(plan) }
      check(sim.events.isEmpty, "duplicate must not trigger focus")
    }
    let stale = Simulation()
    stale.state.items = [Simulation.item(1, "Plan copy"), Simulation.item(2, "Plan")]
    try await rejects("several partial matches remain ambiguous") {
      _ = try stale.prepare(.focus, title: "Pl")
    }
    let plan = try stale.prepare(.focus, title: "Plan")
    stale.afterSend = { $0.state.items.append(Simulation.item(3, "PLAN")) }
    let result = try await stale.execute(plan)
    check(!result.success && stale.events == [2], "late duplicate blocks any follow-up action")
  }

  func documentSelection() async throws {
    let sim = Simulation()
    sim.front = 71
    sim.state.items = [Simulation.item(1, "会议纪要.txt"), Simulation.item(2, "项目记录.txt")]
    let owner = "Super Editor"
    try await rejects("background cannot guess document") {
      _ = try sim.state.actionWindow(title: nil, foreground: false)
    }
    let selected = try sim.state.actionWindow(title: "项目记录", foreground: false)
    let plan = try sim.prepare(.focus, app: owner, title: "项目记录")
    check(
      selected == 2 && plan.targetWindow == selected && plan.focusedWindow == 1, "pin intended doc")
    check(sim.events.isEmpty, "document selection is read-only")
    let result = try await sim.execute(plan)
    check(result.success && sim.front == 72, "focus correct application")
    check(try sim.state.actionWindow(title: nil, foreground: true) == selected, "validate focus")
    sim.state.items.append(Simulation.item(3, "项目记录.txt"))
    try await rejects("duplicate documents") {
      _ = try sim.state.actionWindow(title: "项目记录.txt", foreground: false)
    }
    try await rejects("duplicate focus") {
      _ = try sim.prepare(.focus, app: owner, title: "项目记录.txt")
    }
    sim.state.items = [Simulation.item(2, "项目记录.txt")]
    sim.state.items[0].minimized = true
    try await rejects("hidden document") {
      _ = try sim.state.actionWindow(title: nil, foreground: false)
    }
    let minimized = try sim.state.actionWindow(title: "项目", foreground: false)
    let restore = try sim.prepare(.focus, app: owner, title: "项目")
    check(restore.targetWindow == minimized, "select minimized doc only by name")
    check(
      try await sim.execute(restore).success && sim.state.items[0].minimized == false,
      "restore named doc")
    sim.state.modal = true
    try await rejects("sheet takes precedence") {
      _ = try sim.state.actionWindow(title: "项目", foreground: true)
    }
    sim.state.modal = false
    sim.state.focused = nil
    try await rejects("no active foreground document") {
      _ = try sim.state.actionWindow(title: nil, foreground: true)
    }
    sim.state.focused = 2
    sim.front = 71
    let moved = try sim.prepare(.focus, app: owner, title: "项目")
    sim.state.items[0] = Simulation.item(42, "项目记录.txt")
    try await rejects("document replaced before focus") { _ = try await sim.execute(moved) }
    check(sim.events == [2, 2], "no accidental document input")

    for duplicate in [false, true] {
      let editor = Simulation()
      editor.front = 71
      let scoped = try editor.prepare(.focus, app: owner, title: "Beta")
      editor.afterSend = { current in
        if duplicate {
          current.state.items.append(Simulation.item(4, "Beta"))
        } else {
          current.state.items[0] = Simulation.item(2, "another document")
        }
      }
      let receipt = try await editor.execute(scoped)
      check(!receipt.success && editor.events == [2], "stop if document changes during activation")
    }
  }

  func dispatchRaces() async throws {
    let sim = Simulation()
    sim.front = 71
    let current = try sim.prepare(.close, app: nil)
    sim.beforeSend = { $0.front = 72 }
    try await rejects("foreground changed during button check") {
      _ = try await sim.execute(current, confirmed: true)
    }
    check(sim.events.isEmpty, "no events after foreground race")

    let batch = try Simulation().prepare(.closeAll)
    let sends = await withTaskGroup(of: Int.self) { group in
      for _ in 0..<32 {
        group.addTask {
          let peer = Simulation()
          _ = try? await peer.execute(batch, confirmed: true)
          return peer.events.count
        }
      }
      var total = 0
      for await count in group { total += count }
      return total
    }
    check(sends == 3, "concurrent copies can claim only one three-window batch")
    let cancelled = try await Task {
      let peer = Simulation()
      let one = try peer.prepare(.close, title: "Beta")
      withUnsafeCurrentTask { $0?.cancel() }
      do { _ = try await peer.execute(one, confirmed: true) } catch is CancellationError {
        return peer.events.isEmpty
      }
      return false
    }.value
    check(cancelled, "cancelled task cannot send")
  }

  func sourceAuthority() async throws {
    let queued = Simulation()
    let stale = try queued.prepare(.focus, title: "Beta")
    queued.front = 93
    try await rejects("source changed before claim") {
      _ = try await queued.execute(stale, sourcePID: 72)
    }
    check(queued.reads == 1 && queued.events.isEmpty, "reject before another AX snapshot")
    queued.front = 72
    try await rejects("returning to source cannot replay a consumed plan") {
      _ = try await queued.execute(stale, sourcePID: 72)
    }

    let moved = Simulation()
    let first = try moved.prepare(.focus, title: "Alpha")
    moved.duringRead = { $0.front = 71 }
    try await rejects("a user switch during snapshot cannot authorize follow-up input") {
      _ = try await moved.execute(first, sourcePID: 72)
    }
    check(moved.events.isEmpty, "no raise or false already-focused receipt")

    for kind in [WindowOperation.focus, .activate, .closeAll] {
      for destination: pid_t? in [nil, 71, 93] {
        let sim = Simulation()
        let plan = try sim.prepare(kind, title: kind == .focus ? "Beta" : nil)
        sim.beforeSend = { $0.front = destination }
        try await rejects("lost source before first native call \(kind)") {
          _ = try await sim.execute(plan, confirmed: kind == .closeAll, sourcePID: 72)
        }
        check(sim.events.isEmpty && sim.launches == 0, "no effect after foreground race")
      }
    }

    for kind in [WindowOperation.focus, .activate, .next, .previous] {
      for destination: pid_t? in [71, 72, 93, nil] {
        let sim = Simulation()
        let plan = try sim.prepare(kind, title: kind == .focus ? "Beta" : nil)
        sim.betweenSends = { $0.front = destination }
        let result = try await sim.execute(plan, sourcePID: 72)
        let allowed = destination == 71 || destination == 72
        check(result.success == allowed && result.sent != nil, "self-switch only \(kind)")
        check(sim.events.count + sim.launches == (allowed ? 1 : 0), "stop before second call")
      }
    }
    let batch = Simulation()
    let plan = try batch.prepare(.closeAll)
    batch.afterSend = { $0.front = 71 }
    let partial = try await batch.execute(plan, confirmed: true, sourcePID: 72)
    check(
      !partial.success && partial.completed == 1 && batch.events == [1],
      "background close is not authorized to change focus")

    let launch = Simulation()
    let opened = try await launch.execute(launch.prepare(.activate, app: "Tool"), sourcePID: 72)
    check(
      opened.success && launch.front == 73 && launch.launches == 1 && launch.reads == 0,
      "a newly launched app has no previous PID and needs no AX read")
    let list = try await launch.execute(launch.prepare(.list), sourcePID: 72)
    check(list.success && list.sent == nil && launch.events.isEmpty, "read-only list")
  }

  func spokenDocument() async throws {
    let sim = Simulation()
    sim.front = 71
    sim.running[1] = WindowOwner(
      pid: 72, name: "文本编辑", bundle: "com.apple.TextEdit", url: nil, launch: nil)
    sim.state.items = [Simulation.item(1, "草稿"), Simulation.item(2, "上周计划.txt")]
    let utterance = "在文本编辑的「上周计划」窗口里输入 Hello EMV。"
    guard case .desktop(let command, let app, let title) = RequestRouter.classify(utterance),
      let app, let title, case .type(let value) = try Router.route(command)
    else { fatalError("named document utterance failed") }
    let intended = try sim.state.actionWindow(title: title, foreground: false)
    let plan = try sim.prepare(.focus, app: app, title: title)
    check(plan.pid == 72 && intended == 2 && plan.targetWindow == intended, "spoken scope")
    let result = try await sim.execute(plan)
    let ready = try sim.state.actionWindow(title: nil, foreground: sim.front == 72)
    check(result.success && ready == intended && value == "Hello EMV。", "verify before typing")
  }

  func readOnlyAndLaunch() async throws {
    let sim = Simulation()
    sim.state.items = [
      Simulation.item(1, "https://private.invalid"), Simulation.item(2, "密码"),
      Simulation.item(3, "token export"), Simulation.item(4, "日历"),
    ]
    let list = try sim.prepare(.list)
    let result = try await sim.execute(list)
    check(result.success && result.total == 4 && result.sent == nil, "list")
    check(
      !result.message.contains("private") && !result.message.contains("密码")
        && !result.message.contains("token") && result.message.contains("日历"), "title redaction")
    check(sim.events.isEmpty && sim.launches == 0, "list has no effects")
    let reads = sim.reads
    sim.denyRead = true
    let existing = try await sim.execute(sim.prepare(.activate))
    check(existing.success && sim.front == 71 && sim.launches == 1, "activate running")
    try await rejects("do not launch for close") { _ = try sim.prepare(.close, app: "离线工具") }
    let launch = try sim.prepare(.activate, app: "Tool")
    check(launch.pid == nil && sim.launches == 1, "prepare doesn't launch")
    let opened = try await sim.execute(launch)
    check(
      opened.success && sim.activeOwner == Simulation.offline && sim.front == 73, "launch installed"
    )
    check(sim.reads == reads && sim.events.isEmpty, "activation independent from AX")
  }
}

@main
private enum WindowActionsTests {
  static func main() async throws {
    let suite = Suite()
    for name in [
      "com.apple.UserNotificationCenter", "com.apple.SecurityAgent",
      "com.apple.CoreAuthUI", "com.apple.loginwindow", "io.github.sskift.EMV",
    ] {
      suite.check(!WindowOwner.canTarget(name), "not a user window")
      let excluded = WindowOwner(pid: 76, name: "Panel", bundle: name, url: nil, launch: nil)
      suite.check(try WindowOwner.match("Panel", among: [excluded]) == nil, "protected app lookup")
    }
    suite.check(WindowOwner.canTarget("com.apple.TextEdit"), "ordinary app")
    suite.check(WindowOwner.canTarget(nil), "regular running app without bundle ID")
    try await suite.names()
    try await suite.closeBatch()
    try await suite.closeTransition()
    try await suite.closeExit()
    try await suite.stalePlan()
    try await suite.interrupted()
    try await suite.targetAndState()
    try await suite.minimizedDocument()
    try await suite.pendingActivation()
    try await suite.activationRouting()
    try await suite.readOnlyAndLaunch()
    try await suite.documentSelection()
    try await suite.dashboardSelection()
    try await suite.dashboardPlanReuse()
    try await suite.exactFocus()
    try await suite.dispatchRaces()
    try await suite.sourceAuthority()
    try await suite.spokenDocument()
    try await suite.speechReadAhead()
    print("PASS \(suite.count) offline window action checks (simulated driver, no desktop access)")
    WindowRoleChecks.run()
    try await HiddenWindowChecks.run()
  }
}
