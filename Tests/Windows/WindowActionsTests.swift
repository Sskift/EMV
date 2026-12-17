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
  var beforeSend: ((Simulation) -> Void)?
  var afterSend: ((Simulation) throws -> Void)?
  var denyRead = false
  var transientReads = 0
  var ineffective = false
  var preflightBlocked = false
  var activeOwner: WindowOwner?

  func isCurrent(_ owner: WindowOwner) -> Bool { running.contains(owner) }
  func installed(named name: String) throws -> WindowOwner? {
    try WindowOwner.match(name, among: [Self.offline])
  }

  func snapshot(_ owner: WindowOwner) throws -> WindowSnapshot<ID> {
    reads += 1
    if denyRead { throw Problem("模拟无权限") }
    if transientReads > 0 {
      transientReads -= 1
      throw WindowReadInProgress()
    }
    return state
  }

  func activate(_ owner: WindowOwner, markSent: () throws -> Void) async throws -> pid_t {
    try markSent()
    launches += 1
    let destination = owner.pid ?? 73
    front = destination
    activeOwner = owner
    return destination
  }

  func send(
    _ kind: WindowOperation, to item: Item, in owner: WindowOwner, markSent: () throws -> Void
  ) throws {
    guard !preflightBlocked else { throw Problem("模拟目标按钮已禁用") }
    guard let index = state.items.firstIndex(where: { $0.id == item.id }) else {
      throw Problem("没有目标身份")
    }
    beforeSend?(self)
    try markSent()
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

  func execute(_ plan: Plan, confirmed: Bool = false) async throws -> WindowActions.Result {
    try await plan.execute(confirmed: confirmed, using: self, verifyMS: 0)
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
      (result.sent ?? 0) >= start && (result.sent ?? 0) <= Latency.now(), "first event timestamp")
    check(sim.events == [1, 2, 3] && sim.activeOwner == Simulation.chrome, "only approved ids")
    check(sim.front == 72 && sim.launches == 0, "no focus stealing")
    try await rejects("replayed confirmation") { _ = try await sim.execute(plan, confirmed: true) }
    try await rejects("all without named app") { _ = try sim.prepare(.closeAll, app: nil) }
    check(sim.events.count == 3, "no extra sends")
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
    try await suite.stalePlan()
    try await suite.interrupted()
    try await suite.targetAndState()
    try await suite.readOnlyAndLaunch()
    try await suite.documentSelection()
    try await suite.dashboardSelection()
    try await suite.dispatchRaces()
    try await suite.spokenDocument()
    print("PASS \(suite.count) offline window action checks (simulated driver, no desktop access)")
    WindowRoleChecks.run()
    try await HiddenWindowChecks.run()
  }
}
