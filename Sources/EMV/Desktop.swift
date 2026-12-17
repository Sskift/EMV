import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceCore

struct Scene {
  var pid: pid_t
  var app: String
  var bundle: String
  var window: AXUIElement?
  // For named documents, a tab switch can change content without changing the AXWindow.
  var requiredTitle: String?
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
  func checked() throws {
    try Task.checkCancellation()
    guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
      pid != ProcessInfo.processInfo.processIdentifier
    else { throw Problem("前台应用已变化，操作取消") }
    guard AXIsProcessTrusted() else { throw Problem("请先授予 EMV 辅助功能权限") }
    guard let window, let current = Desktop.window(of: pid), CFEqual(current, window) else {
      throw Problem("缺少窗口或目标已变化，操作取消")
    }
    if let requiredTitle, Desktop.title(of: current) != requiredTitle {
      throw Problem("文档或标签已经变化，操作取消。")
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      throw Problem("前台应用已变化，操作取消")
    }
    try Task.checkCancellation()
  }
}

struct Delivery: Sendable {
  let route: String
  let sent: Double?
  init(_ route: String, at sent: Double? = nil) {
    self.route = route
    self.sent = sent
  }
}

enum Desktop {
  /// Start the operating-system call before first showing a panel. Cold AppKit
  /// window ordering can otherwise delay a ready AX action by a full frame.
  /// Consent and all main-actor guards must finish before starting this task.
  @MainActor static func dispatch(
    _ action: Action, _ scene: Scene, point: CGPoint,
    draw: () -> Void
  ) async throws -> Delivery {
    try Task.checkCancellation()
    let task = Task.detached(priority: .userInitiated) {
      try Desktop.execute(action, scene, point: point)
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
    "AXEnabled", "AXChildren", "AXPlaceholderValue", "AXProtectedContent",
  ]
  static func scan(_ context: Scene, budget: Double = 145) -> Scene {
    var scene = context
    scene.refs = [:]
    scene.checkedStates = [:]
    scene.targets = []
    scene.window = nil
    scene.rect = .zero
    let start = Latency.now()
    guard AXIsProcessTrusted(), let w = window(of: scene.pid) else { return scene }
    if let expected = scene.requiredTitle, title(of: w) != expected { return scene }
    scene.window = w
    scene.rect = frameOf(w) ?? .zero
    var queue = [w]
    var i = 0
    var seen = Set<AXUIElement>()
    while i < queue.count && i < 750 && scene.targets.count < 160 && Latency.now() - start < budget
      && !Task.isCancelled
    {
      let node = queue[i]
      i += 1
      guard seen.insert(node).inserted else { continue }
      var raw: CFArray?
      AXUIElementSetMessagingTimeout(node, 0.045)
      guard AXUIElementCopyMultipleAttributeValues(node, fields as CFArray, [], &raw) == .success,
        let a = raw as? [AnyObject], a.count == fields.count,
        let role = a[0] as? String, role != "AXSecureTextField",
        a[1] as? String != "AXSecureTextField", a[10] as? Bool != true,
        !isCloseButton(role, a[1] as? String)
      else { continue }
      if queue.count < 950, let children = a[8] as? [AXUIElement] {
        queue.append(contentsOf: children.prefix(950 - queue.count))
      }
      guard roles.contains(role), (a[7] as? Bool) != false,
        let rect = frame(a[5], a[6]), scene.rect.contains(CGPoint(x: rect.midX, y: rect.midY))
      else { continue }
      guard
        let name = [2, 3, 9, 4].compactMap({ a[$0] as? String }).map({
          $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }).first(where: { !$0.isEmpty }),
        !privateName(name)
      else { continue }
      let id = scene.targets.count + 1
      scene.targets.append(Target(id, name, role, rect))
      scene.refs[id] = node
      if let value = checkedState(node, role: role) { scene.checkedStates[id] = value }
    }
    scene.captured = Latency.now()
    scene.cost = scene.captured - start
    return scene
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
  // Read identity and geometry together after potentially blocking action
  // discovery or hit-testing. Window closes have their own confirmation path.
  private static func verifyControl(_ node: AXUIElement, target: Target, scene: Scene) throws {
    try Task.checkCancellation()
    let check = [
      "AXPosition", "AXSize", "AXRole", "AXSubrole", "AXEnabled", "AXTitle", "AXDescription",
      "AXPlaceholderValue", "AXHelp", "AXWindow", "AXProtectedContent",
    ]
    var raw: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(node, check as CFArray, [], &raw) == .success,
      let a = raw as? [AnyObject], a.count == check.count, let role = a[2] as? String
    else { throw Problem("无法核对控件状态，操作取消") }
    guard !isCloseButton(role, a[3] as? String) else {
      throw Problem("请使用「关闭窗口」指令，核对窗口后再确认。")
    }
    if let owner = element(a[9]), let expected = scene.window, !CFEqual(owner, expected) {
      throw Problem("控件已移到其他窗口，操作取消")
    }
    guard let f = frame(a[0], a[1]), abs(f.midX - target.center.x) < 3,
      abs(f.midY - target.center.y) < 3,
      (a[4] as? Bool) != false,
      a[3] as? String != "AXSecureTextField", role != "AXSecureTextField",
      role == target.role, a[10] as? Bool != true,
      a[5...8].compactMap({ $0 as? String }).map({
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }).first(where: { !$0.isEmpty }) == target.name
    else { throw Problem("控件已变化，请重试") }
    if let before = scene.checkedStates[target.id], checkedState(node, role: target.role) != before
    {
      throw Problem("选项状态已发生变化，已停止。")
    }
    try scene.checked()
  }

  static func press(_ node: AXUIElement, target: Target, scene: Scene) throws -> Delivery {
    try Task.checkCancellation()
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
      try verifyControl(node, target: target, scene: scene)
      AXUIElementSetMessagingTimeout(node, 0.6)
      try Task.checkCancellation()
      let sent = Latency.now()
      guard AXUIElementPerformAction(node, "AXPress" as CFString) == .success else {
        throw Problem("AXPress 未确认，未重复点击")
      }
      return Delivery("AXPress", at: sent)
    }
    // Only post a physical click after hit-testing the *same* live element.
    var hit: AXUIElement?
    let p = target.center
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.10)
    guard
      AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit)
        == .success,
      let hit, CFEqual(hit, node)
    else { throw Problem("控件被遮挡或不可点击") }
    try verifyControl(node, target: target, scene: scene)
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
  // AXWindow may refer to a sheet's parent. Also check AXTopLevelUIElement
  // to prevent writing into a sheet that appeared over the selected document.
  private static func verifyInput(_ focused: AXUIElement, root: AXUIElement, scene: Scene) throws {
    try Task.checkCancellation()
    let names = [
      "AXRole", "AXSubrole", "AXEnabled", "AXProtectedContent", "AXWindow", "AXTopLevelUIElement",
    ]
    var raw: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(focused, names as CFArray, [], &raw) == .success,
      let a = raw as? [AnyObject], a.count == names.count,
      let role = a[0] as? String, editable.contains(role),
      a[1] as? String != "AXSecureTextField", a[2] as? Bool != false, a[3] as? Bool != true
    else { throw Problem("请先聚焦可编辑的普通输入框，安全输入框禁止写入") }
    let parent = element(a[4])
    let top = element(a[5])
    guard let expected = scene.window, let owner = top ?? parent, CFEqual(owner, expected),
      parent.map({ CFEqual($0, expected) }) ?? true
    else { throw Problem("输入框不属于目标窗口或出现了对话框，已停止输入。") }
    try scene.checked()
    guard let now = element(root, "AXFocusedUIElement"), CFEqual(now, focused),
      !IsSecureEventInputEnabled(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid
    else { throw Problem("输入焦点或安全输入状态已变化，已停止输入。") }
    try Task.checkCancellation()
  }

  static func execute(_ action: Action, _ scene: Scene, point: CGPoint) throws -> Delivery {
    if case .click = action { try Task.checkCancellation() } else { try scene.checked() }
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
      return try key(k, scene)
    case .type(let text):
      let root = AXUIElementCreateApplication(scene.pid)
      AXUIElementSetMessagingTimeout(root, 0.10)
      guard Router.safeText(text), !IsSecureEventInputEnabled(),
        let focused = element(root, "AXFocusedUIElement")
      else { throw Problem("请先聚焦普通输入框，安全输入框禁止写入") }
      AXUIElementSetMessagingTimeout(focused, 0.10)
      var writable: DarwinBoolean = false
      let status = AXUIElementIsAttributeSettable(focused, "AXSelectedText" as CFString, &writable)
      guard status == .success || status == .attributeUnsupported || status == .notImplemented
      else { throw Problem("无法核实输入框状态，已停止输入。") }
      if status == .success && writable.boolValue {
        try verifyInput(focused, root: root, scene: scene)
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
        try verifyInput(focused, root: root, scene: scene)
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
          event?.flags = []
          event?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer)
          let sent = try send(event, scene)
          if first == nil { first = sent }
        }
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
