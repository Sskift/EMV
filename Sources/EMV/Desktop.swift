import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceCore

// Only a category, never the window title, a control name or its contents.
enum ScanIssue: String {
  case structure = "控件树读取失败"
  case attributes = "控件属性读取失败"
  case budget = "已达扫描上限"
}

struct Scene {
  var pid: pid_t
  var app: String
  var bundle: String
  var window: AXUIElement?
  // For named documents, a tab switch can change content without changing the AXWindow.
  var requiredTitle: String?
  // Process-local only. These values must never be included in a model request.
  var scannedTitle: String? = nil
  var scanComplete = false
  var scanIssue: ScanIssue?
  // Local-only records. Never include an AX object or control value in a
  // message to a service. A non-empty set denotes the *only* missing fields.
  var missingSubroles: Set<AXUIElement> = []
  // Only the initial, post-activation calculator scan may retain this local
  // evidence. No Calculator expression values or guessed labels are read.
  struct CalculatorRead {
    let owner: NSRunningApplication
    var groups = [AXUIElement: [AXUIElement]]()
    var gaps = [AXUIElement: (name: String, frame: CGRect)]()
    var firstKey: AXUIElement?
    // Unlike missingSubroles this also remembers the failed object IDs
    // alongside a lower-priority label failure. Never itself a proof.
    var possibleSubroles: Set<AXUIElement>? = []
    func uniqueKeypad(for node: AXUIElement) throws -> AXUIElement {
      let parents = groups.filter { $0.value.contains(node) }
      guard parents.count == 1, let pad = parents.first?.key else {
        throw Problem("无法核实原键盘，未发送操作。")
      }
      return pad
    }
  }
  var calculatorRead: CalculatorRead?
  // Keep the activated instance and keypad even after the tree becomes complete.
  var calculatorLock: (owner: NSRunningApplication, pad: AXUIElement)?
  // Recovering the first key inside press() is local to that call. Pin the
  // original keypad here, before dispatch, so the next scan cannot lose
  // the binding just because a complete tree became available meanwhile.
  mutating func bindFirstKey(_ id: Int) throws -> Scene {
    var remaining = self
    guard let read = calculatorRead, calculatorLock == nil, read.firstKey == nil,
      let node = refs[id], bundle == "com.apple.calculator",
      let item = targets.first(where: { $0.id == id }),
      LocalizedButton.isKeypadButton(item, bundle: bundle)
    else { return remaining }
    let pad = try read.uniqueKeypad(for: node)
    calculatorRead?.firstKey = node
    remaining.calculatorRead = nil
    remaining.calculatorLock = (read.owner, pad)
    return remaining
  }
  var numberedSelection: Int? = nil
  // Only a dedicated, local number overlay can mint an unnamed binding.
  // Never reinterpret an arbitrary empty label as a safe button.
  struct UnnamedButton {
    fileprivate let node: AXUIElement
    fileprivate let parent: AXUIElement
    fileprivate let frame: CGRect
  }
  var unnamedButtons: [Int: UnnamedButton] = [:]
  func isUnnamedNumber(_ id: Int) -> Bool { unnamedButtons[id] != nil }
  func validUnnamedNumber(_ target: Target) -> Bool {
    guard let binding = unnamedButtons[target.id], let node = refs[target.id],
      CFEqual(node, binding.node), binding.frame == target.frame,
      target.name.isEmpty, target.role == "AXButton", !blockingSheet
    else { return false }
    return true
  }
  var blockingSheet = false
  var directChildren: [AXUIElement]? = nil
  var uncheckedChildren: Set<AXUIElement> = []
  var targets: [Target] = []
  var refs: [Int: AXUIElement] = [:]
  var checkedStates: [Int: Bool] = [:]
  var cost: Double = 0
  var rect: CGRect = .zero
  var captured = Latency.now()
  var browser: Bool {
    [
      "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "org.mozilla.firefox",
      "com.microsoft.edgemac", "com.brave.Browser", "com.openai.atlas", "com.vivaldi.Vivaldi",
      "com.operasoftware.Opera",
    ].contains(bundle)
  }
  static func front(_ app: NSRunningApplication) -> Scene {
    Scene(
      pid: app.processIdentifier, app: app.localizedName ?? "App",
      bundle: app.bundleIdentifier ?? "")
  }
  func verifyResolvedWindow(
    _ original: AXUIElement, owner: NSRunningApplication, drive: Bool, enabled: Bool
  ) throws {
    try Task.checkCancellation()
    guard owner.processIdentifier == pid, !owner.isTerminated else {
      throw Problem("目标应用已退出或重新启动，请重新指定应用。")
    }
    if drive {
      guard enabled else { throw Problem("桌面控制已关闭，未继续操作。") }
      guard AXIsProcessTrusted() else { throw Problem("辅助功能权限不可用，未继续操作。") }
      guard let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated,
        front.processIdentifier == pid, owner.isEqual(front)
      else { throw Problem("前台应用已变化，未继续操作。请重新选定目标应用。") }
    }
    guard let window else {
      let reason = scanIssue?.rawValue ?? "未能核实目标窗口"
      throw Problem("\(reason)，未向控件发送输入。请保持目标窗口可见，再试一次。")
    }
    guard CFEqual(original, window) else {
      throw Problem("目标窗口已切换，未继续操作。请指定要操作的窗口标题。")
    }
  }
  // Selecting text need not change the control tree. Use one anchored scan
  // after positive range readback. Other actions may actually redraw the
  // controls, so keep the bounded polling path until they change.
  @MainActor func refreshForPlan(
    context: Scene, afterSelection pin: Delivery.SelectionPin?,
    validate: (Scene) async throws -> Void, read: (Scene) async -> Scene
  ) async throws -> Scene {
    try Task.checkCancellation()
    if let pin {
      let next = await read(self)
      try Task.checkCancellation()
      try pin.checkRefresh(from: self, to: next)
      return next
    }
    var current = self
    for delay in [25, 65, 130] {
      try await Task.sleep(for: .milliseconds(delay))
      try await validate(current)
      current = await read(context)
      try Task.checkCancellation()
      if current.targets != targets { break }
    }
    return current
  }
  /// Drop control labels and handles but keep every constraint on the
  /// window. In particular a sheet may have been present before OCR began.
  func windowOnly(frame: CGRect? = nil) -> Scene {
    var scope = self
    scope.targets = []
    scope.refs = [:]
    scope.checkedStates = [:]
    scope.numberedSelection = nil
    scope.unnamedButtons = [:]
    scope.scanComplete = false
    scope.scanIssue = nil
    scope.missingSubroles = []
    scope.calculatorRead = nil
    scope.calculatorLock = nil
    if let frame { scope.rect = frame }
    return scope
  }
  func checked(forControl control: AXUIElement? = nil) throws {
    try Task.checkCancellation()
    guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
      pid != ProcessInfo.processInfo.processIdentifier
    else { throw Problem("前台应用已变化，操作取消") }
    guard AXIsProcessTrusted() else { throw Problem("请先授予 EMV 辅助功能权限") }
    try Desktop.verifyWindow(self, forControl: control)
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      throw Problem("前台应用已变化，操作取消")
    }
    try Task.checkCancellation()
  }
}

struct Delivery: Sendable {
  // Immutable process-local references, never model input. Keep for at most
  // the next step of this command, including any intervening approval.
  struct SelectionPin: @unchecked Sendable {
    fileprivate let owner: NSRunningApplication
    fileprivate let window: AXUIElement
    fileprivate let editor: AXUIElement
    fileprivate let role: String
    fileprivate let subrole: String?
    fileprivate let count: Int
    func checkRefresh(from previous: Scene, to current: Scene) throws {
      guard let front = NSWorkspace.shared.frontmostApplication, owner.isEqual(front),
        AXIsProcessTrusted(), !IsSecureEventInputEnabled(), !owner.isTerminated,
        previous.pid == owner.processIdentifier,
        current.pid == previous.pid, current.bundle == previous.bundle,
        previous.window == window, current.window == window,
        previous.scannedTitle == current.scannedTitle, !current.blockingSheet
      else { throw Problem("全选后目标窗口已变化，未继续操作。") }
    }
  }
  enum SelectionResult: Sendable {
    case verified, alreadySelected, empty, shortcutOnly
    var confirmed: Bool { self == .verified || self == .alreadySelected }
  }
  let route: String
  let sent: Double?
  let selection: SelectionResult?
  let pin: SelectionPin?
  init(
    _ route: String, at sent: Double? = nil, selection: SelectionResult? = nil,
    pin: SelectionPin? = nil
  ) {
    self.route = route
    self.sent = sent
    self.selection = selection
    self.pin = pin
  }
}

enum Desktop {
  /// Start the operating-system call before first showing a panel. Cold AppKit
  /// window ordering can otherwise delay a ready AX action by a full frame.
  /// Consent and all main-actor guards must finish before starting this task.
  @MainActor static func dispatch(
    _ action: Action, _ scene: Scene, point: CGPoint,
    afterSelection: Delivery.SelectionPin? = nil,
    draw: () -> Void
  ) async throws -> Delivery {
    try Task.checkCancellation()
    let task = Task.detached(priority: .userInitiated) {
      try Desktop.execute(action, scene, point: point, afterSelection: afterSelection)
    }
    return try await withTaskCancellationHandler {
      draw()
      return try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  static let tag: Int64 = 0x454d_565f
  static let editable: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
  static let roles: Set<String> = editable.union([
    "AXButton", "AXMenuButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
    "AXDisclosureTriangle", "AXSwitch", "AXTab", "AXCell", "AXRow", "AXMenuItem",
    "AXSegmentedControl",
  ])
  private static func read(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
  }
  private static func attributes(
    _ node: AXUIElement, _ keys: [String], rootGap: (([AXUIElement]?) -> Void)? = nil
  ) -> [AnyObject]? {
    var raw: CFArray?
    let status = AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &raw)
    if status == .cannotComplete && raw == nil { rootGap?(nil) }
    guard status == .success,
      let values = raw as? [AnyObject], values.count == keys.count
    else { return nil }
    return values
  }
  // Multiple-attribute reads can succeed while individual fields time out.
  // Unsupported and genuinely absent optional fields are normal on macOS.
  static func attributeError(_ value: AnyObject) -> AXError? {
    guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError
    else { return nil }
    var error = AXError.success
    guard AXValueGetValue(value as! AXValue, .axError, &error) else { return .illegalArgument }
    return error == .attributeUnsupported || error == .noValue || error == .notImplemented
      ? nil : error
  }
  static func failed(_ value: AnyObject) -> Bool { attributeError(value) != nil }

  // Only an ordinary failed lookup or a timeout on an unused field can be
  // irrelevant. Invalid elements, permission failures and unknown errors stop.
  private static func fieldLocal(_ value: AnyObject) -> Bool {
    guard let error = attributeError(value) else { return true }
    return error == .cannotComplete || error == .failure
  }
  // Some controls fail a batch lookup for AXSubrole, but answer the
  // individual query. An explicit "not supported" or "no value" is different
  // from a timeout. Do not turn an unknown result into an absent subrole.
  static func exactSubrole(_ node: AXUIElement) -> AnyObject? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(node, "AXSubrole" as CFString, &value) {
    case .success: return value as? NSString
    case .attributeUnsupported, .noValue, .notImplemented: return NSNull()
    default: return nil
    }
  }
  // nil means an unreadable higher-priority label; "" means no label.
  // Once a non-empty name is known, lower-priority fields cannot change it.
  private static func controlName(_ values: [AnyObject], order: [Int], checkErrors: Bool) -> String?
  {
    for index in order {
      if checkErrors && failed(values[index]) { return nil }
      if let value = values[index] as? String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
      }
    }
    return ""
  }
  private static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
    element(read(e, attr))
  }
  private static func element(_ object: CFTypeRef?) -> AXUIElement? {
    guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
    return (object as! AXUIElement)
  }
  private static func isCloseButton(_ role: String, _ subrole: String?) -> Bool {
    role == "AXCloseButton" || subrole == "AXCloseButton"
  }
  private static func blocking(_ role: String, _ subrole: String?) -> Bool {
    role == "AXSheet" || role == "AXDialog" || role == "AXSystemDialog"
      || subrole == "AXDialog" || subrole == "AXSystemDialog" || subrole == "AXSheet"
  }
  private static func belongs(_ parent: AnyObject, _ top: AnyObject, to expected: AXUIElement)
    -> Bool
  {
    guard !failed(parent), !failed(top) else { return false }
    let window = element(parent)
    let level = element(top)
    guard window != nil || absent(parent), level != nil || absent(top) else { return false }
    guard let owner = level ?? window, CFEqual(owner, expected) else { return false }
    return window.map { CFEqual($0, expected) } ?? true
  }
  // AXSheets is optional. An attached save sheet can already be present
  // on the first read. Check only direct children, never their titles,
  // values or descendants. Stop on a timeout instead of assuming absence.
  private static func noSheet(_ children: [AXUIElement], limit: Int = 2048) -> Bool {
    let start = Latency.now()
    guard children.count <= limit else { return false }
    for child in children {
      guard !Task.isCancelled, Latency.now() - start < 75 else { return false }
      AXUIElementSetMessagingTimeout(child, 0.045)
      guard let state = attributes(child, ["AXRole", "AXSubrole", "AXModal"]),
        !state.contains(where: failed), let role = state[0] as? String,
        !blocking(role, state[1] as? String), state[2] as? Bool != true
      else { return false }
    }
    return true
  }
  // A sheet may keep AXFocusedWindow pointing at the parent. AXMainWindow is
  // weaker still and must be corroborated by the actual focused element.
  fileprivate static func verifyWindow(_ scene: Scene, forControl control: AXUIElement?) throws {
    guard let expected = scene.window, !scene.blockingSheet else {
      throw Problem("缺少目标窗口或出现了对话框，请处理后重试。")
    }
    let root = AXUIElementCreateApplication(scene.pid)
    AXUIElementSetMessagingTimeout(root, 0.075)
    guard let a = attributes(root, ["AXFocusedWindow", "AXMainWindow", "AXFocusedUIElement"]),
      !failed(a[0]), !failed(a[2]), let current = element(a[0]) ?? element(a[1]),
      CFEqual(current, expected)
    else { throw Problem("无法确认当前焦点窗口，操作取消。") }
    try checkWindowState(current, scene: scene, control: control)
    guard let active = element(a[2]) else {
      guard element(a[0]) != nil else { throw Problem("请先聚焦目标窗口，再试一次。") }
      return
    }
    if CFEqual(active, expected) { return }
    AXUIElementSetMessagingTimeout(active, 0.075)
    let fields = ["AXRole", "AXSubrole", "AXModal", "AXWindow", "AXTopLevelUIElement"]
    guard let f = attributes(active, fields), !f.prefix(3).contains(where: failed),
      let role = f[0] as? String, role != "AXWindow", !blocking(role, f[1] as? String),
      f[2] as? Bool != true, belongs(f[3], f[4], to: expected)
    else { throw Problem("焦点已变化或出现了对话框，请先聚焦目标窗口。") }
  }

  private static func checkWindowState(
    _ current: AXUIElement, scene: Scene, control: AXUIElement?, editing: Bool = false
  ) throws {
    AXUIElementSetMessagingTimeout(current, 0.075)
    var keys = ["AXRole", "AXSubrole", "AXModal", "AXMinimized", "AXSheets", "AXTitle"]
    if scene.directChildren != nil { keys.append("AXChildren") }
    let extra = keys.count
    if editing { keys += ["AXProtectedContent", "AXHidden", "AXVisible"] }
    guard let w = attributes(current, keys), !w.prefix(6).contains(where: failed),
      !editing
        || (flag(w[extra], false) && flag(w[extra + 1], false) && flag(w[extra + 2], true)
          && (absent(w[1]) || w[1] is String) && flag(w[2], false) && flag(w[3], false)
          && (absent(w[4]) || w[4] is NSArray)
          && (scene.directChildren == nil || absent(w[6]) || w[6] is [AXUIElement])),
      w[0] as? String == "AXWindow", !blocking("AXWindow", w[1] as? String),
      w[2] as? Bool != true, w[3] as? Bool != true, (w[4] as? NSArray)?.count ?? 0 == 0
    else { throw Problem("目标窗口已最小化、出现了对话框或无法核实，请检查后重试。") }
    // Two tabs can reuse the same window and all of its toolbar controls.
    if (scene.requiredTitle != nil || scene.directChildren != nil || scene.scannedTitle != nil)
      && w[5] as? String != (scene.requiredTitle ?? scene.scannedTitle)
    {
      throw Problem("文档或标签已经变化，操作取消。")
    }
    // AppKit may attach a sheet directly below its parent without exposing
    // AXSheets. Recheck additions and direct children a partial scan missed.
    if let previous = scene.directChildren {
      guard !failed(w[6]) else { throw Problem("无法核实窗口内的对话框，已停止。") }
      let live = w[6] as? [AXUIElement] ?? []
      if !scene.uncheckedChildren.isEmpty,
        !noSheet(live.filter { scene.uncheckedChildren.contains($0) })
      {
        throw Problem("无法核实窗口内的对话框，请先检查窗口或重新显示编号。")
      }
      if live != previous {
        // Even a previously complete tree can gain a second matching control
        // during model inference, confirmation or AX action discovery.
        if let control {
          guard scene.numberedSelection != nil else {
            throw Problem("窗口控件列表已变化，请重新指定目标或显示编号。")
          }
          if previous.contains(control), !live.contains(control) {
            throw Problem("原编号对应的控件已消失，请重新显示编号。")
          }
        }
        let known = Set(previous)
        guard noSheet(live.filter { !known.contains($0) }, limit: 8)
        else { throw Problem("窗口内容已变化或出现了对话框，请检查后重试。") }
      }
    }
  }
  static func title(of window: AXUIElement) -> String? {
    read(window, "AXTitle") as? String
  }
  static func window(of pid: pid_t) -> AXUIElement? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.075)
    return element(root, "AXFocusedWindow") ?? element(root, "AXMainWindow")
  }
  static func frame(_ p: AnyObject?, _ s: AnyObject?) -> CGRect? {
    guard let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
    else { return nil }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &pt),
      AXValueGetValue(s as! AXValue, .cgSize, &sz),
      sz.width > 1, sz.height > 1, pt.x.isFinite, pt.y.isFinite
    else { return nil }
    return CGRect(origin: pt, size: sz)
  }
  static func frameOf(_ e: AXUIElement) -> CGRect? {
    frame(read(e, "AXPosition"), read(e, "AXSize"))
  }
  static func privateName(_ name: String) -> Bool {
    ScreenText.isPrivate(name)
  }

  static let fields = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXHelp", "AXPosition", "AXSize",
    "AXEnabled", "AXChildren", "AXPlaceholderValue", "AXProtectedContent", "AXModal",
  ]
  static func scan(
    _ context: Scene, budget: Double = 145, activatedCalculator: NSRunningApplication? = nil
  ) -> Scene {
    guard budget > 0, let owner = activatedCalculator, context.bundle == "com.apple.calculator",
      let expected = context.window, !context.rect.isEmpty, context.requiredTitle?.isEmpty == false,
      context.scannedTitle == nil, context.calculatorLock == nil
    else {
      return collect(
        context, budget: budget, matching: nil, activatedCalculator: activatedCalculator)
    }
    var empty = context.windowOnly()
    empty.window = nil
    let start = Latency.now()
    guard ownsCalculator(owner, context) else { return empty }
    var timeout = false
    var roots: [AXUIElement]?
    let first = collect(
      context, budget: budget, matching: nil, activatedCalculator: owner,
      rootGap: {
        timeout = true
        roots = $0
      })
    guard timeout else {
      guard first.window == expected, first.scannedTitle == context.requiredTitle,
        first.rect == context.rect, ownsCalculator(owner, first)
      else { return empty }
      return first
    }
    // Only an explicitly timed-out root read can reach here. Require a
    // unique original window and exact focus before and after one re-read.
    // Do not repeat activation or chain another activation recovery.
    let deadline = min(start + budget, Latency.now() + 65)
    func anchored(_ scene: Scene) -> Bool {
      var pid: pid_t = 0
      guard Latency.now() < deadline, ownsCalculator(owner, scene),
        AXUIElementGetPid(expected, &pid) == .success, pid == scene.pid
      else { return false }
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.03)
      guard let state = attributes(app, ["AXWindows", "AXFocusedWindow", "AXMainWindow"]),
        !state.contains(where: failed), state[0] as? [AXUIElement] == [expected],
        element(state[1]) == expected, absent(state[2]) || element(state[2]) == expected,
        (try? scene.checked(forControl: expected)) != nil,
        frameOf(expected) == context.rect, ownsCalculator(owner, scene)
      else { return false }
      return Latency.now() < deadline
    }
    guard anchored(context) else { return empty }
    let remaining = deadline - Latency.now()
    guard remaining > 0 else { return empty }
    var second = collect(context, budget: remaining, matching: nil, rootGap: { _ in })
    guard second.window == expected, second.scannedTitle == context.requiredTitle,
      second.rect == context.rect, !second.blockingSheet, !second.targets.isEmpty,
      second.scanComplete || !second.missingSubroles.isEmpty,
      let live = second.directChildren, !live.isEmpty, Set(live).count == live.count,
      roots.map({ $0 == live }) ?? true, noSheet(live), Latency.now() < deadline
    else { return empty }
    // Do not permit physical click fallback after this recovery, even on
    // a complete tree. Subsequent steps retain the same process and keypad.
    var keys = [(AXUIElement, Target)]()
    for item in second.targets where LocalizedButton.isKeypadButton(item, bundle: second.bundle) {
      guard let node = second.refs[item.id] else { return empty }
      keys.append((node, item))
    }
    guard let key = keys.first?.0, let pad = element(key, "AXParent"),
      verifiedCalculatorKeys(keys, scene: second, deadline: deadline),
      anchored(second)
    else { return empty }
    second.calculatorLock = (owner, pad)
    return second
  }

  // A confirmed switch must be followed by actual focused-window evidence.
  // AXMainWindow can contradict the plan but never establish focus by itself.
  private static func focusedRoot(
    _ scene: Scene, rootGap: (([AXUIElement]?) -> Void)?
  ) -> AXUIElement? {
    guard let rootGap else { return window(of: scene.pid) }
    let app = AXUIElementCreateApplication(scene.pid)
    AXUIElementSetMessagingTimeout(app, 0.045)
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, "AXFocusedWindow" as CFString, &value)
    if status == .success { return element(value) }
    guard status == .cannotComplete, value == nil else { return nil }
    let main = AXUIElementCopyAttributeValue(app, "AXMainWindow" as CFString, &value)
    if main == .success {
      guard let known = element(value), known == scene.window else { return nil }
    } else {
      guard value == nil,
        main == .noValue || main == .attributeUnsupported || main == .cannotComplete
      else { return nil }
    }
    rootGap(nil)
    return nil
  }

  /// Use only on an explicit "show numbers" request. Keep the original
  /// window and document pinned across the extra read. Never fall back to
  /// whichever window or tab happened to acquire focus in the meantime.
  static func numberedScene(_ context: Scene) -> Scene {
    numberedScene(context, missing: nil)
  }

  private static func numberedScene(
    _ context: Scene, missing: ((Scene.UnnamedButton) -> Void)?
  ) -> Scene {
    let empty = context.windowOnly()
    let title = context.requiredTitle ?? context.scannedTitle
    guard let original = context.window, context.numberedSelection == nil,
      context.directChildren != nil || title != nil,
      context.scannedTitle.map({ $0 == title }) ?? true, numberScope(context)
    else { return empty }
    var pinned = empty
    pinned.requiredTitle = title
    let scene = collect(pinned, budget: 145, matching: nil, numbered: true, missing: missing)
    guard let live = scene.window, CFEqual(live, original), scene.scannedTitle == title,
      numberScope(scene)
    else { return empty }
    return scene
  }

  /// The foreground app can change before the system hit test has caught
  /// up. Only an explicit number request with one otherwise proven button
  /// can retry that read. Do not rerun the scan or any action.
  static func numbersAfterActivation(_ context: Scene) async -> Scene {
    let start = Latency.now()
    let deadline = start + 240
    let original = NSWorkspace.shared.frontmostApplication
    var missing: Scene.UnnamedButton?
    let first = numberedScene(context) { missing = $0 }
    guard first.targets.isEmpty, first.scanComplete, let binding = missing,
      let original, original.processIdentifier == first.pid, Latency.now() + 16 < deadline
    else { return first }
    let node = binding.node
    let rect = binding.frame
    func current() -> Bool {
      guard !Task.isCancelled, Latency.now() < deadline, !original.isTerminated,
        AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        let front = NSWorkspace.shared.frontmostApplication, original.isEqual(front),
        (front.bundleIdentifier ?? "") == first.bundle
      else { return false }
      return true
    }
    func sameScope() -> Bool {
      guard current(), (try? first.checked(forControl: node)) != nil, current(),
        let parent = unnamedParent(node, rect: rect, in: first),
        CFEqual(parent, binding.parent), current(),
        let children = read(parent, "AXChildren") as? [AXUIElement], children.contains(node)
      else { return false }
      return current()
    }
    guard sameScope(), Latency.now() + 16 < deadline else { return first }
    do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return first }
    guard sameScope() else { return first }
    let point = CGPoint(x: rect.midX, y: rect.midY)
    guard let found = hit(at: point, deadline: deadline), current(),
      let anchor = try? liveAnchor(node, hit: found, scene: first, unnamed: true),
      sameScope(), (try? first.checked(forControl: anchor)) != nil, current()
    else { return first }
    var result = first
    result.targets = [Target(1, "", "AXButton", rect)]
    result.refs[1] = node
    result.unnamedButtons[1] = binding
    result.captured = Latency.now()
    result.cost = result.captured - start
    return result
  }

  private static func numberScope(_ scene: Scene) -> Bool {
    guard !Task.isCancelled, !IsSecureEventInputEnabled(),
      let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated,
      front.processIdentifier == scene.pid, (front.bundleIdentifier ?? "") == scene.bundle,
      (try? scene.checked()) != nil
    else { return false }
    return true
  }

  private static func absent(_ value: AnyObject) -> Bool {
    value is NSNull
      || (CFGetTypeID(value) == AXValueGetTypeID()
        && AXValueGetType(value as! AXValue) == .axError && !failed(value))
  }

  // Empty means an empty string or an explicitly absent optional field.
  // Errors, malformed attributes, hidden/disabled buttons, nonstandard
  // subroles (including window controls) and protected elements are excluded.
  private static func unnamedParent(
    _ node: AXUIElement, rect: CGRect, in scene: Scene
  ) -> AXUIElement? {
    var pid: pid_t = 0
    var names: CFArray?
    let keys = fields + ["AXWindow", "AXTopLevelUIElement", "AXHidden", "AXVisible", "AXParent"]
    guard let window = scene.window, scene.rect.contains(rect),
      AXUIElementGetPid(node, &pid) == .success, pid == scene.pid,
      AXUIElementCopyActionNames(node, &names) == .success,
      (names as? [String])?.contains("AXPress") == true,
      let a = attributes(node, keys), !a.contains(where: failed)
    else { return nil }
    let chrome = [
      "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton",
    ]
    guard a[0] as? String == "AXButton", a[7] as? Bool == true,
      [1, 2, 3, 4, 9].allSatisfy({ absent(a[$0]) || a[$0] as? String == "" }),
      [10, 11, 14].allSatisfy({ absent(a[$0]) || a[$0] as? Bool == false }),
      absent(a[15]) || a[15] as? Bool == true, frame(a[5], a[6]) == rect,
      absent(a[8]) || a[8] is [AXUIElement],
      let owner = element(a[12]), CFEqual(owner, window),
      absent(a[13]) || CFEqual(a[13], window),
      let parent = element(a[16]), !CFEqual(parent, node),
      let roots = scene.directChildren, roots.contains(node) == CFEqual(parent, window),
      let buttons = attributes(window, chrome),
      buttons.allSatisfy({ absent($0) || (element($0) != nil && !CFEqual($0, node)) })
    else { return nil }
    return parent
  }
  /// Diagnostic only. No values, titles, element references, positions or
  /// typed text are included in the result. Use the production traversal.
  static func keypadReadout(_ context: Scene) throws -> [String: Int] {
    var report = [String: Int]()
    func count(_ field: String) { report[field, default: 0] += 1 }
    let scene = collect(context, budget: 145, matching: nil, failure: count)
    try scene.checked()
    report["controls"] = scene.targets.count
    report["complete"] = scene.scanComplete ? 1 : 0
    report["scan_us"] = Int(scene.cost * 1000)
    if let issue = scene.scanIssue { count("initial_" + String(describing: issue)) }
    guard
      let action = try LocalizedButton.resolve("点击等号", bundle: scene.bundle, targets: scene.targets)
        ?? Router.route("点击等号", in: scene.targets),
      let id = action.id, let selected = scene.targets.first(where: { $0.id == id }),
      let original = scene.refs[id]
    else {
      count("no_candidate")
      return report
    }
    let tokens = LocalizedButton.verificationTokens(for: selected, bundle: scene.bundle)
    let again = collect(scene, budget: 240, matching: tokens, failure: count)
    try again.checked()
    report["matches"] = again.targets.count
    report["verify_us"] = Int(again.cost * 1000)
    report["same"] = again.refs[1].map { CFEqual($0, original) ? 1 : 0 } ?? 0
    if let issue = again.scanIssue { count("recheck_" + String(describing: issue)) }
    return report
  }

  // Normal discovery has a small latency and payload budget. For a name-based
  // click on a partial tree, do a bounded second pass retaining only matches.
  private static func collect(
    _ context: Scene, budget: Double, matching tokens: Set<String>?,
    activatedCalculator: NSRunningApplication? = nil,
    rootGap: (([AXUIElement]?) -> Void)? = nil,
    numbered: Bool = false,
    missing: ((Scene.UnnamedButton) -> Void)? = nil,
    failure: ((String) -> Void)? = nil
  )
    -> Scene
  {
    var scene = context
    scene.calculatorRead = nil
    scene.refs = [:]
    scene.checkedStates = [:]
    scene.targets = []
    scene.numberedSelection = nil
    scene.unnamedButtons = [:]
    scene.scannedTitle = nil
    scene.scanComplete = false
    scene.scanIssue = nil
    scene.missingSubroles = []
    scene.blockingSheet = false
    scene.directChildren = nil
    scene.uncheckedChildren = []
    scene.window = nil
    scene.rect = .zero
    let start = Latency.now()
    guard !Task.isCancelled, AXIsProcessTrusted(), let w = focusedRoot(context, rootGap: rootGap),
      context.window.map({ CFEqual($0, w) }) ?? true
    else { return scene }
    if budget <= 0 {
      AXUIElementSetMessagingTimeout(w, 0.075)
      guard let a = attributes(w, ["AXPosition", "AXSize", "AXChildren", "AXTitle", "AXSheets"]),
        !a[2...].contains(where: failed), scene.requiredTitle.map({ $0 == a[3] as? String }) ?? true
      else { return scene }
      scene.window = w
      scene.scannedTitle = a[3] as? String
      scene.rect = frame(a[0], a[1]) ?? .zero
      let children = a[2] as? [AXUIElement] ?? []
      scene.directChildren = children
      scene.blockingSheet = (a[4] as? NSArray)?.count ?? 0 != 0 || !noSheet(children)
      scene.captured = Latency.now()
      scene.cost = scene.captured - start
      return scene
    }
    scene.window = w
    if let app = activatedCalculator, scene.calculatorLock == nil,
      ownsCalculator(app, scene)
    {
      scene.calculatorRead = .init(owner: app)
    }
    let maxNodes = tokens == nil ? 750 : 1800
    let maxQueue = tokens == nil ? 950 : maxNodes
    let maxTargets = tokens == nil ? 160 : 2
    var queue = [w]
    var i = 0
    var gaps = Set<AXUIElement>()
    var subroleOnly = true
    var retries = 0
    var unnamed = [(AXUIElement, CGRect)]()
    var parents = [AXUIElement: AXUIElement]()
    var duplicate = false
    var seen = Set<AXUIElement>()
    while i < queue.count && i < maxNodes && scene.targets.count < maxTargets
      && (i == 0 || Latency.now() - start < budget)
      && !Task.isCancelled
    {
      let node = queue[i]
      i += 1
      guard seen.insert(node).inserted else { continue }
      AXUIElementSetMessagingTimeout(node, 0.045)
      guard var a = attributes(node, fields, rootGap: i == 1 ? rootGap : nil) else {
        failure?("missing_role_or_batch")
        scene.scanIssue = .structure
        if i == 1 { scene.window = nil }
        continue
      }
      if i == 1, let rootGap,
        attributeError(a[0]) == .cannotComplete || attributeError(a[2]) == .cannotComplete,
        a.filter(failed).count == 1,
        failed(a[0]) || a[0] as? String == "AXWindow",
        failed(a[2]) || a[2] as? String == context.requiredTitle,
        absent(a[1]) || a[1] as? String == "AXStandardWindow",
        [10, 11].allSatisfy({ absent(a[$0]) || a[$0] as? Bool == false }),
        frame(a[5], a[6]) == context.rect, let children = a[8] as? [AXUIElement],
        !children.isEmpty, Set(children).count == children.count, noSheet(children)
      {
        scene.window = nil
        rootGap(children)
        return scene
      }
      guard let role = a[0] as? String else {
        failure?("missing_role_or_batch")
        scene.scanIssue = .structure
        if i == 1 { scene.window = nil }
        continue
      }
      if attributeError(a[1]) == .failure, retries < 3, Latency.now() - start < budget {
        retries += 1
        if let subrole = exactSubrole(node) { a[1] = subrole }
      }
      if i == 1, rootGap != nil {
        guard role == "AXWindow", absent(a[1]) || a[1] as? String == "AXStandardWindow",
          [10, 11].allSatisfy({ absent(a[$0]) || a[$0] as? Bool == false })
        else {
          scene.window = nil
          return scene
        }
      }
      if i == 1 {
        guard !failed(a[2]) else {
          scene.scanIssue = .attributes
          scene.window = nil
          return scene
        }
        scene.scannedTitle = a[2] as? String
        scene.rect = frame(a[5], a[6]) ?? .zero
        scene.directChildren = a[8] as? [AXUIElement] ?? []
        scene.uncheckedChildren = Set(scene.directChildren ?? [])
        if let expected = scene.requiredTitle, expected != scene.scannedTitle {
          scene.window = nil
          return scene
        }
      }
      if !scene.uncheckedChildren.isEmpty && !failed(a[1]) && !failed(a[11]) {
        scene.uncheckedChildren.remove(node)
      }
      if blocking(role, a[1] as? String) || a[11] as? Bool == true {
        scene.blockingSheet = true
        scene.targets.removeAll()
        scene.refs.removeAll()
        scene.checkedStates.removeAll()
        break
      }
      let hasErrors = a.contains(where: failed)
      if scene.calculatorRead != nil {
        if hasErrors {
          // A missing help, description or placeholder can qualify only
          // below a known, nonempty title. No unknown safety attributes.
          let titled = (a[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
          if a.indices.contains(where: {
            failed(a[$0]) && $0 != 1 && !(titled?.isEmpty == false && [3, 4, 9].contains($0))
          }) {
            scene.calculatorRead?.possibleSubroles = nil
          } else if failed(a[1]) {
            // A skipped subtree might contain another key. Even an
            // otherwise inert leaf must not expose a conflicting alias.
            let name = controlName(a, order: [2, 3, 9, 4], checkErrors: true) ?? ""
            if absent(a[8]) || (a[8] as? [AXUIElement])?.isEmpty == true,
              !name.isEmpty, LocalizedButton.keypadAliases(for: name, bundle: scene.bundle) == nil
            {
              scene.calculatorRead?.possibleSubroles?.insert(node)
            } else {
              scene.calculatorRead?.possibleSubroles = nil
            }
          }
        }
        if hasErrors && !a.allSatisfy(fieldLocal) {
          // Permission changes and invalid object errors are not timing gaps.
          scene.calculatorRead = nil
        } else if role == "AXButton", a[7] as? Bool == true,
          ![5, 6, 8, 10, 11].contains(where: { failed(a[$0]) }),
          [10, 11].allSatisfy({ absent(a[$0]) || a[$0] as? Bool == false }),
          [2, 3, 4, 9].allSatisfy({ absent(a[$0]) || failed(a[$0]) || a[$0] is String }),
          absent(a[1]) || failed(a[1]) || a[1] as? String == "",
          let rect = frame(a[5], a[6]), scene.rect.contains(rect),
          let name = controlName(a, order: [2, 3, 9, 4], checkErrors: false),
          name.isEmpty
            || (hasErrors
              && LocalizedButton.keypadAliases(
                for: name, bundle: scene.bundle) != nil)
        {
          scene.calculatorRead?.gaps[node] = (name, rect)
        }
      }
      if hasErrors {
        if failed(a[1]), fieldLocal(a[1]), !a.dropFirst(2).contains(where: failed) {
          gaps.insert(node)
        } else {
          subroleOnly = false
        }
        if let failure {
          for index in a.indices where failed(a[index]) { failure(fields[index]) }
        }
        // Discovery still triggers a bounded, alias-aware second pass.
        // Only that pass may prove an errored field irrelevant to this name.
        if failed(a[8]) {
          scene.scanIssue = .structure
          continue
        }
        let unsafe = failed(a[1]) || failed(a[10]) || failed(a[11]) || !a.allSatisfy(fieldLocal)
        if unsafe || (i == 1 && (failed(a[5]) || failed(a[6]))) {
          if scene.scanIssue == nil { scene.scanIssue = .attributes }
          continue
        }
        if tokens == nil && scene.scanIssue == nil { scene.scanIssue = .attributes }
      }
      guard role != "AXSecureTextField",
        a[1] as? String != "AXSecureTextField", a[10] as? Bool != true,
        !isCloseButton(role, a[1] as? String)
      else { continue }
      if let children = a[8] as? [AXUIElement] {
        if scene.calculatorRead != nil, role == "AXGroup", (10...48).contains(children.count),
          Set(children).count == children.count
        {
          scene.calculatorRead?.groups[node] = children
        }
        let room = maxQueue - queue.count
        if children.count > room && scene.scanIssue == nil { scene.scanIssue = .budget }
        if missing != nil {
          for child in children.prefix(room) {
            if parents.updateValue(node, forKey: child) != nil { duplicate = true }
          }
        }
        queue.append(contentsOf: children.prefix(room))
      } else if !(a[8] is NSNull)
        && (CFGetTypeID(a[8]) != AXValueGetTypeID() || AXValueGetType(a[8] as! AXValue) != .axError)
      {
        // A malformed child list cannot stand in for a leaf. The only
        // remaining AX errors here denote explicitly absent attributes.
        failure?("invalid_children")
        scene.scanIssue = .structure
      }
      guard roles.contains(role), (a[7] as? Bool) != false else { continue }
      // Skip offscreen controls before decoding labels. If eligibility is
      // unknown, only a definite name mismatch can rule out a second target.
      let uncertain = hasErrors && (failed(a[5]) || failed(a[6]) || failed(a[7]))
      let bounds = uncertain ? nil : frame(a[5], a[6])
      if !uncertain {
        guard let bounds, scene.rect.contains(CGPoint(x: bounds.midX, y: bounds.midY))
        else { continue }
      }
      guard let name = controlName(a, order: [2, 3, 9, 4], checkErrors: hasErrors) else {
        if scene.scanIssue == nil { scene.scanIssue = .attributes }
        continue
      }
      if numbered, name.isEmpty, !hasErrors, role == "AXButton", a[7] as? Bool == true,
        missing == nil || absent(a[1]) || a[1] as? String == "",
        let rect = bounds, unnamed.count < maxTargets
      {
        unnamed.append((node, rect))
      }
      guard !name.isEmpty, !privateName(name), tokens?.contains(Router.token(name)) ?? true else {
        continue
      }
      guard let rect = bounds else {
        if scene.scanIssue == nil { scene.scanIssue = .attributes }
        continue
      }
      let id = scene.targets.count + 1
      scene.targets.append(Target(id, name, role, rect))
      scene.refs[id] = node
      if tokens == nil, let value = checkedState(node, role: role) {
        scene.checkedStates[id] = value
      }
    }
    if i < queue.count && scene.scanIssue == nil && !scene.blockingSheet {
      scene.scanIssue = .budget
    }
    if subroleOnly, !gaps.isEmpty, gaps.count <= 4, i == queue.count,
      scene.scanIssue == .attributes, !scene.blockingSheet, !Task.isCancelled
    {
      scene.missingSubroles = gaps
    }
    scene.scanComplete = scene.scanIssue == nil && !scene.blockingSheet && !Task.isCancelled
    // Append after ordinary controls so their IDs and scan budget stay
    // unchanged. A number permits neither dispatch nor a coordinate fallback.
    if numbered && !scene.blockingSheet {
      for (node, rect) in unnamed {
        guard scene.targets.count < maxTargets, !Task.isCancelled, Latency.now() - start < 240,
          AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
          NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid
        else { break }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let probe = positionProbe(point)
        guard probe.status == .success, let hit = probe.element else {
          // A different hit, a malformed reply, revoked permission and
          // structural failures are never candidates for another probe.
          if let missing, !duplicate, scene.scanComplete, scene.targets.isEmpty, unnamed.count == 1,
            probe.element == nil, probe.status == .noValue || probe.status == .cannotComplete,
            let parent = parents[node]
          {
            missing(.init(node: node, parent: parent, frame: rect))
          }
          continue
        }
        guard (try? liveAnchor(node, hit: hit, scene: scene, unnamed: true)) != nil,
          let parent = unnamedParent(node, rect: rect, in: scene)
        else { continue }
        let id = scene.targets.count + 1
        scene.targets.append(Target(id, "", "AXButton", rect))
        scene.refs[id] = node
        scene.unnamedButtons[id] = .init(node: node, parent: parent, frame: rect)
      }
    }
    scene.captured = Latency.now()
    scene.cost = scene.captured - start
    return scene
  }

  private static func ownsCalculator(_ owner: NSRunningApplication, _ scene: Scene) -> Bool {
    guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      scene.bundle == "com.apple.calculator", owner.processIdentifier == scene.pid,
      !owner.isTerminated, owner.bundleIdentifier == scene.bundle,
      let app = NSWorkspace.shared.frontmostApplication, owner.isEqual(app), !app.isTerminated,
      app.processIdentifier == scene.pid, app.bundleIdentifier == scene.bundle,
      app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
        == "/System/Applications/Calculator.app"
    else { return false }
    return true
  }

  /// At most one extra observation, before any keypad input. Constrain the
  /// read to the exact application instance, window, board and children seen
  /// on activation. No recovery from a missing tree or an ambiguous label.
  static func calculatorAfterActivation(_ text: String, in first: Scene) async -> Scene? {
    guard let evidence = first.calculatorRead, !evidence.gaps.isEmpty,
      first.numberedSelection == nil, first.unnamedButtons.isEmpty,
      first.scanIssue != .structure, !first.blockingSheet, let window = first.window,
      first.scannedTitle?.isEmpty == false, first.calculatorLock == nil,
      let roots = first.directChildren, !roots.isEmpty,
      first.requiredTitle.map({ $0 == first.scannedTitle }) ?? true,
      ExplicitSequence.missingCalculatorKeys(text, bundle: first.bundle, in: first.targets)
    else { return nil }
    let known = first.targets.filter { LocalizedButton.isKeypadButton($0, bundle: first.bundle) }
    let groups = evidence.groups.filter { _, keys in
      keys.contains(where: { evidence.gaps[$0] != nil })
        && known.allSatisfy { item in first.refs[item.id].map(keys.contains) == true }
    }
    guard groups.count == 1, let (pad, keys) = groups.first else { return nil }
    // A label skipped because its subrole failed still counts against
    // uniqueness, even if it vanishes from the subsequent read.
    var claimed = Set(first.targets.map(\.token))
    for (node, gap) in evidence.gaps where !gap.name.isEmpty && !first.refs.values.contains(node) {
      guard keys.contains(node),
        let aliases = LocalizedButton.keypadAliases(for: gap.name, bundle: first.bundle),
        claimed.isDisjoint(with: aliases)
      else { return nil }
      claimed.formUnion(aliases)
    }
    let owner = evidence.owner
    let deadline = min(first.captured + 145, first.captured - first.cost + 240)
    func current() -> Bool {
      let now = Latency.now()
      return first.captured <= now && now < deadline && ownsCalculator(owner, first)
    }
    func scoped() -> Bool {
      guard current(), (try? first.checked(forControl: pad)) != nil,
        let a = attributes(pad, ["AXChildren", "AXRole", "AXModal", "AXProtectedContent"]),
        !a.contains(where: failed), a[0] as? [AXUIElement] == keys, a[1] as? String == "AXGroup",
        [2, 3].allSatisfy({ absent(a[$0]) || a[$0] as? Bool == false })
      else { return false }
      return current()
    }
    guard scoped(), Latency.now() + 16 < deadline else { return nil }
    do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return nil }
    guard scoped() else { return nil }
    let remaining = deadline - Latency.now()
    guard remaining > 0 else { return nil }
    var fresh = scan(first, budget: remaining)
    guard current(), let live = fresh.window, CFEqual(window, live),
      fresh.scannedTitle == first.scannedTitle, fresh.directChildren == roots,
      fresh.rect == first.rect, !fresh.blockingSheet,
      fresh.scanComplete || !fresh.missingSubroles.isEmpty,
      let plan = try? ExplicitSequence.parse(text, bundle: fresh.bundle, in: fresh.targets),
      plan.boundKeypad,
      (try? plan.preflight(in: fresh.targets, checked: fresh.checkedStates)) != nil
    else { return nil }
    // Discovery IDs are per scan. Never substitute a new control, even if
    // the new object happens to have the same index, name and position.
    for old in first.targets {
      guard let ref = first.refs[old.id],
        let item = fresh.targets.first(where: { fresh.refs[$0.id] == ref }),
        item.name == old.name, item.role == old.role, item.frame == old.frame,
        first.checkedStates[old.id] == fresh.checkedStates[item.id]
      else { return nil }
    }
    for (node, gap) in evidence.gaps where !gap.name.isEmpty {
      guard let item = fresh.targets.first(where: { fresh.refs[$0.id] == node }),
        gap.name == item.name, gap.frame == item.frame, item.role == "AXButton"
      else { return nil }
    }
    var selected = [(AXUIElement, Target)]()
    var recovered = false
    for index in plan.steps.indices {
      guard current(),
        case .click(let id) = try? plan.action(at: index, in: fresh.targets, checked: [:]),
        let item = fresh.targets.first(where: { $0.id == id }), let node = fresh.refs[id],
        keys.contains(node)
      else { return nil }
      if !first.refs.values.contains(node) {
        guard let gap = evidence.gaps[node], gap.frame == item.frame,
          gap.name.isEmpty || gap.name == item.name
        else { return nil }
        recovered = true
      }
      if index == 0 {
        guard let hit = hit(at: item.center, deadline: deadline),
          let anchor = try? liveAnchor(node, hit: hit, scene: fresh),
          (try? fresh.checked(forControl: anchor)) != nil, current()
        else { return nil }
      }
      var actions: CFArray?
      var pid: pid_t = 0
      guard AXUIElementGetPid(node, &pid) == .success, pid == first.pid,
        AXUIElementCopyActionNames(node, &actions) == .success,
        (actions as? [String])?.contains("AXPress") == true,
        let a = attributes(
          node,
          [
            "AXEnabled", "AXHidden", "AXVisible", "AXWindow", "AXTopLevelUIElement", "AXParent",
            "AXPosition", "AXSize",
          ]),
        !a.contains(where: failed), a[0] as? Bool == true,
        absent(a[1]) || a[1] as? Bool == false, absent(a[2]) || a[2] as? Bool == true,
        belongs(a[3], a[4], to: window), element(a[5]) == pad, frame(a[6], a[7]) == item.frame
      else { return nil }
      selected.append((node, item))
    }
    guard recovered, current(),
      verifiedCalculatorKeys(selected, scene: fresh, deadline: deadline), scoped()
    else { return nil }
    fresh.calculatorLock = (owner, pad)
    return fresh
  }

  /// Calculator can fail to return subroles outside the keypad even when all
  /// keys are readable. Only the original system application and a complete,
  /// live keypad qualify for a narrower uniqueness check. A partial keypad
  /// cannot certify itself just because the requested label was present.
  private static func verifiedKeypad(
    _ node: AXUIElement, target: Target, scene: Scene
  ) -> Bool {
    guard !scene.missingSubroles.isEmpty || scene.calculatorLock != nil else { return false }
    return verifiedCalculatorKeys([(node, target)], scene: scene)
  }

  private static func verifiedCalculatorKeys(
    _ requested: [(AXUIElement, Target)], scene: Scene, deadline: Double? = nil
  )
    -> Bool
  {
    let start = Latency.now()
    guard let node = requested.first?.0,
      requested.allSatisfy({ LocalizedButton.isKeypadButton($0.1, bundle: scene.bundle) }),
      !IsSecureEventInputEnabled(),
      let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
      app.processIdentifier == scene.pid, app.bundleIdentifier == scene.bundle,
      app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
        == "/System/Applications/Calculator.app",
      let parent = element(node, "AXParent")
    else { return false }
    AXUIElementSetMessagingTimeout(parent, 0.045)
    guard let keys = read(parent, "AXChildren") as? [AXUIElement],
      (10...48).contains(keys.count), Set(keys).count == keys.count, keys.contains(node),
      scene.missingSubroles.isDisjoint(with: keys)
    else { return false }
    let bindings = requested.map { node, target in
      (node, target.name, LocalizedButton.verificationTokens(for: target, bundle: scene.bundle))
    }
    let digits = Set((0...9).map(String.init))
    var found = Set<String>()
    var displays = Set<String>()
    var selected = Set<AXUIElement>()
    for key in keys {
      guard !Task.isCancelled, Latency.now() < min(start + 100, deadline ?? .infinity)
      else { return false }
      AXUIElementSetMessagingTimeout(key, 0.045)
      guard
        let values = attributes(
          key, ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXModal", "AXProtectedContent"]),
        !values.contains(where: failed), let role = values[0] as? String,
        !blocking(role, values[1] as? String), !isCloseButton(role, values[1] as? String),
        values[1] as? String != "AXSecureTextField",
        values[4] as? Bool != true, values[5] as? Bool != true
      else { return false }
      // macOS adds a separate display above the input after Equals.
      // Check identities only. Never request either expression's value.
      if role == "AXScrollArea" {
        guard let id = read(key, "AXIdentifier") as? String,
          id == "StandardInputView" || id == "StandardResultView",
          displays.insert(id).inserted
        else { return false }
        continue
      }
      guard role == "AXButton",
        let name = controlName(values, order: [2, 3], checkErrors: true), !name.isEmpty
      else { return false }
      if digits.contains(name) {
        guard found.insert(name).inserted else { return false }
      }
      let token = Router.token(name)
      for (expected, label, aliases) in bindings where aliases.contains(token) {
        guard CFEqual(expected, key), name == label, selected.insert(key).inserted
        else { return false }
      }
    }
    guard selected.count == bindings.count, found == digits, displays.contains("StandardInputView"),
      !Task.isCancelled,
      read(parent, "AXChildren") as? [AXUIElement] == keys
    else { return false }
    return true
  }

  private enum Selection { case original, keypad }

  // During activation an extra field can fail on the discovery pass.
  // Require two consecutive reads with the *same* remaining external gaps,
  // and no new ones. The full read must preserve every known target.
  // Never call press(), dispatch() or an AX action from this recovery.
  private static func settledKeypad(
    _ node: AXUIElement, first: Scene, second: Scene
  ) -> (owner: NSRunningApplication, pad: AXUIElement)? {
    guard let evidence = first.calculatorRead, evidence.firstKey == node,
      first.scanIssue == .attributes, second.scanIssue == .attributes,
      let original = evidence.possibleSubroles, original.count <= 4,
      !second.missingSubroles.isEmpty, second.missingSubroles.isSubset(of: original),
      evidence.gaps.keys.allSatisfy({ first.refs.values.contains($0) }),
      let window = first.window, let roots = first.directChildren, !roots.isEmpty,
      first.scannedTitle?.isEmpty == false, !first.blockingSheet,
      let pad = element(node, "AXParent"), let keys = evidence.groups[pad],
      keys.contains(node), original.isDisjoint(with: keys)
    else { return nil }
    let deadline = min(first.captured + 145, first.captured - first.cost + 240)
    func stable(_ read: Scene) -> Bool {
      guard let w = read.window, CFEqual(window, w), read.scannedTitle == first.scannedTitle,
        read.directChildren == roots, read.rect == first.rect, !read.blockingSheet,
        read.calculatorRead?.groups[pad] == keys, read.calculatorRead?.gaps.isEmpty == true,
        read.calculatorRead?.possibleSubroles == read.missingSubroles,
        read.missingSubroles == second.missingSubroles, ownsCalculator(evidence.owner, read),
        (try? read.checked(forControl: node)) != nil
      else { return false }
      let now = Latency.now()
      return first.captured <= now && now < deadline
    }
    guard stable(second) else { return nil }
    let finish = min(deadline, Latency.now() + 65)
    let remaining = finish - Latency.now()
    guard remaining > 0 else { return nil }
    let proof = collect(
      first, budget: remaining, matching: nil, activatedCalculator: evidence.owner)
    guard stable(proof), proof.scanIssue == .attributes else { return nil }
    for item in first.targets {
      guard let ref = first.refs[item.id],
        let next = proof.targets.first(where: { proof.refs[$0.id] == ref }),
        next.name == item.name, next.role == item.role, next.frame == item.frame,
        first.checkedStates[item.id] == proof.checkedStates[next.id]
      else { return nil }
    }
    // A previously unread external object may now be visible. It must
    // not be a keypad alias in any role, or an unrelated new object.
    var resolved = original.subtracting(second.missingSubroles)
    for item in proof.targets {
      guard let ref = proof.refs[item.id] else { return nil }
      if first.refs.values.contains(ref) { continue }
      guard resolved.remove(ref) != nil,
        LocalizedButton.keypadAliases(for: item.name, bundle: first.bundle) == nil
      else { return nil }
    }
    guard resolved.isEmpty, element(node, "AXParent") == pad, ownsCalculator(evidence.owner, first),
      Latency.now() < finish
    else { return nil }
    return (evidence.owner, pad)
  }

  private static func verifySelection(
    _ node: AXUIElement, target: Target, scene: inout Scene
  ) throws -> Selection {
    if let number = scene.numberedSelection {
      guard number == target.id, let original = scene.refs[number], CFEqual(original, node) else {
        throw Problem("编号与目标不一致，请重新显示编号。")
      }
      return .original
    }
    guard !scene.scanComplete else { return .original }
    try scene.checked()
    let tokens = LocalizedButton.verificationTokens(for: target, bundle: scene.bundle)
    let owner = scene.calculatorRead?.firstKey == node ? scene.calculatorRead?.owner : nil
    let fresh = collect(scene, budget: 240, matching: tokens, activatedCalculator: owner)
    try Task.checkCancellation()
    guard !fresh.blockingSheet else { throw Problem("出现了对话框，请先处理后再试。") }
    guard fresh.targets.count <= 1 else { throw Problem("存在同名控件或多个对应按钮，请显示编号后指定目标。") }
    guard fresh.scanComplete else {
      let reason = fresh.scanIssue?.rawValue ?? "无法核实目标窗口"
      // A single visible candidate is not proof of uniqueness. Offer a
      // separate decision only if the same target survived this second read.
      let candidate: Problem.Reason?
      if let w = scene.window, let now = fresh.window, CFEqual(w, now),
        scene.scannedTitle == fresh.scannedTitle, let live = fresh.refs[1], CFEqual(live, node),
        let item = fresh.targets.first, item.name == target.name, item.role == target.role,
        item.frame == target.frame
      {
        if !fresh.missingSubroles.isEmpty, fresh.missingSubroles == scene.missingSubroles,
          LocalizedButton.isKeypadButton(target, bundle: scene.bundle)
        {
          return .keypad
        }
        if owner != nil, LocalizedButton.isKeypadButton(target, bundle: scene.bundle),
          let lock = settledKeypad(node, first: scene, second: fresh)
        {
          scene.calculatorLock = lock
          return .keypad
        }
        candidate = .unverifiedControl
      } else {
        candidate = nil
      }
      throw Problem("控件列表不完整（\(reason)），请显示编号后指定目标。", reason: candidate)
    }
    guard let expected = scene.window, let current = fresh.window, CFEqual(current, expected),
      scene.scannedTitle == fresh.scannedTitle, let match = fresh.refs[1], CFEqual(match, node)
    else { throw Problem("目标窗口或控件已变化，请重新指定。") }
    return .original
  }

  // Read binary selection state only. Never request text-field values.
  private static func checkedState(_ node: AXUIElement, role: String) -> Bool? {
    guard role == "AXCheckBox" || role == "AXRadioButton",
      let state = read(node, "AXValue") as? NSNumber, state == 0 || state == 1
    else { return nil }
    return state.boolValue
  }
  private static func send(_ event: CGEvent?, _ scene: Scene) throws -> Double {
    guard let event else { throw Problem("系统无法创建输入事件") }
    event.setIntegerValueField(.eventSourceUserData, value: tag)
    let sent = Latency.now()
    event.postToPid(scene.pid)
    return sent
  }
  private static func key(_ k: Shortcut, _ scene: Scene) throws -> Delivery {
    guard !IsSecureEventInputEnabled() else { throw Problem("安全输入期间不能发送快捷键。") }
    guard !k.browserOnly || scene.browser else { throw Problem("这个快捷键仅在浏览器中启用") }
    let pair: (Int, CGEventFlags)
    switch k {
    case .back: pair = (kVK_ANSI_LeftBracket, .maskCommand)
    case .forward: pair = (kVK_ANSI_RightBracket, .maskCommand)
    case .nextTab: pair = (kVK_Tab, .maskControl)
    case .previousTab: pair = (kVK_Tab, [.maskControl, .maskShift])
    case .newTab: pair = (kVK_ANSI_T, .maskCommand)
    case .address: pair = (kVK_ANSI_L, .maskCommand)
    case .find: pair = (kVK_ANSI_F, .maskCommand)
    case .top: pair = (kVK_UpArrow, .maskCommand)
    case .bottom: pair = (kVK_DownArrow, .maskCommand)
    case .zoomIn: pair = (kVK_ANSI_Equal, .maskCommand)
    case .zoomOut: pair = (kVK_ANSI_Minus, .maskCommand)
    case .copy: pair = (kVK_ANSI_C, .maskCommand)
    case .selectAll: pair = (kVK_ANSI_A, .maskCommand)
    case .escape: pair = (kVK_Escape, [])
    }
    var first: Double?
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(pair.0), keyDown: down)
      event?.flags = pair.1
      let sent = try send(event, scene)
      if down { first = sent }
    }
    return Delivery("CGKey", at: first)
  }
  private static func positionProbe(_ point: CGPoint, deadline: Double? = nil)
    -> (status: AXError, element: AXUIElement?)
  {
    guard point.x.isFinite, point.y.isFinite else { return (.illegalArgument, nil) }
    let system = AXUIElementCreateSystemWide()
    let timeout = min(0.10, deadline.map { ($0 - Latency.now()) / 1_000 } ?? 0.10)
    guard timeout > 0, deadline == nil || !Task.isCancelled else { return (.failure, nil) }
    AXUIElementSetMessagingTimeout(system, Float(timeout))
    var found: AXUIElement?
    let status = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found)
    return (status, found)
  }

  private static func hit(at point: CGPoint, deadline: Double? = nil) -> AXUIElement? {
    let probe = positionProbe(point, deadline: deadline)
    return probe.status == .success ? probe.element : nil
  }

  // Numbers can refer to a snapshot several seconds old. A detached AX
  // object may still return its original name, frame and window. Walk only
  // the hit's live ancestry, checking both directions of each edge up to a
  // direct child that verifyWindow will confirm is still in the window.
  private static func liveAnchor(
    _ node: AXUIElement, hit: AXUIElement, scene: Scene, unnamed: Bool = false
  ) throws -> AXUIElement {
    let stale = Problem("编号控件被遮挡、已替换或无法核实，请重新显示编号。")
    guard let window = scene.window, let roots = scene.directChildren else { throw stale }
    let start = Latency.now()
    var keys = [
      "AXParent", "AXChildren", "AXRole", "AXSubrole", "AXWindow", "AXTopLevelUIElement",
      "AXModal", "AXProtectedContent",
    ]
    if unnamed { keys += ["AXHidden", "AXVisible"] }
    var current = hit
    var child: AXUIElement?
    var reached = false
    var seen = Set<AXUIElement>()
    for _ in 0..<24 {
      try Task.checkCancellation()
      var pid: pid_t = 0
      guard Latency.now() - start < 120, seen.insert(current).inserted,
        AXUIElementGetPid(current, &pid) == .success, pid == scene.pid,
        !CFEqual(current, window)
      else { throw stale }
      if CFEqual(current, node) { reached = true }
      let attached = reached && roots.contains(current)
      if attached && child == nil { return current }
      AXUIElementSetMessagingTimeout(current, 0.045)
      guard let a = attributes(current, keys), !a.contains(where: failed),
        let role = a[2] as? String, role != "AXWindow", !blocking(role, a[3] as? String),
        !isCloseButton(role, a[3] as? String), role != "AXSecureTextField",
        a[3] as? String != "AXSecureTextField", a[6] as? Bool != true, a[7] as? Bool != true
      else { throw stale }
      if unnamed {
        guard absent(a[8]) || a[8] as? Bool == false, absent(a[9]) || a[9] as? Bool == true
        else { throw stale }
      }
      if element(a[4]) != nil || element(a[5]) != nil {
        guard belongs(a[4], a[5], to: window) else { throw stale }
      }
      if let child {
        guard let children = a[1] as? [AXUIElement], children.contains(child) else { throw stale }
      }
      if !reached {
        // A button's icon or text may receive the hit. Never step through
        // an independently actionable child (e.g. a link over a row).
        var actions: CFArray?
        guard ["AXStaticText", "AXImage", "AXGroup"].contains(role),
          AXUIElementCopyActionNames(current, &actions) == .success,
          (actions as? [String])?.isEmpty == true
        else { throw stale }
      }
      if attached {
        if let parent = element(a[0]), !CFEqual(parent, window) { throw stale }
        return current
      }
      guard let parent = element(a[0]) else { throw stale }
      child = current
      current = parent
    }
    throw stale
  }

  // Read identity and geometry together after potentially blocking action
  // discovery or hit-testing. Window closes have their own confirmation path.
  private static func verifyControl(
    _ node: AXUIElement, target: Target, scene: Scene, physical: Bool = false, keypad: Bool = false
  ) throws {
    try Task.checkCancellation()
    var anchor = node
    let recheckHit = scene.numberedSelection != nil || keypad
    if recheckHit {
      guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid,
        let found = hit(at: target.center), !physical || CFEqual(found, node)
      else { throw Problem("无法核实编号控件的位置，请重新显示编号。") }
      anchor = try liveAnchor(
        node, hit: found, scene: scene, unnamed: scene.isUnnamedNumber(target.id))
    } else if physical {
      guard let found = hit(at: target.center), CFEqual(found, node) else {
        throw Problem("控件被遮挡或不可点击")
      }
    }
    try Task.checkCancellation()
    var check = [
      "AXPosition", "AXSize", "AXRole", "AXSubrole", "AXEnabled", "AXTitle", "AXDescription",
      "AXPlaceholderValue", "AXHelp", "AXWindow", "AXProtectedContent", "AXTopLevelUIElement",
    ]
    if recheckHit { check.append("AXModal") }
    if keypad { check += ["AXHidden", "AXVisible"] }
    guard let a = attributes(node, check), let role = a[2] as? String
    else { throw Problem("无法核对控件状态，操作取消") }
    let hasErrors = a.contains(where: failed)
    if hasErrors {
      guard a.allSatisfy(fieldLocal), !a[..<5].contains(where: failed),
        !a[9...].contains(where: failed)
      else { throw Problem("无法核对控件状态，操作取消") }
    }
    guard !isCloseButton(role, a[3] as? String) else {
      throw Problem("请使用「关闭窗口」指令，核对窗口后再确认。")
    }
    guard let expected = scene.window, belongs(a[9], a[11], to: expected) else {
      throw Problem("控件不属于目标窗口或出现了对话框，操作取消。")
    }
    guard let f = frame(a[0], a[1]), abs(f.midX - target.center.x) < 3,
      abs(f.midY - target.center.y) < 3,
      (a[4] as? Bool) != false,
      a[3] as? String != "AXSecureTextField", role != "AXSecureTextField",
      role == target.role, a[10] as? Bool != true,
      controlName(a, order: [5, 6, 7, 8], checkErrors: hasErrors) == target.name
    else { throw Problem("控件已变化，请重试") }
    if recheckHit {
      guard a[12] as? Bool != true, !blocking(role, a[3] as? String),
        abs(f.width - target.frame.width) < 3, abs(f.height - target.frame.height) < 3
      else { throw Problem("编号控件已变化，请重新显示编号。") }
    }
    if keypad {
      guard a[4] as? Bool == true, flag(a[10], false), flag(a[12], false),
        flag(a[13], false), flag(a[14], true)
      else { throw Problem("计算器按键不可见或已停用。") }
    }
    if let binding = scene.unnamedButtons[target.id] {
      guard !physical, !keypad, !hasErrors,
        let parent = unnamedParent(node, rect: target.frame, in: scene),
        CFEqual(parent, binding.parent)
      else { throw Problem("无名按钮的属性或位置已变化，请重新显示编号。") }
    }
    if let before = scene.checkedStates[target.id], checkedState(node, role: target.role) != before
    {
      throw Problem("选项状态已发生变化，已停止。")
    }
    try scene.checked(forControl: anchor)
    if let lock = scene.calculatorLock {
      guard keypad, !physical, element(node, "AXParent") == lock.pad,
        ownsCalculator(lock.owner, scene)
      else { throw Problem("计算器实例或键盘已变化，已停止。") }
    }
    if recheckHit && IsSecureEventInputEnabled() {
      throw Problem("安全输入期间不能点击控件。")
    }
    if scene.isUnnamedNumber(target.id) {
      let elapsed = Latency.now() - scene.captured
      guard elapsed >= 0, elapsed < 10_000,
        let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated,
        front.processIdentifier == scene.pid, (front.bundleIdentifier ?? "") == scene.bundle
      else { throw Problem("无名按钮的编号已失效，请重新显示编号。") }
    }
  }

  static func press(_ node: AXUIElement, target: Target, scene: Scene) throws -> Delivery {
    try Task.checkCancellation()
    var scene = scene
    if target.name.isEmpty || scene.isUnnamedNumber(target.id) {
      guard scene.numberedSelection == target.id, scene.validUnnamedNumber(target)
      else { throw Problem("请先显示编号，并核对无名按钮。") }
    }
    let selection = try verifySelection(node, target: target, scene: &scene)
    // The first in-flight verification can recover a completely readable tree.
    // The originally bound keypad must still be kept for that press, not only the next.
    if let evidence = scene.calculatorRead, evidence.firstKey == node, scene.calculatorLock == nil {
      scene.calculatorLock = (evidence.owner, try evidence.uniqueKeypad(for: node))
    }
    let keypad = selection == .keypad || scene.calculatorLock != nil
    AXUIElementSetMessagingTimeout(node, 0.10)
    if editable.contains(target.role) {
      try verifyControl(node, target: target, scene: scene)
      let sent = Latency.now()
      let result = AXUIElementSetAttributeValue(node, "AXFocused" as CFString, kCFBooleanTrue)
      if result == .success { return Delivery("AXFocused", at: sent) }
      if result == .cannotComplete { throw Problem("未能核实聚焦结果，已停止且不会重复点击。") }
    }
    var names: CFArray?
    guard AXUIElementCopyActionNames(node, &names) == .success,
      let actions = names as? [String]
    else { throw Problem("无法确认控件动作，未发送输入") }
    if actions.contains("AXPress") {
      if keypad, !verifiedKeypad(node, target: target, scene: scene) {
        throw Problem(
          "控件列表不完整（控件属性读取失败），请核对编号后再试。", reason: .unverifiedControl)
      }
      try verifyControl(node, target: target, scene: scene, keypad: keypad)
      AXUIElementSetMessagingTimeout(node, 0.6)
      try Task.checkCancellation()
      let sent = Latency.now()
      guard AXUIElementPerformAction(node, "AXPress" as CFString) == .success else {
        throw Problem("AXPress 未确认，未重复点击")
      }
      return Delivery("AXPress", at: sent)
    }
    guard !scene.isUnnamedNumber(target.id) else { throw Problem("无名按钮不可按下，未发送点击。") }
    guard !keypad else { throw Problem("计算器按键不支持安全按下，未点击。") }
    // Only post a physical click after hit-testing the *same* live element.
    let p = target.center
    try verifyControl(node, target: target, scene: scene, physical: true)
    var first: Double?
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      let e = CGEvent(
        mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
      e?.setIntegerValueField(.mouseEventClickState, value: 1)
      let sent = try send(e, scene)
      if type == .leftMouseDown { first = sent }
    }
    return Delivery("CGEvent", at: first)
  }
  // Select All has no standard accelerator in some native applications.
  // Keep the text out of this path. Only the string length and range are needed.
  private struct TextRange: Equatable {
    let count: Int?
    let selected: NSRange?
    var full: Bool {
      guard let count, let selected else { return false }
      return selected.location == 0 && selected.length == count
    }

    init(_ number: AnyObject, _ value: AnyObject) throws {
      let invalid = Problem("无法核实编辑器的选区，已停止全选。")
      // Validate each value, even if the other one isn't available.
      if absent(number) {
        count = nil
      } else {
        guard let size = number as? NSNumber,
          ["s", "i", "l", "q", "S", "I", "L", "Q"].contains(String(cString: size.objCType)),
          let n = number as? Int, n >= 0, n < NSNotFound
        else { throw invalid }
        count = n
      }
      if absent(value) {
        selected = nil
      } else {
        var r = CFRange()
        let limit = count ?? (NSNotFound - 1)
        guard CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetType(value as! AXValue) == .cfRange,
          AXValueGetValue(value as! AXValue, .cfRange, &r),
          r.location >= 0, r.location <= limit, r.length >= 0, r.length <= limit - r.location
        else { throw invalid }
        selected = NSRange(location: r.location, length: r.length)
      }
    }
  }

  private struct SelectionTarget: Equatable {
    let node: AXUIElement?
    let role: String?
    let subrole: String?
    var text: TextRange?
  }

  private static func flag(_ field: AnyObject, _ expected: Bool) -> Bool {
    absent(field) || (CFGetTypeID(field) == CFBooleanGetTypeID() && field as? Bool == expected)
  }

  // The first focus observation anchors this operation. Selecting or typing
  // must never silently follow the user into another field or another tab.
  // This is the input-specific equivalent of scene.checked(): it also pins the
  // running application instance, distinguishes AXMainWindow from an actual
  // focused window, and never asks for the contents of the editor.
  private struct EditorSession {
    private struct Binding: Equatable {
      let node: AXUIElement?
      let mainOnly: Bool
    }
    private let scene: Scene
    private let owner: NSRunningApplication
    private let root: AXUIElement
    private let window: AXUIElement
    private let binding: Binding
    private static let rangeKeys = ["AXNumberOfCharacters", "AXSelectedTextRange"]
    private static let fields = [
      "AXRole", "AXSubrole", "AXEnabled", "AXProtectedContent", "AXWindow", "AXTopLevelUIElement",
      "AXModal", "AXFocused", "AXHidden", "AXVisible",
    ]
    private static var unsafe: Problem {
      Problem("无法核实输入焦点。请先聚焦普通编辑区，再试一次。")
    }
    init(_ scene: Scene) throws {
      try Task.checkCancellation()
      guard scene.pid != ProcessInfo.processInfo.processIdentifier, !scene.blockingSheet,
        AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        let owner = NSWorkspace.shared.frontmostApplication, !owner.isTerminated,
        owner.processIdentifier == scene.pid, let window = scene.window
      else { throw Self.unsafe }
      self.scene = scene
      self.owner = owner
      self.window = window
      let root = AXUIElementCreateApplication(scene.pid)
      AXUIElementSetMessagingTimeout(root, 0.075)
      self.root = root
      binding = try Self.focus(root, window)
      try checkWindowState(window, scene: scene, control: nil, editing: true)
      try authorize()
    }
    private static func focus(_ root: AXUIElement, _ window: AXUIElement) throws -> Binding {
      guard let f = attributes(root, ["AXFocusedWindow", "AXMainWindow", "AXFocusedUIElement"]),
        !f.contains(where: failed)
      else { throw unsafe }
      let active = element(f[2])
      let mainOnly = absent(f[0])
      guard active != nil || absent(f[2]),
        mainOnly ? (active != nil && element(f[1]) == window) : element(f[0]) == window
      else { throw unsafe }
      return Binding(node: active, mainOnly: mainOnly)
    }
    private func authorize() throws {
      try Task.checkCancellation()
      guard !owner.isTerminated, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        let current = NSWorkspace.shared.frontmostApplication, !current.isTerminated,
        owner.isEqual(current), current.processIdentifier == scene.pid
      else { throw Self.unsafe }
      if let node = binding.node {
        var pid: pid_t = 0
        guard AXUIElementGetPid(node, &pid) == .success, pid == scene.pid else { throw Self.unsafe }
      }
    }
    private func confirmFocus() throws {
      guard try Self.focus(root, window) == binding else { throw Self.unsafe }
      try authorize()
    }
    private func metadata(range: Bool) throws -> SelectionTarget {
      guard let node = binding.node, !CFEqual(node, window) else {
        return SelectionTarget(node: binding.node, role: nil, subrole: nil)
      }
      AXUIElementSetMessagingTimeout(node, 0.075)
      let names = range ? Self.fields + Self.rangeKeys : Self.fields
      guard let a = attributes(node, names), !a.contains(where: failed),
        let role = a[0] as? String, !role.isEmpty, role != "AXWindow", role != "AXSecureTextField",
        absent(a[1]) || (a[1] is String && a[1] as? String != "AXSecureTextField"),
        !blocking(role, a[1] as? String), flag(a[2], true), flag(a[3], false),
        belongs(a[4], a[5], to: window), flag(a[6], false), flag(a[7], true),
        flag(a[8], false), flag(a[9], true)
      else { throw Self.unsafe }
      var target = SelectionTarget(node: node, role: role, subrole: a[1] as? String)
      if range { target.text = try TextRange(a[Self.fields.count], a[Self.fields.count + 1]) }
      return target
    }
    func open(selecting: Bool) throws -> SelectionTarget {
      var target = try metadata(range: false)
      if selecting, let node = target.node, let role = target.role,
        ["AXTextField", "AXSearchField", "AXTextArea"].contains(role)
      {
        // Only query the length after excluding secure and protected fields.
        guard let r = attributes(node, Self.rangeKeys), !r.contains(where: failed) else {
          throw Self.unsafe
        }
        target.text = try TextRange(r[0], r[1])
        // A stable main-window-only binding may still receive the legacy
        // shortcut if range support is missing. It cannot authorize a range write.
        if binding.mainOnly, target.text?.count != nil, target.text?.selected != nil {
          throw Self.unsafe
        }
      }
      return target
    }
    func pin(_ target: SelectionTarget) throws -> Delivery.SelectionPin {
      guard let node = target.node, let role = target.role, let count = target.text?.count,
        count > 0, !binding.mainOnly
      else { throw Self.unsafe }
      return .init(
        owner: owner, window: window, editor: node, role: role, subrole: target.subrole,
        count: count)
    }
    func verifySelection(_ pin: Delivery.SelectionPin, in target: SelectionTarget) throws {
      guard !binding.mainOnly, pin.owner.isEqual(owner), !pin.owner.isTerminated,
        pin.window == window, pin.editor == target.node, pin.role == target.role,
        pin.subrole == target.subrole, pin.count == target.text?.count, target.text?.full == true
      else { throw Problem("全选后的输入框或选区已变化，未继续操作。") }
    }
    func verify(_ first: SelectionTarget, afterWrite: Bool = false) throws {
      try authorize()
      try confirmFocus()
      let range = first.text != nil
      let before = try metadata(range: range)
      if afterWrite {
        guard before.role == first.role, before.subrole == first.subrole,
          before.text?.count == first.text?.count, before.text?.full == true
        else { throw Self.unsafe }
      } else if before != first {
        throw Problem("编辑器、文字长度或选区已变化，已停止操作。")
      }
      // A sheet check can block on another process. Recheck the editor
      // after that call and finish with one fresh root focus/owner batch.
      // AX has no atomic read-and-write primitive across processes.
      try checkWindowState(window, scene: scene, control: nil, editing: true)
      guard try metadata(range: range) == before else { throw Self.unsafe }
      try confirmFocus()
    }
  }

  private static func selectAll(_ scene: Scene) throws -> Delivery {
    let session = try EditorSession(scene)
    let first = try session.open(selecting: true)
    let route = "AXSelectedTextRange"
    var writable: DarwinBoolean = false
    if let node = first.node, first.text?.count != nil, first.text?.selected != nil,
      first.text?.full != true
    {
      let status = AXUIElementIsAttributeSettable(node, route as CFString, &writable)
      guard status == .success || status == .attributeUnsupported || status == .notImplemented
      else { throw Problem("无法核实全选能力，请稍后再试。") }
      if status != .success { writable = false }
    }
    try session.verify(first)
    if first.text?.full == true {
      if first.text?.count == 0 { return Delivery(route, selection: .empty) }
      return Delivery(route, selection: .alreadySelected, pin: try session.pin(first))
    }
    guard let editor = first.node, let n = first.text?.count, writable.boolValue else {
      let sent = try key(.selectAll, scene)
      return Delivery(sent.route, at: sent.sent, selection: .shortcutOnly)
    }
    var desired = CFRange(location: 0, length: n)
    guard let value = AXValueCreate(.cfRange, &desired) else { throw Problem("无法建立选区。") }
    try Task.checkCancellation()
    let sent = Latency.now()
    // No second write or keyboard fallback after an uncertain outcome.
    guard AXUIElementSetAttributeValue(editor, route as CFString, value) == .success
    else { throw Problem("全选请求没有得到确认，没有重复发送。") }
    do {
      try session.verify(first, afterWrite: true)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw Problem("已发送全选请求，未能核实选区。请检查后再输入。")
    }
    return Delivery(route, at: sent, selection: .verified, pin: try session.pin(first))
  }

  static func execute(
    _ action: Action, _ scene: Scene, point: CGPoint, afterSelection: Delivery.SelectionPin? = nil
  ) throws -> Delivery {
    switch action {
    case .click, .type, .key(.selectAll):
      // press and EditorSession anchor and verify the exact target.
      try Task.checkCancellation()
    default: try scene.checked()
    }
    switch action {
    case .click(let id):
      guard let target = scene.targets.first(where: { $0.id == id }), let node = scene.refs[id]
      else { throw Problem("目标已失效") }
      return try press(node, target: target, scene: scene)
    case .scroll(let dy):
      let e = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-dy), wheel2: 0,
        wheel3: 0)
      e?.location = point
      return Delivery("CGScroll", at: try send(e, scene))
    case .key(let k):
      if k == .selectAll { return try selectAll(scene) }
      if k == .copy, let afterSelection {
        let session = try EditorSession(scene)
        let field = try session.open(selecting: true)
        try session.verifySelection(afterSelection, in: field)
        try session.verify(field)
      }
      return try key(k, scene)
    case .type(let text):
      guard Router.safeText(text) else { throw Problem("请检查要输入的文字。") }
      let session = try EditorSession(scene)
      var firstField = try session.open(selecting: afterSelection != nil)
      if let afterSelection { try session.verifySelection(afterSelection, in: firstField) }
      guard let focused = firstField.node, let role = firstField.role, editable.contains(role)
      else { throw Problem("请先聚焦普通输入框，安全输入框禁止写入") }
      var writable: DarwinBoolean = false
      let status = AXUIElementIsAttributeSettable(focused, "AXSelectedText" as CFString, &writable)
      guard status == .success || status == .attributeUnsupported || status == .notImplemented
      else { throw Problem("无法核实输入框状态，已停止输入。") }
      if status == .success && writable.boolValue {
        try session.verify(firstField)
        let sent = Latency.now()
        guard
          AXUIElementSetAttributeValue(focused, "AXSelectedText" as CFString, text as CFString)
            == .success
        else { throw Problem("输入未得到确认，已停止") }
        return Delivery("AXSelectedText", at: sent)
      }
      // Some web inputs do not expose AXSelectedText. Preserve the clipboard
      // and never put a newline or a key combination into a fallback event.
      var first: Double?
      var buffer = [UniChar]()
      func flush() throws {
        guard !buffer.isEmpty else { return }
        try session.verify(firstField)
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
          event?.flags = []
          event?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer)
          let sent = try send(event, scene)
          if first == nil { first = sent }
        }
        // Only the first chunk replaces the selection. Subsequent chunks
        // must still match the same editor, window and application instance.
        firstField.text = nil
        buffer.removeAll(keepingCapacity: true)
      }
      for scalar in text.unicodeScalars {
        let code = String(scalar).utf16
        if buffer.count + code.count > 20 { try flush() }
        buffer.append(contentsOf: code)
      }
      try flush()
      return Delivery("CGUnicode", at: first)
    case .point, .stop: return Delivery("预览")
    case .open: throw Problem("未解析应用")
    }
  }
}
