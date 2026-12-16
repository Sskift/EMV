import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceCore

struct Scene {
  var pid: pid_t
  var app: String
  var bundle: String
  var window: AXUIElement?
  var targets: [Target] = []
  var refs: [Int: AXUIElement] = [:]
  var cost: Double = 0
  var rect: CGRect = .zero
  var captured = Latency.now()
  var fingerprint: String {
    targets.map { "\($0.id)\($0.role)\($0.name)\($0.frame.origin)" }.joined(separator: "|")
  }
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
    guard let obj = read(e, attr), CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
    return (obj as! AXUIElement)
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
    let t = name.lowercased()
    return name.count > 120 || name.contains("@") || name.contains("://")
      || [
        "密码", "验证码", "口令", "密钥", "password", "secret", "sk-", "api key", "apikey", "bearer ",
        "passcode",
      ].contains { t.contains($0) }
      || name.range(of: "[a-zA-Z0-9_-]{28,}|[0-9]{8,}", options: .regularExpression) != nil
  }

  static let fields = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXHelp", "AXPosition", "AXSize",
    "AXEnabled", "AXChildren", "AXPlaceholderValue",
  ]
  static func scan(_ context: Scene, budget: Double = 145) -> Scene {
    var scene = context
    scene.refs = [:]
    scene.targets = []
    let start = Latency.now()
    guard AXIsProcessTrusted(), let w = window(of: scene.pid) else { return scene }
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
        let role = a[0] as? String, a[1] as? String != "AXSecureTextField"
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
    }
    scene.captured = Latency.now()
    scene.cost = scene.captured - start
    return scene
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
  static func press(_ node: AXUIElement, target: Target, scene: Scene) throws -> Delivery {
    // One AX message for the live identity/geometry check on the critical path.
    let check = [
      "AXPosition", "AXSize", "AXRole", "AXSubrole", "AXEnabled", "AXTitle", "AXDescription",
      "AXPlaceholderValue", "AXHelp",
    ]
    var raw: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(node, check as CFArray, [], &raw) == .success,
      let a = raw as? [AnyObject], a.count == check.count,
      let f = frame(a[0], a[1]), abs(f.midX - target.center.x) < 3,
      abs(f.midY - target.center.y) < 3,
      (a[4] as? Bool) != false,
      a[3] as? String != "AXSecureTextField", a[2] as? String == target.role,
      a[5...].compactMap({ $0 as? String }).map({
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
      }).first(where: { !$0.isEmpty }) == target.name
    else { throw Problem("控件已变化，请重试") }
    try scene.checked()
    if editable.contains(target.role) {
      let sent = Latency.now()
      if AXUIElementSetAttributeValue(node, "AXFocused" as CFString, kCFBooleanTrue) == .success {
        return Delivery("AXFocused", at: sent)
      }
    }
    var names: CFArray?
    guard AXUIElementCopyActionNames(node, &names) == .success,
      let actions = names as? [String]
    else { throw Problem("无法确认控件动作，未发送输入") }
    if actions.contains("AXPress") {
      try Task.checkCancellation()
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
    guard
      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
        == .success,
      let hit, CFEqual(hit, node)
    else { throw Problem("控件被遮挡或不可点击") }
    try scene.checked()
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
      guard let focused = element(root, "AXFocusedUIElement"), Router.safeText(text),
        let role = read(focused, "AXRole") as? String, editable.contains(role),
        (read(focused, "AXSubrole") as? String) != "AXSecureTextField",
        !IsSecureEventInputEnabled()
      else { throw Problem("请先聚焦普通输入框，安全输入框禁止写入") }
      try scene.checked()
      var writable: DarwinBoolean = false
      if AXUIElementIsAttributeSettable(focused, "AXSelectedText" as CFString, &writable)
        == .success && writable.boolValue
      {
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
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(), let now = element(root, "AXFocusedUIElement"),
          CFEqual(now, focused)
        else { throw Problem("输入焦点已变化") }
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
