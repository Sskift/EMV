import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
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
    let source = Source(
      scene: Scene(
        pid: scene.pid, app: scene.app, bundle: scene.bundle, window: scene.window,
        requiredTitle: scene.requiredTitle, rect: scene.rect))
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
      try Task.checkCancellation()
      guard !IsSecureEventInputEnabled(),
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
    // Ignore EMV's transparent, mouse-pass-through pointer only.
    let transparent = await MainActor.run {
      Set(
        NSApp.windows.filter { $0.isVisible && $0.ignoresMouseEvents && $0.windowNumber > 0 }
          .map { CGWindowID($0.windowNumber) })
    }
    try recheck(scene, frame: frame, titleHash: titleHash)
    try unobstructed(rect, in: scene, windowID: window.windowID, ignoring: transparent)
    try Task.checkCancellation()
    let pinned = Source(
      scene: Scene(
        pid: scene.pid, app: scene.app, bundle: scene.bundle,
        window: scene.window, requiredTitle: scene.requiredTitle, rect: frame))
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

  private static func rejectProtected(_ element: AXUIElement, pid: pid_t) throws {
    var actual: pid_t = 0
    var raw: CFArray?
    let names = [
      "AXRole", "AXSubrole", "AXProtectedContent", "AXTitle", "AXPlaceholderValue", "AXDescription",
    ]
    AXUIElementSetMessagingTimeout(element, 0.10)
    guard AXUIElementGetPid(element, &actual) == .success, actual == pid,
      AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
      let values = raw as? [AnyObject], values.count == names.count,
      let role = values[0] as? String, role != "AXSecureTextField",
      values[1] as? String != "AXSecureTextField", values[2] as? Bool != true,
      !values[3...].compactMap({ $0 as? String }).contains(where: OCRWords.sensitive)
    else { throw Problem("目标可能属于安全输入或私密内容，已停止操作。") }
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

    static func checkStack(
      _ all: [[String: Any]], rect: CGRect, pid: pid_t, windowID: CGWindowID,
      ignoring: Set<CGWindowID>
    ) throws {
      for info in all {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID else {
          throw Problem("无法核对上层窗口，已停止操作。")
        }
        if id == windowID {
          guard info[kCGWindowOwnerPID as String] as? pid_t == pid else {
            throw Problem("目标窗口所属的应用已变化。")
          }
          return
        }
        if ignoring.contains(id) || (info[kCGWindowAlpha as String] as? Double ?? 1) <= 0.01 {
          continue
        }
        guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
          let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          !frame.intersects(rect)
        else { throw Problem("文字被其他窗口遮挡，请移开遮挡后重试。") }
      }
      throw Problem("目标窗口已不在屏幕上，已停止操作。")
    }
  }

  private static func unobstructed(
    _ rect: CGRect, in scene: Scene, windowID: CGWindowID, ignoring: Set<CGWindowID>
  ) throws {
    guard let window = scene.window,
      let all = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
    else { throw Problem("无法核对窗口是否被遮挡。") }
    var displayID: CGDirectDisplayID = 0
    var count: UInt32 = 0
    let center = CGPoint(x: rect.midX, y: rect.midY)
    guard CGGetDisplaysWithPoint(center, 1, &displayID, &count) == .success, count == 1
    else { throw Problem("文字在屏幕可见范围以外。") }
    try Surface.checkStack(all, rect: rect, pid: scene.pid, windowID: windowID, ignoring: ignoring)
    var hit: AXUIElement?
    var parent: CFTypeRef?
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.10)
    guard
      AXUIElementCopyElementAtPosition(system, Float(rect.midX), Float(rect.midY), &hit)
        == .success,
      let hit
    else { throw Problem("无法核实文字位置，未发送点击。") }
    try rejectProtected(hit, pid: scene.pid)
    if !CFEqual(hit, window) {
      guard AXUIElementCopyAttributeValue(hit, "AXWindow" as CFString, &parent) == .success,
        let parent, CFEqual(parent, window)
      else { throw Problem("命中目标已不在原窗口，已停止操作。") }
    }
    try scene.checked()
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
