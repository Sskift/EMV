import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import Security
import Vision
import VoiceCore

/// Explicit, on-device text targeting. Images and recognized lines stay
/// inside the recognition pass. Only the requested label and location survive.
enum WindowText {
  static var permitted: Bool { CGPreflightScreenCaptureAccess() }

  struct Match: @unchecked Sendable {
    let label: String
    let rect: CGRect
    var point: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    fileprivate let source: Source
    fileprivate let windowID: CGWindowID
    fileprivate let titleHash: Int?
    fileprivate let approval = Approval()
  }

  fileprivate struct Source: @unchecked Sendable {
    let scene: Scene
  }

  final class Approval: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private let created = Latency.now()

    func claim(confirmed: Bool) throws {
      try lock.withLock {
        guard confirmed else { throw Problem("点击屏幕文字需要先手动确认。") }
        guard !claimed && Latency.now() - created < 30_000 else {
          throw Problem("确认已失效，请重新发出指令。")
        }
        claimed = true
      }
    }
  }

  static func prepare(_ text: String, in scene: Scene) async throws -> Match {
    let label = try OCRWords.query(text)
    let source = Source(scene: scene.windowOnly())
    return try await offMain { try await locate(label, source: source, expected: nil) }
  }

  static func click(_ match: Match, confirmed: Bool) async throws -> Double {
    try match.approval.claim(confirmed: confirmed)
    return try await offMain {
      let live = try await locate(match.label, source: match.source, expected: match)
      guard OCRWords.samePosition(live.rect, match.rect) else {
        throw Problem("文字位置已变化，请重新确认。")
      }
      let pid = match.source.scene.pid
      let point = live.point
      guard
        let down = CGEvent(
          mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point,
          mouseButton: .left),
        let up = CGEvent(
          mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point,
          mouseButton: .left)
      else { throw Problem("无法创建点击事件。") }
      for event in [down, up] {
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.setIntegerValueField(.eventSourceUserData, value: Desktop.tag)
      }
      // Approval and a second OCR match alone cannot establish that the
      // text is still exposed. Check the live stack again just before post.
      try await unobstructed(
        live.rect, in: live.source.scene, windowID: live.windowID, titleHash: live.titleHash)
      try Task.checkCancellation()
      guard permitted, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
      else { throw Problem("即将点击时焦点或输入状态发生变化。") }
      let sent = Latency.now()
      down.postToPid(pid)
      up.postToPid(pid)
      return sent
    }
  }

  private static func offMain<T: Sendable>(_ work: @escaping @Sendable () async throws -> T)
    async throws -> T
  {
    let job = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try await work()
    }
    return try await withTaskCancellationHandler {
      try await job.value
    } onCancel: {
      job.cancel()
    }
  }

  private static func locate(_ label: String, source: Source, expected: Match?) async throws
    -> Match
  {
    let scene = source.scene
    let (frame, titleHash) = try validate(scene)
    if let expected, expected.titleHash != titleHash {
      throw Problem("窗口标题或文档已变化，未点击。")
    }
    let available: SCShareableContent
    do {
      available = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
    } catch { throw Problem("系统无法列出可读取的窗口，请检查屏幕录制权限。") }
    let candidates = available.windows.map {
      Surface(
        id: $0.windowID, pid: $0.owningApplication?.processID, frame: $0.frame,
        visible: $0.isOnScreen && $0.isActive && $0.windowLayer == 0)
    }
    let selected = try Surface.choose(
      candidates, pid: scene.pid, frame: frame, expected: expected?.windowID)
    let window = available.windows[selected]
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    let scale = min(CGFloat(filter.pointPixelScale), 4096 / max(frame.width, frame.height))
    guard scale.isFinite, scale > 0 else { throw Problem("窗口尺寸无效。") }
    config.width = max(1, Int((frame.width * scale).rounded()))
    config.height = max(1, Int((frame.height * scale).rounded()))
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    config.scalesToFit = true
    if #available(macOS 14.2, *) { config.includeChildWindows = false }

    // Do not start capture on a stale or newly protected surface.
    try recheck(scene, frame: frame, titleHash: titleHash)
    let image: CGImage
    do {
      image = try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: config)
    } catch { throw Problem("无法读取目标窗口，它可能受到系统保护。") }
    try Task.checkCancellation()
    guard abs(image.width - config.width) <= 1 && abs(image.height - config.height) <= 1 else {
      throw Problem("窗口截图尺寸异常，已停止操作。")
    }
    let rect = try OCRWords.find(label, in: image, frame: frame)
    let pinned = Source(scene: scene.windowOnly(frame: frame))
    try await unobstructed(
      rect, in: pinned.scene, windowID: window.windowID, titleHash: titleHash)
    try Task.checkCancellation()
    return Match(
      label: label, rect: rect, source: pinned, windowID: window.windowID, titleHash: titleHash)
  }

  private static func recheck(_ scene: Scene, frame: CGRect, titleHash: Int?) throws {
    let (current, currentTitle) = try validate(scene)
    guard currentTitle == titleHash, OCRWords.samePosition(frame, current, tolerance: 1.5)
    else { throw Problem("窗口或文档已变化，已停止操作。") }
  }

  private static func validate(_ scene: Scene) throws -> (CGRect, Int?) {
    guard permitted else {
      throw Problem("请在系统设置的「隐私与安全性 → 屏幕与系统音频录制」允许 EMV 读取屏幕后再试。")
    }
    try scene.checked()
    guard !IsSecureEventInputEnabled(), let window = scene.window else {
      throw Problem("处于安全输入状态，已停止读取。")
    }
    AXUIElementSetMessagingTimeout(window, 0.10)
    let title = Desktop.title(of: window)
    guard let frame = Desktop.frameOf(window), frame.width.isFinite, frame.height.isFinite,
      scene.rect.isEmpty || OCRWords.samePosition(frame, scene.rect, tolerance: 1.5)
    else { throw Problem("无法核对窗口的位置和大小。") }
    let app = AXUIElementCreateApplication(scene.pid)
    AXUIElementSetMessagingTimeout(app, 0.10)
    var focused: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, "AXFocusedUIElement" as CFString, &focused)
    if status == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
      try rejectProtected(focused as! AXUIElement, pid: scene.pid)
    } else if status != .noValue {
      throw Problem("无法核对焦点是否安全，已停止读取。")
    }
    return (frame, title?.hashValue)
  }

  private static func rejectProtected(
    _ element: AXUIElement, pid: pid_t, window: AXUIElement? = nil
  ) throws {
    var actual: pid_t = 0
    var raw: CFArray?
    var names = [
      "AXRole", "AXSubrole", "AXProtectedContent", "AXTitle", "AXPlaceholderValue", "AXDescription",
    ]
    if window != nil { names += ["AXWindow", "AXTopLevelUIElement", "AXModal"] }
    AXUIElementSetMessagingTimeout(element, 0.10)
    guard AXUIElementGetPid(element, &actual) == .success, actual == pid else {
      throw Problem("命中位置不属于目标应用，已停止操作。")
    }
    guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
      let values = raw as? [AnyObject], values.count == names.count
    else { throw Problem("无法读取控件安全属性，已停止操作。") }
    try checkFields(values, window: window, hitWindow: window.map { CFEqual($0, element) } ?? false)
    {
      Desktop.exactSubrole(element)
    }
  }

  // A timeout in a label is not proof that it is private, but it cannot
  // safely be ignored either. Keep all three label checks fail-closed.
  static func checkFields(
    _ fields: [AnyObject], window: CFTypeRef?, hitWindow: Bool,
    exactSubrole: () -> AnyObject? = { nil }
  ) throws {
    let unknown = Problem("无法核实控件安全属性或文字信息，已停止操作。")
    guard fields.count == (window == nil ? 6 : 9), let role = fields[0] as? String,
      !role.isEmpty, !fields.dropFirst(2).contains(where: Desktop.failed)
    else { throw unknown }
    // AppKit may reject the batched subrole but answer a standalone lookup.
    // No retries for timeouts, revoked access, labels or protected content.
    var subrole = fields[1]
    if let error = Desktop.attributeError(subrole) {
      guard error == .failure, let exact = exactSubrole(), exact is NSString || exact is NSNull
      else { throw unknown }
      subrole = exact
    }
    func absent(_ value: AnyObject) -> Bool {
      value is NSNull
        || (CFGetTypeID(value) == AXValueGetTypeID()
          && AXValueGetType(value as! AXValue) == .axError)
    }
    guard subrole is NSString || absent(subrole), absent(fields[2]) || fields[2] is Bool,
      fields[3...5].allSatisfy({ $0 is NSString || absent($0) })
    else { throw unknown }
    guard role != "AXSecureTextField",
      subrole as? String != "AXSecureTextField", fields[2] as? Bool != true,
      !fields[3...5].compactMap({ $0 as? String }).contains(where: OCRWords.sensitive)
    else { throw Problem("目标可能属于安全输入或私密内容，已停止操作。") }
    let blocked = ["AXSheet", "AXDialog", "AXSystemDialog", "AXCloseButton"]
    guard !blocked.contains(role), !blocked.contains(subrole as? String ?? "")
    else { throw Problem("焦点或目标是对话框或关闭按钮，已停止操作。") }
    guard let window else { return }
    guard absent(fields[8]) || fields[8] as? Bool == false,
      hitWindow == (role == "AXWindow"),
      CFEqual(fields[6], window) || (hitWindow && absent(fields[6])),
      CFEqual(fields[7], window) || absent(fields[7])
    else { throw Problem("命中目标已不在原窗口或出现了对话框，已停止操作。") }
  }

  struct Surface {
    let id: CGWindowID
    let pid: pid_t?
    let frame: CGRect
    let visible: Bool

    static func choose(_ candidates: [Self], pid: pid_t, frame: CGRect, expected: CGWindowID?)
      throws -> Int
    {
      let matches = candidates.indices.filter { index in
        let candidate = candidates[index]
        return candidate.visible && candidate.pid == pid
          && OCRWords.samePosition(candidate.frame, frame, tolerance: 1.5)
      }
      guard matches.count == 1, let index = matches.first,
        expected == nil || expected == candidates[index].id
      else { throw Problem("不能唯一确认这个前台窗口，请移开重叠窗口后重试。") }
      return index
    }

    struct Display {
      let bounds: CGRect
      let work: CGRect

      // Convert the visible frame relative to its own display. Secondary
      // displays may have negative origins in either coordinate system.
      init?(bounds: CGRect, screen: CGRect, visible: CGRect) {
        guard !bounds.isEmpty, bounds.size == screen.size, screen.contains(visible),
          !visible.isEmpty
        else { return nil }
        self.bounds = bounds
        work = CGRect(
          x: bounds.minX + (visible.minX - screen.minX),
          y: bounds.minY + (screen.maxY - visible.maxY),
          width: visible.width, height: visible.height)
      }

      func interior(_ rect: CGRect) -> Bool {
        // The visible frame excludes a fixed Dock. Auto-hide may reclaim
        // that strip, so also stay away from all three possible Dock edges.
        work.width > 48 && work.height > 48 && work.insetBy(dx: 24, dy: 24).contains(rect)
          && rect.minX > bounds.minX + 128 && rect.maxX < bounds.maxX - 128
          && rect.maxY < bounds.maxY - 128
      }
    }

    struct DockIdentity {
      let pid: pid_t
      let bundle: String
      let path: String
      let executable: String
      let appleSigned: Bool

      func authentic(owner: pid_t) -> Bool {
        let system = "/System/Library/CoreServices/Dock.app"
        return pid > 1 && pid == owner && bundle == "com.apple.dock" && path == system
          && executable == system + "/Contents/MacOS/Dock" && appleSigned
      }
    }

    private struct Cover: Equatable {
      let id: CGWindowID
      let owner: pid_t
    }

    // Overlay.swift constructs one pass-through cursor panel of this size.
    // Captions, number panels and previous-target markers are not cursors.
    static let pointerSize = CGSize(width: 96, height: 96)

    static func checkStack(
      _ read: () throws -> [[String: Any]], rect: CGRect, pid: pid_t, windowID: CGWindowID,
      ignoring: Set<CGWindowID>, display: Display?, identity: (pid_t) -> DockIdentity?,
      verifyHit: (CGPoint) throws -> Void
    ) throws {
      let blocked = Problem("文字被其他窗口遮挡，请移开遮挡后重试。")
      // Geometry only identifies a *candidate*. It never proves that this
      // is the system Dock or that the requested text is accessible.
      func cover() throws -> Cover? {
        var candidate: Cover?
        var transparent = false
        for info in try read() {
          guard let id = info[kCGWindowNumber as String] as? CGWindowID, id != 0,
            let owner = info[kCGWindowOwnerPID as String] as? pid_t,
            let bounds = info[kCGWindowBounds as String] as? [String: Any],
            let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
            frame.origin.x.isFinite, frame.origin.y.isFinite,
            frame.width.isFinite, frame.height.isFinite, frame.size.width >= 0,
            frame.size.height >= 0
          else { throw Problem("无法核对上层窗口，已停止操作。") }
          let layer = info[kCGWindowLayer as String] as? Int
          let alpha = info[kCGWindowAlpha as String] as? Double
          if id == windowID {
            guard owner == pid, layer == 0, let alpha, alpha > 0, alpha <= 1, frame.contains(rect)
            else { throw Problem("目标窗口所属的应用或可见范围已变化。") }
            if candidate != nil && transparent { throw blocked }
            return candidate
          }
          if owner == getpid() && ignoring.contains(id) && frame.size == pointerSize { continue }
          guard frame.intersects(rect) else { continue }
          if alpha == 0 && owner == pid {
            transparent = true
            continue
          }
          guard candidate == nil, owner > 1, owner != pid, alpha == 1,
            layer == Int(CGWindowLevelForKey(.dockWindow)), let display,
            frame == display.bounds, display.interior(rect)
          else { throw blocked }
          candidate = Cover(id: id, owner: owner)
        }
        throw Problem("目标窗口已不在屏幕上，已停止操作。")
      }
      let candidate = try cover()
      var points = [CGPoint(x: rect.midX, y: rect.midY)]
      if let candidate {
        guard identity(candidate.owner)?.authentic(owner: candidate.owner) == true
        else { throw blocked }
        let inside = rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2)
        for x in [inside.minX, inside.maxX] {
          for y in [inside.minY, inside.maxY] { points.append(CGPoint(x: x, y: y)) }
        }
      }
      for point in points {
        try Task.checkCancellation()
        try verifyHit(point)
      }
      // A small overlay can appear during the AX round trips.
      guard try cover() == candidate else { throw blocked }
    }
  }

  private static func systemDock(_ pid: pid_t) -> Surface.DockIdentity? {
    guard let app = NSRunningApplication(processIdentifier: pid),
      let bundle = app.bundleIdentifier, bundle == "com.apple.dock",
      let path = app.bundleURL, path.isFileURL, let executable = app.executableURL,
      executable.isFileURL, app.isFinishedLaunching, !app.isTerminated
    else { return nil }
    // Verify the running code, not just its self-reported bundle identifier.
    var code: SecCode?
    var requirement: SecRequirement?
    let attrs = [kSecGuestAttributePid as String: NSNumber(value: pid)]
    let rule = "anchor apple and identifier \"com.apple.dock\""
    guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, [], &code) == errSecSuccess,
      let code, SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
      let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
      !app.isTerminated, NSRunningApplication(processIdentifier: pid)?.isEqual(app) == true
    else { return nil }
    return Surface.DockIdentity(
      pid: app.processIdentifier, bundle: bundle,
      path: path.resolvingSymlinksInPath().standardizedFileURL.path,
      executable: executable.resolvingSymlinksInPath().standardizedFileURL.path, appleSigned: true)
  }

  private static func unobstructed(
    _ rect: CGRect, in scene: Scene, windowID: CGWindowID, titleHash: Int?
  ) async throws {
    guard let window = scene.window else { throw Problem("无法核对目标窗口。") }
    let center = CGPoint(x: rect.midX, y: rect.midY)
    var ids = [CGDirectDisplayID](repeating: 0, count: 2)
    var count: UInt32 = 0
    guard CGGetDisplaysWithPoint(center, 2, &ids, &count) == .success, count == 1,
      CGDisplayBounds(ids[0]).contains(rect)
    else { throw Problem("文字超出单一屏幕的可见范围。") }
    let displayID = ids[0]
    let (ignoring, display) = await MainActor.run {
      let transparent = Set(
        NSApp.windows.filter {
          $0 is NSPanel && $0.isVisible && $0.ignoresMouseEvents && !$0.isOpaque
            && $0.level == .statusBar && $0.frame.size == Surface.pointerSize && $0.windowNumber > 0
        }.map { CGWindowID($0.windowNumber) })
      let screen = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
          == displayID
      }
      let area = screen.flatMap {
        Surface.Display(
          bounds: CGDisplayBounds(displayID), screen: $0.frame, visible: $0.visibleFrame)
      }
      return (transparent, area)
    }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.10)
    func stack() throws -> [[String: Any]] {
      try recheck(scene, frame: scene.rect, titleHash: titleHash)
      guard
        let all = CGWindowListCopyWindowInfo(
          [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
      else { throw Problem("无法核对窗口是否被遮挡。") }
      return all
    }
    try Surface.checkStack(
      stack, rect: rect, pid: scene.pid, windowID: windowID, ignoring: ignoring, display: display,
      identity: systemDock
    ) { point in
      var hit: AXUIElement?
      guard !IsSecureEventInputEnabled(),
        NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid,
        AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
        let hit
      else { throw Problem("无法核实文字位置，未发送点击。") }
      try rejectProtected(hit, pid: scene.pid, window: window)
    }
  }
}

/// Shared by the native capture path and the in-memory Vision fixtures.
enum OCRWords {
  struct Line {
    let text: String
    let confidence: Float
    let box: CGRect
  }

  static func sensitive(_ text: String) -> Bool {
    let compact = key(text)
    let digits = compact.filter(\.isNumber).count
    return ScreenText.isPrivate(text) || ScreenText.isPrivate(compact)
      || (digits >= 4 && compact.allSatisfy { $0.isNumber || $0 == "-" })
      || [
        "安全码", "银行卡", "身份证", "私钥", "助记词", "私密", "密文", "恢复码", "token", "pin码",
        "recoverykey", "one-timecode", "passphrase", "securitycode", "cvv",
      ].contains(where: compact.contains)
      || ["otp", "pin"].contains(compact)
  }

  private static func key(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter {
      !$0.isWhitespace
    }
  }

  static func query(_ raw: String) throws -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 80,
      text.rangeOfCharacter(from: .controlCharacters) == nil, !sensitive(text)
    else { throw Problem("请指定简短、非私密的屏幕文字。") }
    return text
  }

  static func samePosition(_ first: CGRect, _ second: CGRect, tolerance: CGFloat = 3) -> Bool {
    abs(first.minX - second.minX) <= tolerance && abs(first.minY - second.minY) <= tolerance
      && abs(first.maxX - second.maxX) <= tolerance && abs(first.maxY - second.maxY) <= tolerance
  }

  static func find(_ label: String, in image: CGImage, frame: CGRect) throws -> CGRect {
    try Task.checkCancellation()
    let text = try query(label)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    request.usesLanguageCorrection = false
    request.minimumTextHeight = max(0.001, 8 / Float(image.height))
    do {
      try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
    } catch { throw Problem("本机文字识别暂时不可用。") }
    try Task.checkCancellation()
    let lines = (request.results ?? []).compactMap { observation -> Line? in
      guard let best = observation.topCandidates(1).first else { return nil }
      return Line(text: best.string, confidence: best.confidence, box: observation.boundingBox)
    }
    return try select(text, lines: lines, frame: frame)
  }

  static func select(_ label: String, lines: [Line], frame: CGRect) throws -> CGRect {
    let wanted = key(try query(label))
    let matching = lines.filter { key($0.text).contains(wanted) }
    guard !matching.isEmpty else { throw Problem("在前台窗口里没有找到这段文字。") }
    guard matching.count == 1, let line = matching.first, key(line.text) == wanted else {
      throw Problem("这段文字不唯一或不完整，请指定完整、唯一的标签。")
    }
    let box = line.box
    guard line.confidence >= 0.5, !sensitive(line.text), !box.isEmpty,
      CGRect(x: 0, y: 0, width: 1, height: 1).contains(box)
    else { throw Problem("识别结果不够可靠或涉及私密内容，已停止操作。") }
    // Vision's normalized origin is bottom-left. AX uses global top-left
    // screen points, including displays whose origins have negative offsets.
    let result = CGRect(
      x: frame.minX + frame.width * box.minX,
      y: frame.minY + frame.height * (1 - box.maxY),
      width: frame.width * box.width, height: frame.height * box.height)
    guard result.width >= 3, result.height >= 3, frame.contains(result)
    else { throw Problem("文字区域太小或超出原窗口。") }
    return result
  }
}
