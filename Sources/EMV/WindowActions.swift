import AppKit
import ApplicationServices
import VoiceCore

/// The UI owns permission prompts, preview and confirmation. AX calls may block
/// if a target application is busy, so none of them run on the UI thread.
enum WindowActions {
  typealias Kind = WindowOperation
  typealias Plan = WindowPlan<AXUIElement>

  // Counters for the opt-in TextEdit diagnostic. Record only the existing
  // checks. No extra desktop reads, PIDs, strings or window references.
  struct FocusReads: Sendable {
    var snapshots = 0
    var transient = 0
    var frontTarget = 0
    var focusTarget = 0
    var mainOnly = 0
    var missing = 0
    var both = 0
  }

  struct Result: Sendable {
    let message: String
    let sent: Double?
    // A close only counts here after a same-instance window-list readback.
    let completed: Int
    let total: Int
    var interrupted = false
    var acceptedCloseRequests = 0
    var observedTermination = false
    var focusReads = FocusReads()
    // A separate neutral receipt. An observed exit is not a verified AX close.
    var finishedByExit: Bool {
      observedTermination && !interrupted && acceptedCloseRequests == total
        && completed + 1 == total
    }
    var success: Bool { !interrupted && completed == total }
  }

  static func runningApplication(named name: String) async throws -> pid_t {
    try await offMain {
      guard let pid = try WindowOwner.match(name, among: WindowOwner.running())?.pid else {
        throw Problem("没有找到运行中的指定应用。")
      }
      return pid
    }
  }

  /// Read-only selection for a follow-up control operation. Callers must
  /// compare this identity to the .focus plan and to the newly scanned scene.
  static func actionWindow(
    pid: pid_t, title: String? = nil, anchor: WindowAnchor<AXUIElement>? = nil
  ) async throws -> AXUIElement {
    struct Reference: @unchecked Sendable { let element: AXUIElement }
    return try await offMain {
      let driver = MacWindows()
      guard let owner = driver.running.first(where: { $0.pid == pid }) else {
        throw Problem("目标应用已变化。")
      }
      let windows = try driver.snapshot(owner)
      return Reference(
        element: try windows.actionWindow(
          title: title, foreground: pid == driver.front, anchor: anchor))
    }.element
  }

  static func prepare(
    _ kind: Kind, app: String?, title: String? = nil, frontPID: pid_t?,
    anchor: WindowAnchor<AXUIElement>? = nil
  ) async throws -> Plan {
    try await offMain {
      try WindowPlan.prepare(
        kind, app: app, title: title, frontPID: frontPID, anchor: anchor, using: MacWindows())
    }
  }

  static func execute(
    _ plan: Plan, confirmed: Bool, sourcePID: pid_t?, allowAXActivation: Bool = false
  ) async throws -> Result {
    guard plan.kind == .list || (sourcePID ?? 0) > 0 else {
      throw Problem("无法确认指令发出时的前台应用，请重新发出指令。")
    }
    return try await offMain {
      let activation = plan.activation(allowAX: allowAXActivation, sourcePID: sourcePID)
      return try await plan.execute(
        confirmed: confirmed, using: MacWindows(activation: activation), sourcePID: sourcePID)
    }
  }

  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () async throws -> T)
    async throws -> T
  {
    let task = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try await work()
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

struct WindowOwner: Equatable {
  let pid: pid_t?
  let name: String
  let bundle: String?
  let url: URL?
  let launch: Date?
  var instance: NSRunningApplication?
  var fileID: UInt64?

  // These surfaces can advertise themselves as regular foreground apps.
  // Never treat an OS permission prompt as the previous document or let a
  // spoken control name target the authentication UI.
  static func canTarget(_ bundle: String?) -> Bool {
    switch bundle?.lowercased() {
    case "com.apple.usernotificationcenter", "com.apple.securityagent",
      "com.apple.authorizationhost", "com.apple.localauthentication.uiagent",
      "com.apple.coreauthui", "com.apple.loginwindow", "com.apple.screensaver.engine",
      "com.apple.systemuiserver", "com.apple.tcc", "io.github.sskift.emv":
      return false
    default: return true
    }
  }

  static func running() -> [Self] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 0,
        app.processIdentifier != getpid(), canTarget(app.bundleIdentifier),
        let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
      else { return nil }
      return Self(
        pid: app.processIdentifier, name: name, bundle: app.bundleIdentifier,
        url: app.bundleURL, launch: app.launchDate, instance: app)
    }
  }

  static func key(_ name: String) -> String {
    let normalized = name.folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
      .filter { !$0.isWhitespace }
    return normalized.hasSuffix(".app") ? String(normalized.dropLast(4)) : normalized
  }

  // Reject ambiguous successors even if a relaunch used a different PID or
  // is still starting in the background. A name match is only a veto.
  func couldReplace(pid: pid_t?, name: String?, bundle: String?, url: URL?) -> Bool {
    if let pid, pid == self.pid { return true }
    if let bundle, !bundle.isEmpty, self.bundle?.caseInsensitiveCompare(bundle) == .orderedSame {
      return true
    }
    let labels = [self.name, self.url?.lastPathComponent].compactMap { $0 }.map(Self.key)
    return [name, url?.lastPathComponent].compactMap { $0 }.map(Self.key)
      .contains { !$0.isEmpty && labels.contains($0) }
  }

  static let aliases = [
    "chrome": "com.google.Chrome", "googlechrome": "com.google.Chrome",
    "谷歌浏览器": "com.google.Chrome", "谷歌chrome": "com.google.Chrome",
    "谷歌chrome浏览器": "com.google.Chrome", "chrome浏览器": "com.google.Chrome",
    "safari": "com.apple.Safari", "safari浏览器": "com.apple.Safari",
    "finder": "com.apple.finder", "访达": "com.apple.finder",
    "textedit": "com.apple.TextEdit", "文本编辑": "com.apple.TextEdit", "文本编辑器": "com.apple.TextEdit",
    "计算器": "com.apple.calculator", "calculator": "com.apple.calculator",
    "时钟": "com.apple.clock", "clock": "com.apple.clock",
    "词典": "com.apple.Dictionary", "字典": "com.apple.Dictionary",
    "dictionary": "com.apple.Dictionary",
    "备忘录": "com.apple.Notes",
    "预览": "com.apple.Preview", "终端": "com.apple.Terminal",
    "系统设置": "com.apple.systempreferences", "系统偏好设置": "com.apple.systempreferences",
    "edge": "com.microsoft.edgemac", "微软浏览器": "com.microsoft.edgemac",
    "firefox": "org.mozilla.firefox", "火狐浏览器": "org.mozilla.firefox",
  ]

  static func match(_ name: String, among apps: [Self]) throws -> Self? {
    let wanted = key(name)
    let identifier = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !wanted.isEmpty, !wanted.contains("/"), !wanted.contains(":") else {
      throw Problem("请明确说出应用名称。")
    }
    let matches = apps.filter { app in
      guard canTarget(app.bundle) else { return false }
      if let bundle = aliases[wanted] {
        return app.bundle?.caseInsensitiveCompare(bundle) == .orderedSame
      }
      return key(app.name) == wanted || app.url.map { key($0.lastPathComponent) } == wanted
        || app.bundle?.caseInsensitiveCompare(identifier) == .orderedSame
    }
    guard matches.count <= 1 else { throw Problem("找到多个同名应用或实例，无法唯一确定目标。") }
    return matches.first
  }
}

struct ManagedWindow<ID: Hashable> {
  let id: ID
  let title: String
  var frame: CGRect?
  var minimized: Bool?
  var fullscreen: Bool?
  var closable = true
  // Some AppKit documents lose AXStandardWindow when miniaturized. Until
  // they return to the normal role, only allow listing and restoring them.
  var restoreOnly = false

  var label: String {
    if title.isEmpty { return "未命名" }
    guard !ScreenText.isPrivate(title), title.rangeOfCharacter(from: .controlCharacters) == nil,
      !["/Users/", "无痕", "私密", "机密", "incognito", "token", "private browsing"]
        .contains(where: title.localizedCaseInsensitiveContains)
    else { return "标题已隐藏" }
    return String(title.prefix(24)) + (title.count > 24 ? "…" : "")
  }
}

/// A background application is otherwise ambiguous if it has several windows.
/// Only the last document observed before a request in the dashboard may be
/// picked implicitly. A change in focus, identity, or title invalidates it.
struct WindowAnchor<ID: Hashable>: Equatable, @unchecked Sendable {
  let id: ID
  let title: String
}

/// AXDialog describes a presentation, not whether it blocks the application.
/// A macOS sharing indicator may be listed next to a document as a nonmodal
/// dialog. It is neither a document nor a valid target for close-all. Keep
/// unknown, focused and main dialogs blocking, even for background apps.
enum WindowRole: Equatable {
  case standard, minimizedDialog, auxiliary, blocking

  static func classify(
    role: String, subrole: String?, modal: Bool?, focused: Bool, main: Bool, minimized: Bool? = nil
  ) -> Self {
    if role == "AXSheet" || modal == true || subrole == "AXSystemDialog" { return .blocking }
    if subrole == "AXDialog" {
      guard role == "AXWindow", modal == false, !focused, !main else { return .blocking }
      return minimized == true ? .minimizedDialog : .auxiliary
    }
    return role == "AXWindow" && (subrole == nil || subrole == "AXStandardWindow")
      ? .standard : .auxiliary
  }
}

struct WindowSnapshot<ID: Hashable> {
  var items: [ManagedWindow<ID>]
  var focused: ID?
  var modal = false
  // A background application may expose only its main document. This is a
  // selection hint, never evidence of an already focused or just raised window.
  var mainOnly = false
  var verifiedFocus: ID? { mainOnly ? nil : focused }

  func find(_ id: ID?) -> ManagedWindow<ID>? { items.first { $0.id == id } }

  func matches(_ expected: [ID: String]) -> Bool {
    var remaining = expected
    return items.count == expected.count
      && items.allSatisfy { remaining.removeValue(forKey: $0.id) == $0.title }
  }

  func actionWindow(title: String?, foreground: Bool, anchor: WindowAnchor<ID>? = nil) throws -> ID
  {
    guard let item = try select(.focus, title: title, foreground: foreground, anchor: anchor).first
    else {
      throw Problem("无法确定目标窗口。")
    }
    if title == nil {
      if item.minimized == true { throw Problem("窗口已最小化，请先恢复或指定窗口标题。") }
      if foreground && focused != item.id { throw Problem("请先切到要操作的窗口。") }
    }
    return item.id
  }

  func select(
    _ kind: WindowOperation, title: String?, foreground: Bool, anchor: WindowAnchor<ID>? = nil
  ) throws -> [ManagedWindow<ID>] {
    let selected = try candidates(kind, title: title, foreground: foreground, anchor: anchor)
    guard
      kind == .list
        || selected.allSatisfy({
          !$0.restoreOnly || (kind == .restore && $0.minimized == true)
        })
    else { throw Problem("有窗口在最小化后改变了类型，请先恢复该窗口并核对后再试。") }
    return selected
  }

  private func candidates(
    _ kind: WindowOperation, title: String?, foreground: Bool, anchor: WindowAnchor<ID>?
  ) throws -> [ManagedWindow<ID>] {
    if let anchor {
      guard title == nil, ![.list, .closeAll, .activate, .restore].contains(kind),
        !modal, focused == anchor.id, let captured = find(anchor.id),
        captured.title == anchor.title, captured.minimized != true
      else { throw Problem("先前使用的窗口或文档已经变化，请重新指定目标。") }
      if kind != .next && kind != .previous { return [captured] }
    }
    if kind == .list { return items }
    guard !modal else { throw Problem("应用有对话框，请先处理后再试。") }
    guard !items.isEmpty else { throw Problem("这个应用没有可操作的普通窗口。") }
    if let title {
      let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, ![.closeAll, .next, .previous].contains(kind) else {
        throw Problem("请明确指定一个窗口或全部窗口。")
      }
      let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
      var matches = items.filter { $0.title.range(of: text, options: options) != nil }
      // A complete title may disambiguate a focus request ("Plan" vs
      // "Plan copy"). Keep all close and state-changing operations strict.
      if kind == .focus && matches.count > 1 {
        let exact = matches.filter {
          $0.title.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(text, options: options) == .orderedSame
        }
        if !exact.isEmpty { matches = exact }
      }
      guard !matches.isEmpty else { throw Problem("没有找到标题符合的窗口。") }
      guard matches.count == 1 else { throw Problem("多个窗口的标题符合，请补充标题。") }
      return matches
    }
    if kind == .closeAll { return items }
    if kind == .next || kind == .previous {
      // AXWindows is often ordered by recency. Use a stable order so repeatedly
      // asking for "next" can reach a third window, even with identical titles.
      let cycle = items.sorted {
        $0.title == $1.title ? $0.id.hashValue < $1.id.hashValue : $0.title < $1.title
      }
      guard cycle.count > 1, let i = cycle.firstIndex(where: { $0.id == focused }) else {
        throw Problem("没有可切换的其他窗口，请指定标题。")
      }
      return [cycle[(i + (kind == .next ? 1 : cycle.count - 1)) % cycle.count]]
    }
    if items.count == 1 { return items }
    if kind == .restore {
      if foreground, let focused = find(focused), focused.fullscreen == true { return [focused] }
      let mini = items.filter { $0.minimized == true }
      if mini.count == 1 { return mini }
      if mini.count > 1 { throw Problem("有多个已最小化的窗口，请指定标题。") }
    }
    guard foreground, let item = find(focused) else {
      throw Problem("应用有多个窗口，请指定标题或先切到目标窗口。")
    }
    return [item]
  }
}

// Preparing a button reads only. Calling the returned operation is the one
// mutation boundary and always happens outside the read-retry loop.
typealias WindowButtonPress = (_ markSent: () throws -> Void) throws -> Void

/// A driver separates the AX boundary from selection and verification. Tests
/// use plain identifiers and cannot reach a real process or request permission.
protocol WindowDriver {
  associatedtype ID: Hashable
  var running: [WindowOwner] { get }
  var front: pid_t? { get }
  func isCurrent(_ owner: WindowOwner) -> Bool
  func exitObservation(_ owner: WindowOwner) -> WindowExitObservation
  func installed(named: String) throws -> WindowOwner?
  func snapshot(_ owner: WindowOwner) throws -> WindowSnapshot<ID>
  func prepareButton(_ kind: WindowOperation, to item: ManagedWindow<ID>, in owner: WindowOwner)
    throws -> WindowButtonPress
  func activate(_ owner: WindowOwner, markSent: () throws -> Void) async throws -> pid_t
  func send(
    _ kind: WindowOperation, to item: ManagedWindow<ID>, in owner: WindowOwner,
    markSent: () throws -> Void
  ) throws
}

enum WindowExitObservation {
  case terminated, replacement, unavailable, permissionDenied
}

extension WindowDriver {
  // Drivers without a separate button lookup defer their entire send to the
  // non-retryable stage. An error there cannot restart the operation.
  func prepareButton(_ kind: WindowOperation, to item: ManagedWindow<ID>, in owner: WindowOwner)
    throws -> WindowButtonPress
  {
    { try send(kind, to: item, in: owner, markSent: $0) }
  }

  // An absent PID, failed AX query, or missing entry in running is insufficient.
  func exitObservation(_ owner: WindowOwner) -> WindowExitObservation { .unavailable }

  // Workspace lifecycle notifications can arrive just after the PID lookup
  // fails. Give only missing evidence a brief grace period. Never wait out
  // a conflicting process or an authorization failure, and never send again.
  fileprivate func settleExit(_ owner: WindowOwner, within ms: Double) async throws
    -> WindowExitObservation
  {
    let deadline = Latency.now() + min(ms, 72)
    while true {
      try Task.checkCancellation()
      let status = exitObservation(owner)
      guard status == .unavailable, !isCurrent(owner), Latency.now() + 24 <= deadline else {
        return status
      }
      try await Task.sleep(nanoseconds: 24_000_000)
    }
  }
}

struct WindowInstanceLost: LocalizedError {
  var errorDescription: String? { "无法确认原应用实例，未能核实操作结果。" }
}

/// The plan carries an immutable snapshot across the UI confirmation. Copies
/// share one claim, so two completion callbacks cannot repeat a toggle/close.
struct WindowPlan<ID: Hashable>: @unchecked Sendable {
  let kind: WindowOperation
  let summary: String
  let owner: WindowOwner
  private let before: WindowSnapshot<ID>
  private let targets: [ManagedWindow<ID>]
  private let needsFront: Bool
  private let tracksFocus: Bool
  private let requestedApp: String?
  private let requestedTitle: String?
  private let requestedAnchor: WindowAnchor<ID>?
  private let created = Latency.now()
  private let gate = Gate()
  var appName: String { owner.name }
  var pid: pid_t? { owner.pid }
  func activation(allowAX: Bool, sourcePID: pid_t?) -> WindowActivation {
    let eligible =
      requestedApp != nil && owner.pid != nil
      && [.activate, .focus, .next, .previous].contains(kind)
    return WindowActivation(allowAX: allowAX && eligible, sourcePID: sourcePID)
  }
  var focusedWindow: ID? { before.focused }
  var targetWindow: ID? { kind != .list && targets.count == 1 ? targets.first?.id : nil }
  var count: Int { kind == .activate ? 1 : targets.count }
  var targetRect: CGRect? { kind == .list ? nil : targets.first?.frame }
  var requiresConfirmation: Bool { kind == .close || kind == .closeAll }

  /// The read used to plan focus can also establish the original document for
  /// a following control request. Retain the stricter action-window checks.
  func controlWindow(
    app: String, title: String?, front: pid_t?, anchor: WindowAnchor<ID>? = nil
  ) throws -> ID {
    // The dashboard may reuse its plan's read only for the exact document
    // it pinned. A later execute() still takes a new preflight snapshot.
    guard kind == .focus, app == requestedApp, title == requestedTitle,
      anchor == requestedAnchor, let pid,
      let id = targetWindow,
      try before.actionWindow(title: title, foreground: pid == front, anchor: anchor) == id
    else { throw Problem("目标窗口已变化，请重新指定应用或窗口。") }
    return id
  }
  var controlTitle: String? { kind == .focus ? targets.first?.title : nil }

  private final class Gate {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
      lock.withLock {
        guard !used else { return false }
        used = true
        return true
      }
    }
  }

  static func prepare<D: WindowDriver>(
    _ kind: WindowOperation, app: String?, title: String?, frontPID: pid_t?,
    anchor: WindowAnchor<ID>? = nil, using driver: D
  ) throws -> Self where D.ID == ID {
    try Task.checkCancellation()
    let owner: WindowOwner
    if let app {
      if let found = try WindowOwner.match(app, among: driver.running) {
        owner = found
      } else if kind == .activate, let installed = try driver.installed(named: app) {
        owner = installed
      } else {
        if [.close, .closeAll].contains(kind) { throw Problem("指定应用没有运行，无需关闭窗口。") }
        throw Problem(kind == .activate ? "没有找到已安装的指定应用。" : "指定应用未运行，请先打开。")
      }
    } else {
      guard kind != .closeAll, let frontPID, frontPID == driver.front,
        let found = driver.running.first(where: { $0.pid == frontPID })
      else { throw Problem("请指定目标应用，或切到要操作的窗口。") }
      owner = found
    }
    let foreground = owner.pid == driver.front
    let before: WindowSnapshot<ID>
    let selected: [ManagedWindow<ID>]
    if kind == .activate {
      guard title == nil, anchor == nil else { throw Problem("要切换到窗口，请明确说出窗口标题。") }
      before = WindowSnapshot(items: [])
      selected = []
    } else {
      before = try driver.snapshot(owner)
      guard Set(before.items.map(\.id)).count == before.items.count else {
        throw Problem("窗口身份不唯一，已停止操作。")
      }
      selected = try before.select(kind, title: title, foreground: foreground, anchor: anchor)
    }
    if (kind == .close || kind == .closeAll) && !selected.allSatisfy(\.closable) {
      throw Problem("有窗口不支持关闭或正在等待确认，未关闭任何窗口。")
    }
    let name = owner.name
    let item = selected.first
    let target = name + (item.map { "「\($0.label)」" } ?? "")
    let summary: String
    switch kind {
    case .activate: summary = "打开或切换到 \(name)"
    case .focus, .next, .previous: summary = "切换到 \(target)"
    case .minimize: summary = "最小化 \(target)"
    case .restore: summary = "恢复 \(target)"
    case .zoom: summary = "切换 \(target) 的窗口缩放"
    case .fullscreen: summary = "让 \(target) 进入全屏"
    case .close: summary = "关闭 \(target) 的窗口"
    case .closeAll: summary = "关闭 \(name) 的全部 \(selected.count) 个普通窗口"
    case .list:
      let names = selected.prefix(5).map {
        "「\($0.label)」" + ($0.minimized == true ? "（已最小化）" : "")
      }.joined(separator: "、")
      let category = selected.contains(where: \.restoreOnly) ? "个窗口" : "个普通窗口"
      summary =
        "\(name) 有 \(selected.count) " + category + (names.isEmpty ? "" : "，" + names)
        + (selected.count > 5 ? " 等" : "") + (before.modal ? "，另有对话框待处理" : "")
    }
    let currentWindow = title == nil && foreground && ![.activate, .list, .closeAll].contains(kind)
    return Self(
      kind: kind, summary: summary, owner: owner, before: before, targets: selected,
      needsFront: app == nil || currentWindow,
      tracksFocus: anchor != nil || app == nil || currentWindow,
      requestedApp: app, requestedTitle: title, requestedAnchor: anchor)
  }

  func execute<D: WindowDriver>(
    confirmed: Bool, using driver: D, sourcePID: pid_t? = nil, verifyMS: Double = 900
  ) async throws -> WindowActions.Result where D.ID == ID {
    try Task.checkCancellation()
    guard !requiresConfirmation || confirmed else { throw Problem("请先确认要关闭的窗口。") }
    guard Latency.now() - created < 30_000, gate.claim() else {
      throw Problem("这次窗口操作已执行或确认超时，请重新发出指令。")
    }
    if kind == .list { return .init(message: summary, sent: nil, completed: count, total: count) }
    var sent: Double?
    var completed = 0
    var closeAttempts = 0
    var accepted = 0
    var reads = WindowActions.FocusReads()
    var pending = Dictionary(uniqueKeysWithValues: before.items.map { ($0.id, $0.title) })
    // The user may have moved elsewhere while the plan was queued or AX
    // was reading. Only our own activation may move focus between native
    // calls (for example, unminimize -> activate -> AXRaise).
    let canSwitch = kind == .activate || kind == .focus || kind == .next || kind == .previous
    func verifySource(_ front: pid_t?) throws {
      guard let sourcePID, front != sourcePID else { return }
      guard sent != nil, canSwitch, let pid, front == pid else {
        throw Problem("操作期间前台应用改变，已停止。")
      }
    }
    if sourcePID != nil { try verifySource(driver.front) }
    func markSent() throws {
      // Button and window reads can block. Re-check immediately before
      // each native mutation.
      try Task.checkCancellation()
      let front = driver.front
      try verifySource(front)
      guard !needsFront || front == pid else { throw Problem("前台应用已切换，已停止操作。") }
      if requiresConfirmation {
        guard Latency.now() - created < 30_000 else { throw Problem("关闭确认已超时，未继续操作。") }
        guard closeAttempts == accepted else { throw Problem("关闭请求已尝试发送，不会重复发送。") }
        closeAttempts += 1
      }
      if sent == nil { sent = Latency.now() }
    }
    do {
      if kind == .activate {
        if owner.pid != nil {
          try validateOwner(using: driver)
        } else if let bundle = owner.bundle,
          try WindowOwner.match(bundle, among: driver.running) != nil
        {
          throw Problem("应用的运行状态已变化，请重新发出指令。")
        }
        try Task.checkCancellation()
        let pid = try await driver.activate(owner, markSent: markSent)
        try await verify(within: max(verifyMS, 2_000)) {
          let front = driver.front
          if owner.pid != nil {
            guard owner.pid == pid, driver.isCurrent(owner) else { throw WindowInstanceLost() }
            if let front { try verifySource(front) }
          }
          return front == pid
        }
        completed = 1
      } else {
        for target in targets {
          typealias CheckedTarget = (
            item: ManagedWindow<ID>, focused: Bool, button: WindowButtonPress?
          )
          func inspect() throws -> CheckedTarget {
            try Task.checkCancellation()
            try validateOwner(using: driver)
            let current = try driver.snapshot(owner)
            guard !current.modal else { throw Problem("请先处理应用的对话框。") }
            guard let item = current.find(target.id), item.title == target.title,
              item.restoreOnly == target.restoreOnly,
              !item.restoreOnly || (kind == .restore && item.minimized == true),
              current.matches(pending),
              !(tracksFocus && completed == 0 && current.focused != before.focused)
            else { throw Problem("窗口或标题已变化，请重新发出指令。") }
            if (kind == .focus && requestedTitle == nil || kind == .restore)
              && item.minimized != target.minimized
            {
              throw Problem("切换前目标窗口的最小化状态已变化。")
            }
            if requiresConfirmation
              && (!item.closable || (kind == .closeAll && !current.items.allSatisfy(\.closable)))
            {
              throw Problem("有窗口已不允许关闭。")
            }
            let front = driver.front
            // A switch by the user during snapshot() cannot authorize follow-up
            // input via a successful "already focused" result.
            try verifySource(front)
            let button =
              requiresConfirmation ? try driver.prepareButton(kind, to: item, in: owner) : nil
            return (item, front == pid && current.verifiedFocus == item.id, button)
          }

          let step: CheckedTarget
          if kind == .closeAll && completed > 0 && completed == accepted
            && accepted == closeAttempts
          {
            try verifySource(driver.front)
            step = try await inspectNextClose(
              within: verifyMS,
              check: {
                try verifySource(driver.front)
                try validateOwner(using: driver)
              }, read: inspect)
          } else {
            step = try inspect()
          }
          let item = step.item
          if try alreadyDone(item, focused: step.focused) {
            return .init(message: "窗口已经处于所需状态。", sent: nil, completed: 1, total: 1)
          }
          try Task.checkCancellation()
          do {
            if let button = step.button {
              try button(markSent)
            } else {
              try driver.send(kind, to: item, in: owner, markSent: markSent)
            }
            if requiresConfirmation {
              // markSent timestamps the attempt. Only a successful AXPress
              // return acknowledges dispatch, never the effect of the action.
              guard closeAttempts == accepted + 1 else { throw Problem("未能核实关闭请求，已停止。") }
              accepted += 1
            }
          } catch is WindowRaisePending {
            // An activation can time out after delivery, and some apps
            // do not implement AXRaise. Only a real focus readback can
            // settle this. Never assume success or repeat a request.
            guard sent != nil, [.focus, .next, .previous].contains(kind) else {
              throw Problem("无法核实切换请求，已停止。")
            }
          }
          var changed = false
          pending.removeValue(forKey: item.id)
          let duration =
            kind == .fullscreen || item.fullscreen == true ? max(verifyMS, 1800) : verifyMS
          try await verify(within: duration) {
            guard driver.isCurrent(owner) else { throw WindowInstanceLost() }
            let after: WindowSnapshot<ID>
            do {
              after = try driver.snapshot(owner)
            } catch let transient as WindowReadInProgress {
              reads.transient += 1
              throw transient
            }
            guard !after.modal else { throw Problem("应用正在等待确认，请手动处理对话框。") }
            if requiresConfirmation && !driver.isCurrent(owner) { throw WindowInstanceLost() }
            if requiresConfirmation && after.find(item.id) == nil {
              changed = !after.matches(pending)
              return true
            }
            guard let observed = after.find(item.id) else { throw Problem("窗口已变化，无法核实结果。") }
            switch kind {
            case .close, .closeAll: return false
            case .zoom: return observed.frame != nil && observed.frame != item.frame
            case .focus, .next, .previous:
              // Browsers and tabbed editors may retain the same AXWindow
              // across document changes. A matching handle alone is unsafe.
              guard observed.title == item.title else { throw Problem("切换时窗口标题已变化，请重新指定目标。") }
              if let requestedTitle,
                try after.actionWindow(title: requestedTitle, foreground: true) != item.id
              {
                throw Problem("窗口标题已变化，无法核实目标。")
              }
              guard driver.isCurrent(owner) else { throw WindowInstanceLost() }
              let front = driver.front
              let focused = after.verifiedFocus == item.id
              reads.snapshots += 1
              if front == pid { reads.frontTarget += 1 }
              if focused { reads.focusTarget += 1 }
              if after.mainOnly { reads.mainOnly += 1 }
              if after.focused == nil { reads.missing += 1 }
              if front == pid && focused { reads.both += 1 }
              if let front { try verifySource(front) }
              return front == pid && focused && observed.minimized != true
            case .minimize: return observed.title == item.title && observed.minimized == true
            case .restore:
              guard observed.title == item.title, !observed.restoreOnly else { return false }
              return item.minimized == true
                ? observed.minimized == false : observed.fullscreen == false
            case .fullscreen: return observed.fullscreen == true
            default: return false
            }
          }
          completed += 1
          if changed { throw Problem("窗口列表另有变化，未继续操作。") }
        }
      }
      let message =
        kind == .activate
        ? "已激活 \(owner.name)。" : "已" + summary
      return .init(
        message: message, sent: sent, completed: completed, total: count,
        acceptedCloseRequests: accepted, focusReads: reads)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      guard let sent else { throw error }
      var progress = ""
      var detail = error.localizedDescription
      var exited = false
      var lastWindow = false
      if requiresConfirmation {
        if accepted > completed {
          progress = count == 1 ? "已发送关闭请求。" : "已发送 \(accepted)/\(count) 个关闭请求。"
        }
        if completed > 0 { progress += "已核实关闭 \(completed)/\(count) 个窗口。" }
        if closeAttempts > accepted { progress += "本次已尝试发送关闭请求。" }
        // Never reinterpret an AX error, a permission failure, or a timeout
        // as an exit. Only the original application's lifecycle can prove it.
        if error is WindowInstanceLost && accepted == completed + 1 && closeAttempts == accepted {
          switch try await driver.settleExit(owner, within: verifyMS) {
          case .terminated:
            exited = true
            // Closing one named window while others remain is not a last-window close.
            lastWindow = pending.isEmpty && accepted == count
            detail =
              lastWindow
              ? "原应用已退出，未能单独核实最后一个窗口是否关闭。"
              : "原应用已退出，未能核实其余窗口的状态，已停止操作。"
          case .replacement: detail = "检测到应用实例或进程已变化，未能核实原窗口状态。"
          case .permissionDenied: detail = "辅助功能权限不可用，未能核实窗口状态。"
          case .unavailable: break
          }
        }
      }
      return .init(
        message: progress + detail, sent: sent, completed: completed, total: count,
        interrupted: !lastWindow, acceptedCloseRequests: accepted, observedTermination: exited,
        focusReads: reads)
    }
  }

  // AXWindows and the next window's close button may be temporarily
  // unavailable while the previous, verified close is settling. Never wait
  // out a modal sheet, changed target, permission error or user takeover.
  private func inspectNextClose<T>(
    within ms: Double, check: () throws -> Void, read: () throws -> T
  ) async throws -> T {
    // A slow AX read consumes the spacing itself. Do not add another
    // 24–96 ms after a 120 ms IPC timeout. For immediate invalid references
    // the six retry slots are at 24, 72, 144, 240, 336 and 432 ms.
    let deadline = min(created + 30_000, Latency.now() + min(ms, 600))
    func checkDeadline() throws {
      try check()
      guard Latency.now() < deadline else {
        throw Problem("复查剩余窗口超时，未继续发送关闭请求。")
      }
    }
    var retries = 0
    while true {
      try Task.checkCancellation()
      if retries > 0 { try checkDeadline() }
      let started = Latency.now()
      let item: T
      do {
        item = try read()
      } catch let transient as WindowReadInProgress {
        try Task.checkCancellation()
        try check()
        let now = Latency.now()
        let next = started + Double(min(96, 24 * (retries + 1)))
        guard retries < 6, max(now, next) < deadline else { throw transient.closeFailure }
        retries += 1
        if next > now { try await Task.sleep(for: .milliseconds(next - now)) }
        continue
      }
      if retries > 0 { try checkDeadline() }
      return item
    }
  }

  private func validateOwner<D: WindowDriver>(using driver: D) throws {
    if let requestedApp,
      requiresConfirmation || [.activate, .focus, .next, .previous].contains(kind)
    {
      guard try WindowOwner.match(requestedApp, among: driver.running) == owner else {
        throw Problem("目标应用实例已变化，未继续操作。")
      }
    }
    guard driver.isCurrent(owner), !needsFront || driver.front == pid else {
      throw Problem("应用已切换或进程已变化，未继续操作。")
    }
  }

  private func alreadyDone(_ item: ManagedWindow<ID>, focused: Bool) throws -> Bool {
    switch kind {
    case .focus, .next, .previous: return focused && item.minimized != true
    case .minimize: return item.minimized == true
    case .restore: return item.minimized == false && item.fullscreen == false
    case .fullscreen: return item.fullscreen == true
    case .zoom:
      guard item.frame != nil else { throw Problem("无法核对缩放前的窗口尺寸。") }
      return false
    default: return false
    }
  }

  private func verify(within ms: Double, _ observed: () throws -> Bool) async throws {
    let deadline = Latency.now() + ms
    repeat {
      try Task.checkCancellation()
      do {
        if try observed() { return }
      } catch is WindowReadInProgress {
        // A just-closed window can disappear between AXWindows and its
        // attributes. Retry only the observation, never the mutation.
      }
      if Latency.now() >= deadline { break }
      try await Task.sleep(nanoseconds: 24_000_000)
    } while true
    throw Problem("尚未核实操作结果，已停止且不会重复发送。")
  }
}

struct WindowReadInProgress: LocalizedError {
  // Fixed field groups only. Never include window titles, handles or values.
  enum Site: String {
    case application = "应用窗口列表"
    case focus = "焦点控件"
    case top = "焦点控件所属窗口"
    case listed = "列表中的窗口"
    case target = "目标窗口"
    case button = "关闭按钮"
  }
  var site: Site?
  var invalidated = false
  var closeFailure: Problem {
    let group = site?.rawValue ?? "窗口信息"
    let reason = invalidated ? "\(group)的引用已失效" : "未能读取\(group)"
    return Problem("\(reason)，未继续发送关闭请求。请重新核对剩余窗口。")
  }

  var errorDescription: String? { "窗口正在变化或应用未及时响应，请稍后重试。" }
}

struct WindowRaisePending: Error {}

/// Select exactly one request before the first write. Only a known read-only
/// or unsupported attribute may fall back from an AX probe to AppKit.
struct WindowActivation {
  var allowAX = false
  var sourcePID: pid_t?

  enum Delivery { case requested, uncertain }

  func request(
    targetPID: pid_t, hostPID: pid_t, current: () -> Bool, trusted: () -> Bool,
    prepareAX: () throws -> (() -> AXError)?, markSent: () throws -> Void,
    native: () -> Bool
  ) throws -> Delivery {
    try Task.checkCancellation()
    guard targetPID > 0, targetPID != hostPID, current() else { throw WindowInstanceLost() }
    if allowAX, let sourcePID, sourcePID > 0, sourcePID != hostPID, sourcePID != targetPID,
      trusted(), let send = try prepareAX()
    {
      try Task.checkCancellation()
      guard trusted(), current() else { throw Problem("辅助功能权限或目标应用已变化。") }
      try markSent()
      switch send() {
      case .success: return .requested
      case .cannotComplete, .failure: return .uncertain
      default: throw Problem("应用未接受前台切换请求，已停止操作。")
      }
    }
    try Task.checkCancellation()
    guard current() else { throw WindowInstanceLost() }
    try markSent()
    guard native() else { throw Problem("应用未能切换到前台。") }
    return .requested
  }
}

private struct MacWindows: WindowDriver {
  typealias ID = AXUIElement
  var activation = WindowActivation()
  var running: [WindowOwner] { WindowOwner.running() }
  var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

  // NSRunningApplication equality includes process identity, even for apps
  // whose launch dates are unavailable or when the OS has reused their PID.
  func isCurrent(_ owner: WindowOwner) -> Bool {
    guard let app = owner.instance, let pid = owner.pid, !app.isTerminated,
      app.processIdentifier == pid, let current = NSRunningApplication(processIdentifier: pid)
    else { return false }
    return app.isEqual(current)
  }

  func exitObservation(_ owner: WindowOwner) -> WindowExitObservation {
    guard AXIsProcessTrusted() else { return .permissionDenied }
    // isCurrent and send bound this retained instance to the original PID
    // before AXPress. Use the stored PID even if the terminated app no longer
    // publishes one.
    guard let original = owner.instance, let pid = owner.pid, pid > 0 else { return .unavailable }
    if let current = NSRunningApplication(processIdentifier: pid), !current.isEqual(original) {
      return .replacement
    }
    // Do not limit this veto to regular/targetable apps. A newly launched
    // instance may not yet have become a regular foreground app.
    for live in NSWorkspace.shared.runningApplications
    where !live.isTerminated && !live.isEqual(original) {
      if owner.couldReplace(
        pid: live.processIdentifier, name: live.localizedName, bundle: live.bundleIdentifier,
        url: live.bundleURL)
      {
        return .replacement
      }
    }
    return original.isTerminated ? .terminated : .unavailable
  }

  private func application(at url: URL) -> WindowOwner? {
    let path = url.resolvingSymlinksInPath().standardizedFileURL
    let files = FileManager.default
    guard path.isFileURL, path.pathExtension.lowercased() == "app",
      let bundle = Bundle(url: path), let identifier = bundle.bundleIdentifier,
      identifier != Bundle.main.bundleIdentifier, WindowOwner.canTarget(identifier),
      let info = bundle.infoDictionary, info["CFBundlePackageType"] as? String == "APPL",
      (info["LSUIElement"] as? NSNumber)?.boolValue != true,
      (info["LSBackgroundOnly"] as? NSNumber)?.boolValue != true,
      let executable = bundle.executableURL, files.isExecutableFile(atPath: executable.path),
      let attrs = try? files.attributesOfItem(atPath: path.path),
      let file = attrs[.systemFileNumber] as? NSNumber
    else { return nil }
    return WindowOwner(
      pid: nil, name: files.displayName(atPath: path.path), bundle: identifier,
      url: path, launch: nil, fileID: file.uint64Value)
  }

  func installed(named name: String) throws -> WindowOwner? {
    let wanted = WindowOwner.key(name)
    let bundle = WindowOwner.aliases[wanted] ?? (wanted.contains(".") ? name : nil)
    if let bundle {
      let urls = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundle)
      let apps = Set(urls.map { $0.resolvingSymlinksInPath() }).compactMap(application)
      if let found = try WindowOwner.match(name, among: apps) { return found }
      if WindowOwner.aliases[wanted] != nil { return nil }
    }
    // Resolve names locally. Never interpret spoken text as a path, URL,
    // executable, or command. Utilities and nested app folders are included.
    let files = FileManager.default
    let roots =
      files.urls(
        for: .applicationDirectory, in: [.localDomainMask, .systemDomainMask, .userDomainMask])
      + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications")]
    var matches: [URL: WindowOwner] = [:]
    for root in roots {
      guard
        let entries = files.enumerator(
          at: root, includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else { continue }
      for case let url as URL in entries {
        try Task.checkCancellation()
        if entries.level >= 3 { entries.skipDescendants() }
        guard url.pathExtension.lowercased() == "app",
          WindowOwner.key(url.lastPathComponent) == wanted
            || WindowOwner.key(files.displayName(atPath: url.path)) == wanted,
          let app = application(at: url), let path = app.url
        else { continue }
        matches[path] = app
      }
    }
    return try WindowOwner.match(name, among: Array(matches.values))
  }

  func activate(_ owner: WindowOwner, markSent: () throws -> Void) async throws -> pid_t {
    try Task.checkCancellation()
    if let pid = owner.pid {
      // A timed-out write can still take effect. The caller verifies the
      // retained instance and foreground PID without attempting a retry.
      _ = try bringForward(owner, markSent: markSent)
      return pid
    }
    guard let url = owner.url, application(at: url) == owner else {
      throw Problem("应用已变化，未打开。")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    config.createsNewApplicationInstance = false
    config.promptsUserIfNeeded = false
    try Task.checkCancellation()
    try markSent()
    guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: config),
      app.bundleIdentifier == owner.bundle,
      app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == url,
      !app.isTerminated, app.processIdentifier > 0
    else { throw Problem("系统未能核实指定应用的启动结果。") }
    return app.processIdentifier
  }

  private func bringForward(_ owner: WindowOwner, markSent: () throws -> Void) throws
    -> WindowActivation.Delivery
  {
    try Task.checkCancellation()
    guard let app = owner.instance, let pid = owner.pid, pid > 0, pid != getpid(),
      app.activationPolicy == .regular, WindowOwner.canTarget(app.bundleIdentifier),
      isCurrent(owner)
    else { throw Problem("目标应用已变化。") }
    if app.isHidden {
      try markSent()
      _ = app.unhide()
    }
    try Task.checkCancellation()
    if app.isActive { return .requested }
    return try activation.request(
      targetPID: pid, hostPID: getpid(), current: { isCurrent(owner) },
      trusted: { AXIsProcessTrusted() },
      prepareAX: {
        let root = AXUIElementCreateApplication(pid)
        let key = kAXFrontmostAttribute as CFString
        guard belongs(root, to: owner), AXUIElementSetMessagingTimeout(root, 0.12) == .success
        else { throw Problem("无法核对切换目标，已停止操作。") }
        var writable: DarwinBoolean = false
        switch AXUIElementIsAttributeSettable(root, key, &writable) {
        case .success where writable.boolValue:
          return { AXUIElementSetAttributeValue(root, key, kCFBooleanTrue) }
        case .success, .attributeUnsupported, .notImplemented: return nil
        default: throw Problem("无法核实应用是否可切到前台，已停止操作。")
        }
      }, markSent: markSent, native: { app.activate(options: []) })
  }

  private func attributes(_ node: ID, _ names: [String], at site: WindowReadInProgress.Site) throws
    -> [AnyObject]
  {
    try Task.checkCancellation()
    AXUIElementSetMessagingTimeout(node, 0.12)
    var values: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &values)
    if status == .invalidUIElement || status == .cannotComplete {
      throw WindowReadInProgress(site: site, invalidated: status == .invalidUIElement)
    }
    guard status == .success, let fields = values as? [AnyObject], fields.count == names.count
    else { throw Problem("应用未能及时返回窗口信息，已停止操作。") }
    return fields
  }

  private func element(_ object: AnyObject) -> ID? {
    guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
    return (object as! ID)
  }

  private func belongs(_ node: ID, to owner: WindowOwner) -> Bool {
    var pid: pid_t = 0
    return AXUIElementGetPid(node, &pid) == .success && pid == owner.pid
  }

  private func frame(_ position: AnyObject, _ size: AnyObject) -> CGRect? {
    var p = CGPoint.zero
    var s = CGSize.zero
    guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
      AXValueGetValue(position as! AXValue, .cgPoint, &p),
      AXValueGetValue(size as! AXValue, .cgSize, &s), p.x.isFinite, p.y.isFinite,
      s.width.isFinite, s.height.isFinite, s.width > 1, s.height > 1
    else { return nil }
    return CGRect(origin: p, size: s)
  }

  func snapshot(_ owner: WindowOwner) throws -> WindowSnapshot<ID> {
    guard AXIsProcessTrusted() else { throw Problem("请先在系统设置中允许 EMV 使用辅助功能。") }
    guard isCurrent(owner), let pid = owner.pid else { throw WindowInstanceLost() }
    let root = AXUIElementCreateApplication(pid)
    let a = try attributes(
      root, ["AXWindows", "AXFocusedWindow", "AXMainWindow", "AXFocusedUIElement"], at: .application
    )
    let main = element(a[2])
    let actualFocus = element(a[1])
    let focus = actualFocus ?? main
    let windows: [ID]
    if let listed = a[0] as? [ID] {
      windows = listed
    } else {
      // A missing AXWindows value is not proof that a close succeeded.
      // Accept an empty list only when a second AX query confirms zero.
      var count: CFIndex = -1
      guard focus == nil,
        AXUIElementGetAttributeValueCount(root, "AXWindows" as CFString, &count) == .success,
        count == 0
      else { throw Problem("无法完整读取这个应用的窗口列表。") }
      windows = []
    }
    var snapshot = WindowSnapshot<ID>(
      items: [], focused: focus, mainOnly: actualFocus == nil && main != nil)
    // A save sheet can be attached to a window without being a separate
    // AXWindows entry. AXWindow still names the parent in this case.
    if let active = element(a[3]), belongs(active, to: owner), active != focus {
      func blocking(_ state: [AnyObject]) -> Bool {
        guard let role = state[0] as? String else { return false }
        return WindowRole.classify(
          role: role, subrole: state[1] as? String, modal: state[2] as? Bool,
          focused: true, main: false) == .blocking
      }
      let properties = ["AXRole", "AXSubrole", "AXModal"]
      let state = try attributes(active, properties + ["AXTopLevelUIElement"], at: .focus)
      if blocking(state) {
        snapshot.modal = true
      } else if let top = element(state[3]), top != focus, top != main, top != active,
        belongs(top, to: owner)
      {
        snapshot.modal = blocking(try attributes(top, properties, at: .top))
      }
    }
    var seen = Set<ID>()
    for window in windows {
      guard belongs(window, to: owner), seen.insert(window).inserted else {
        throw Problem("窗口身份异常，已停止操作。")
      }
      let fields = try attributes(
        window,
        [
          "AXRole", "AXSubrole", "AXModal", "AXTitle", "AXMinimized", "AXFullScreen",
          "AXPosition", "AXSize", "AXCloseButton", "AXFocused", "AXMain",
        ], at: .listed)
      guard let role = fields[0] as? String else { throw Problem("无法确认窗口类型。") }
      let classification = WindowRole.classify(
        role: role, subrole: fields[1] as? String, modal: fields[2] as? Bool,
        focused: focus == window || fields[9] as? Bool == true,
        main: main == window || fields[10] as? Bool == true, minimized: fields[4] as? Bool)
      switch classification {
      case .blocking:
        snapshot.modal = true
        continue
      case .auxiliary: continue
      case .standard, .minimizedDialog: break
      }
      snapshot.items.append(
        ManagedWindow(
          id: window, title: fields[3] as? String ?? "", frame: frame(fields[6], fields[7]),
          minimized: fields[4] as? Bool, fullscreen: fields[5] as? Bool,
          closable: classification == .standard && element(fields[8]) != nil,
          restoreOnly: classification == .minimizedDialog))
    }
    if let focus, snapshot.find(focus) == nil { snapshot.modal = true }
    return snapshot
  }

  func send(
    _ kind: WindowOperation, to item: ManagedWindow<ID>, in owner: WindowOwner,
    markSent: () throws -> Void
  ) throws {
    guard AXIsProcessTrusted(), isCurrent(owner), belongs(item.id, to: owner),
      !item.restoreOnly || (kind == .restore && item.minimized == true)
    else {
      throw Problem("权限或目标应用已变化。")
    }
    let window = item.id
    AXUIElementSetMessagingTimeout(window, 0.18)
    func set(_ key: String, _ value: Bool) throws {
      try Task.checkCancellation()
      try markSent()
      guard AXUIElementSetAttributeValue(window, key as CFString, value as CFBoolean) == .success
      else { throw Problem("应用未接受窗口调整，已停止操作。") }
    }
    try Task.checkCancellation()
    switch kind {
    case .focus, .next, .previous:
      if item.minimized == true { try set("AXMinimized", false) }
      guard try bringForward(owner, markSent: markSent) == .requested else {
        throw WindowRaisePending()
      }
      try Task.checkCancellation()
      guard AXIsProcessTrusted(), isCurrent(owner), belongs(window, to: owner) else {
        throw Problem("辅助功能权限或目标应用已变化。")
      }
      try markSent()
      switch AXUIElementPerformAction(window, "AXRaise" as CFString) {
      case .success: break
      case .actionUnsupported, .notImplemented, .cannotComplete, .failure:
        throw WindowRaisePending()
      default: throw Problem("应用未将指定窗口置顶。")
      }
    case .minimize: try set("AXMinimized", true)
    case .restore:
      if item.minimized == true {
        try set("AXMinimized", false)
      } else if item.fullscreen == true {
        try set("AXFullScreen", false)
      } else {
        throw Problem("没有可还原的最小化或全屏状态。")
      }
    case .fullscreen: try set("AXFullScreen", true)
    case .zoom, .close, .closeAll:
      let button = try prepareButton(kind, to: item, in: owner)
      try button(markSent)
    case .list, .activate: throw Problem("此操作无须发送窗口事件。")
    }
  }

  func prepareButton(_ kind: WindowOperation, to item: ManagedWindow<ID>, in owner: WindowOwner)
    throws -> WindowButtonPress
  {
    let window = item.id
    guard [.zoom, .close, .closeAll].contains(kind), !item.restoreOnly,
      AXIsProcessTrusted(), isCurrent(owner), belongs(window, to: owner)
    else { throw Problem("权限或目标应用已变化。") }
    let key = kind == .zoom ? "AXZoomButton" : "AXCloseButton"
    var properties = [key, "AXTitle", "AXModal"]
    if kind == .closeAll { properties.append("AXSheets") }
    let fields = try attributes(window, properties, at: .target)
    if kind == .closeAll, let sheets = fields[3] as? NSArray, sheets.count > 0 {
      throw Problem("应用正在等待确认，请手动处理对话框。")
    }
    guard let button = element(fields[0]), belongs(button, to: owner),
      (fields[1] as? String ?? "") == item.title, fields[2] as? Bool != true
    else { throw Problem("窗口已变化或不支持这项操作。") }
    let control = try attributes(
      button, ["AXRole", "AXSubrole", "AXEnabled", "AXWindow"], at: .button)
    guard control[0] as? String == "AXButton", (control[1] as? String ?? key) == key,
      control[2] as? Bool == true, element(control[3]) == window
    else { throw Problem("窗口按钮不可用，请检查是否有待处理的对话框。") }
    return { markSent in
      guard AXIsProcessTrusted(), isCurrent(owner), belongs(window, to: owner),
        belongs(button, to: owner)
      else { throw Problem("权限或目标应用已变化。") }
      try Task.checkCancellation()
      try markSent()
      guard AXUIElementPerformAction(button, "AXPress" as CFString) == .success else {
        throw Problem("窗口操作未获确认，已停止且不会重复发送。")
      }
    }
  }
}
