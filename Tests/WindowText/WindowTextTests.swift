import ApplicationServices
import CoreGraphics
import CoreText
import Foundation
import VoiceCore

/// CPU-generated text only. No window server, screen capture, permission
/// prompt, network, user content or image file is involved.
private final class TextFixtures {
  private var total = 0
  private let frame = CGRect(x: -1200, y: 80, width: 720, height: 440)
  private let words: [(String, CGFloat, CGFloat)] = [
    ("稍后提醒", 200, 90), ("Update", 540, 145), ("保存文稿", 360, 250), ("HELLO EMV", 520, 360),
  ]

  private func check(_ ok: Bool, _ reason: String, line: UInt = #line) {
    guard ok else { fatalError("L\(line) \(reason)") }
    total += 1
  }

  private func blocked(_ reason: String, contains: String? = nil, _ body: () throws -> Void) throws
  {
    do {
      try body()
      fatalError("Unexpectedly accepted \(reason)")
    } catch let problem as Problem {
      if let contains {
        check(problem.localizedDescription.contains(contains), reason)
      } else {
        total += 1
      }
    }
  }

  private func image(_ lines: [(String, CGFloat, CGFloat)], scale: CGFloat) -> CGImage {
    let width = Int(frame.width * scale)
    let height = Int(frame.height * scale)
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 24 * scale, nil)
    for (label, x, y) in lines {
      let text = NSAttributedString(
        string: label,
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): font,
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
            gray: 0, alpha: 1),
        ])
      let line = CTLineCreateWithAttributedString(text)
      let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
      context.textPosition = CGPoint(
        x: x * scale - bounds.midX, y: CGFloat(height) - y * scale - bounds.midY)
      CTLineDraw(line, context)
    }
    return context.makeImage()!
  }

  private func recognition() throws {
    var timings = [Int]()
    var first: CGRect?
    for scale in [CGFloat(2), 1, 2] {
      let bitmap = image(words, scale: scale)
      for (label, x, y) in [words[2], words[1]] {
        let start = Latency.now()
        let hit = try OCRWords.find(label, in: bitmap, frame: frame)
        timings.append(Int((Latency.now() - start).rounded()))
        check(abs(hit.midX - (frame.minX + x)) <= 5, "global X \(scale)")
        check(abs(hit.midY - (frame.minY + y)) <= 5, "global Y \(scale)")
        if scale == 2 && label == "保存文稿" {
          if let first {
            check(OCRWords.samePosition(first, hit), "stable re-read")
          } else {
            first = hit
          }
        }
      }
    }
    let shifted = image([("保存文稿", 110, 70)], scale: 2)
    let moved = try OCRWords.find("保存文稿", in: shifted, frame: frame)
    check(!OCRWords.samePosition(first!, moved), "same label moved before approval")
    let duplicate = image([("Update", 200, 68), ("Update", 295, 320)], scale: 2)
    try blocked("duplicate OCR labels", contains: "不唯一") {
      _ = try OCRWords.find("Update", in: duplicate, frame: frame)
    }
    try blocked("missing OCR label", contains: "没有找到") {
      _ = try OCRWords.find("Missing", in: duplicate, frame: frame)
    }
    print("Vision-only synthetic runs, ms [2x zh, 2x en, 1x zh, 1x en, 2x zh, 2x en] \(timings)")
  }

  private func labels() throws {
    for term in [
      "", " ", "密码", "密 码", "密钥", "OTP", "API Key", "ＢＥＡＲＥＲ token",
      "安全码", "验证码", "私钥", "安全\n输入", "123-456", "https://example.invalid",
      "abc@example.invalid", String(repeating: "a", count: 81),
    ] {
      try blocked("unsafe label") { _ = try OCRWords.query(term) }
    }
    func line(_ value: String, _ confidence: Float = 1, _ rect: CGRect? = nil) -> OCRWords.Line {
      OCRWords.Line(
        text: value, confidence: confidence,
        box: rect ?? CGRect(x: 0.1, y: 0.75, width: 0.2, height: 0.1))
    }
    let full = try OCRWords.select("Save", lines: [line("Ｓａｖｅ")], frame: frame)
    check(abs(full.minX - (frame.minX + 72)) < 0.1, "negative monitor")
    check(abs(full.minY - (frame.minY + 66)) < 0.1, "bottom to top conversion")
    let chinese = try OCRWords.select("保存", lines: [line("保 存", 0.5)], frame: frame)
    check(full == chinese, "OCR whitespace and width normalization")
    for rejected in [
      [line("Save"), line("Save")], [line("Save"), line("SAVE")],
      [line("Save"), line("Save As")], [line("Do not Save")], [line("Save Save")],
      [line("Save", 0.3)], [line("Save", 1, .zero)],
      [line("Save", 1, CGRect(x: 0.9, y: 0.3, width: 0.3, height: 0.1))],
    ] {
      try blocked("ambiguous, weak or invalid OCR") {
        _ = try OCRWords.select("Save", lines: rejected, frame: frame)
      }
    }
    check(!OCRWords.samePosition(full, full.offsetBy(dx: 4, dy: 0)), "position tolerance")
    check(!OCRWords.samePosition(full, full.insetBy(dx: -8, dy: 0)), "size tolerance")
  }

  private func info(
    _ id: UInt32, _ owner: Int32, _ bounds: CGRect, layer: Int = 0, alpha: Double = 1
  ) -> [String: Any] {
    [
      kCGWindowNumber as String: NSNumber(value: id),
      kCGWindowOwnerPID as String: NSNumber(value: owner),
      kCGWindowBounds as String: bounds.dictionaryRepresentation,
      kCGWindowLayer as String: NSNumber(value: layer),
      kCGWindowAlpha as String: NSNumber(value: alpha),
    ]
  }

  private func surfaces() throws {
    typealias Surface = WindowText.Surface
    let wanted = Surface(id: 7, pid: 41, frame: frame, visible: true)
    let other = Surface(id: 8, pid: 51, frame: frame, visible: true)
    let hidden = Surface(id: 9, pid: 41, frame: frame, visible: false)
    let moved = Surface(id: 10, pid: 41, frame: frame.offsetBy(dx: 8, dy: 0), visible: true)
    let duplicate = Surface(id: 11, pid: 41, frame: frame, visible: true)
    let selection = try Surface.choose(
      [other, hidden, moved, wanted], pid: 41, frame: frame, expected: 7)
    check(selection == 3, "require PID, frame, visibility and exact ID")
    for stack in [[wanted, duplicate], [duplicate], [moved], [other], [hidden], []] {
      try blocked("ambiguous or replaced window") {
        _ = try Surface.choose(stack, pid: 41, frame: frame, expected: 7)
      }
    }
    let window = info(7, 41, frame)
    let target = CGRect(x: -1100, y: 180, width: 80, height: 20)
    let panel = info(12, 51, target)
    let pointer = info(22, getpid(), CGRect(origin: target.origin, size: Surface.pointerSize))
    let outside = info(5, 51, target.offsetBy(dx: 350, dy: 100))
    let clear = info(4, 41, frame, alpha: 0)
    var hits = [CGPoint]()
    try Surface.checkStack(
      { [pointer, outside, clear, window, panel] }, rect: target, pid: 41,
      windowID: 7, ignoring: [22], display: nil, identity: { _ in nil },
      verifyHit: { hits.append($0) })
    check(hits == [CGPoint(x: target.midX, y: target.midY)], "normal center hit")
    for stack in [
      [panel, window], [info(88, 41, frame), window], [info(7, 51, frame)],
      [outside, panel], [[:], window], [pointer, window],
    ] {
      try blocked("covered, malformed or missing window") {
        try Surface.checkStack(
          { stack }, rect: target, pid: 41, windowID: 7, ignoring: [], display: nil,
          identity: { _ in nil }, verifyHit: { _ in })
      }
    }
    let gate = WindowText.Approval()
    try blocked("unconfirmed click") { try gate.claim(confirmed: false) }
    try gate.claim(confirmed: true)
    try blocked("replayed approval") { try gate.claim(confirmed: true) }
  }

  private func dockCover() throws {
    typealias Surface = WindowText.Surface
    typealias Identity = Surface.DockIdentity
    typealias Stack = [[String: Any]]
    let bounds = CGRect(x: -1440, y: -330, width: 1440, height: 900)
    let screen = CGRect(x: -1440, y: 42, width: 1440, height: 900)
    let visible = CGRect(x: -1350, y: 92, width: 1350, height: 826)
    let display = Surface.Display(bounds: bounds, screen: screen, visible: visible)!
    check(
      display.work == CGRect(x: -1350, y: -306, width: 1350, height: 826),
      "AppKit to Quartz work area on secondary screen")
    check(
      Surface.Display(bounds: bounds, screen: visible, visible: visible) == nil,
      "mismatched display coordinates")
    check(
      Surface.Display(bounds: bounds, screen: screen, visible: screen.offsetBy(dx: 0, dy: 2))
        == nil,
      "invalid visible area")
    let target = CGRect(x: -1100, y: 180, width: 80, height: 20)
    let level = Int(CGWindowLevelForKey(.dockWindow))
    let dock = info(6, 82, bounds, layer: level)
    let window = info(7, 41, bounds)
    let tiny = CGRect(x: target.minX + 1, y: target.minY + 1, width: 2, height: 2)
    let panel = info(8, 99, tiny, layer: level + 1)
    let expected = [dock, window]
    let path = "/System/Library/CoreServices/Dock.app"
    let executable = path + "/Contents/MacOS/Dock"
    func identity(
      pid: pid_t = 82, bundle: String = "com.apple.dock", file: String? = nil,
      binary: String? = nil, signed: Bool = true
    ) -> Identity {
      Identity(
        pid: pid, bundle: bundle, path: file ?? path, executable: binary ?? executable,
        appleSigned: signed)
    }
    var hits: [CGPoint] = []
    var stacks = 0
    func verify(
      _ stack: Stack, at rect: CGRect? = nil, after: Stack? = nil, noScreen: Bool = false,
      owner: Identity? = nil, missingOwner: Bool = false, reject: Int? = nil,
      inspect: (CGPoint) throws -> Void = { _ in }
    ) throws {
      hits.removeAll()
      stacks = 0
      try Surface.checkStack(
        {
          stacks += 1
          return stacks == 1 ? stack : (after ?? stack)
        }, rect: rect ?? target, pid: 41, windowID: 7, ignoring: [22],
        display: noScreen ? nil : display,
        identity: { _ in missingOwner ? nil : owner ?? identity() },
        verifyHit: { point in
          if hits.count == reject { throw Problem("synthetic AX refusal") }
          try inspect(point)
          hits.append(point)
        })
    }
    try verify(expected)
    check(hits.count == 5 && Set(hits).count == 5, "five distinct samples")
    check(hits.first == CGPoint(x: target.midX, y: target.midY), "center is mandatory")
    check(hits.allSatisfy(target.contains) && stacks == 2, "interior samples then fresh stack")
    let pointer = CGRect(origin: target.origin, size: Surface.pointerSize)
    try verify([info(22, getpid(), pointer), dock, window, panel])
    check(hits.count == 5, "actual local pointer and lower overlays do not mask the target")

    // Mirror the title in Tests/Surface/Surface.swift with synthetic pixels
    // and the AXStaticText shape of a non-editable NSTextField. No AXValue
    // text read is needed when the title, description and placeholder are nil.
    let heading = "桌面操作练习"
    let bitmap = image([(heading, 105, 45)], scale: 2)
    let recognized = try OCRWords.find(heading, in: bitmap, frame: frame)
    let original = "window" as NSString
    var missing = AXError.attributeUnsupported
    let absent = AXValueCreate(.axError, &missing)!
    try verify(expected, at: recognized) { point in
      guard recognized.contains(point) else { throw Problem("outside label") }
      try WindowText.checkFields(
        [
          "AXStaticText" as NSString, absent, absent, NSNull(), absent, absent, original, original,
          absent,
        ],
        window: original, hitWindow: false)
    }
    check(hits.count == 5 && abs(recognized.midX - frame.minX - 105) < 5, "fixture heading located")
    for index in 0..<5 {
      try blocked("any failed AX hit rejects the whole result", contains: "synthetic") {
        try verify(expected, reject: index)
      }
      check(hits.count == index, "stop on the first unsafe sample")
    }
    for spoof in [
      identity(pid: 81), identity(bundle: "com.example.dock"), identity(signed: false),
      identity(file: "/Applications/Dock.app"), identity(binary: executable + ".copy"),
      identity(file: path + "/../Dock.app"),
    ] {
      try blocked("spoofed Dock identity") { try verify(expected, owner: spoof) }
      check(hits.isEmpty, "never probe untrusted overlays")
    }
    try blocked("Dock process vanished") { try verify(expected, missingOwner: true) }
    try blocked("no display identity") { try verify(expected, noScreen: true) }
    var unknownLayer = dock
    unknownLayer.removeValue(forKey: kCGWindowLayer as String)
    var unknownAlpha = dock
    unknownAlpha.removeValue(forKey: kCGWindowAlpha as String)
    for cover in [
      info(6, 82, bounds, layer: level + 1), info(6, 82, bounds, layer: level - 1),
      info(6, 82, bounds, layer: level, alpha: 0.999),
      info(6, 82, bounds.offsetBy(dx: 0.5, dy: 0), layer: level),
      info(6, 82, bounds.insetBy(dx: 1, dy: 1), layer: level),
      info(6, 82, target, layer: level), info(6, 99, bounds, layer: level),
      info(22, 99, pointer), info(22, getpid(), target), unknownLayer, unknownAlpha,
    ] {
      try blocked("only the exact Dock level, display, opacity and PID qualify") {
        try verify([cover, window])
      }
    }
    for obstacle in [
      panel, info(9, 82, tiny, layer: level), info(10, 41, target),
      info(11, 51, tiny, alpha: 0.001), info(12, 82, bounds, layer: level),
      info(13, 41, target, alpha: 0),
    ] {
      for stack in [[obstacle, dock, window], [dock, obstacle, window]] {
        try blocked("second overlay above or below the Dock surface") { try verify(stack) }
      }
    }
    for changed in [
      [panel, dock, window], [window], [info(15, 82, bounds, layer: level), window],
      [dock, info(7, 99, bounds)], [dock, info(7, 41, tiny)],
      [dock, info(7, 41, bounds, alpha: 0)],
    ] {
      try blocked("stack changed during AX verification") { try verify(expected, after: changed) }
      check(hits.count == 5, "second stack check is after the five hits")
    }
    for rect in [
      CGRect(x: -1320, y: 180, width: 80, height: 20),
      CGRect(x: -200, y: 180, width: 80, height: 20),
      CGRect(x: -1100, y: 430, width: 80, height: 20),
      CGRect(x: -1100, y: -291, width: 80, height: 20),
    ] {
      try blocked("target extends into Dock or menu bar safety margin") {
        try verify(expected, at: rect)
      }
    }
  }

  private func securityFields() throws {
    let window = "fixture" as NSString
    let other = "other" as NSString
    let fields: [AnyObject] = [
      "AXStaticText" as NSString, NSNull(), NSNumber(value: false), "保存文稿" as NSString,
      NSNull(), NSNull(), window, window, NSNumber(value: false),
    ]
    try WindowText.checkFields(fields, window: window, hitWindow: false)
    var direct = fields
    direct[0] = "AXWindow" as NSString
    direct[6] = NSNull()
    direct[7] = NSNull()
    try WindowText.checkFields(direct, window: window, hitWindow: true)
    check(true, "actual window and child of the same window")
    for (index, value) in [
      (0, "AXSecureTextField" as NSString), (1, "AXSecureTextField" as NSString),
      (2, NSNumber(value: true)), (3, "密码" as NSString), (4, "OTP" as NSString),
      (5, "token" as NSString), (6, other), (6, NSNull()), (7, other),
      (8, NSNumber(value: true)), (0, "AXSheet" as NSString), (1, "AXSystemDialog" as NSString),
      (1, "AXCloseButton" as NSString), (0, "AXWindow" as NSString),
    ] as [(Int, AnyObject)] {
      var modified = fields
      modified[index] = value
      try blocked("private, modal or wrong-window hit") {
        try WindowText.checkFields(modified, window: window, hitWindow: false)
      }
    }
    for index in fields.indices {
      var failure = AXError.cannotComplete
      var modified = fields
      modified[index] = AXValueCreate(.axError, &failure)!
      try blocked("an unreadable field still stops", contains: "无法核实") {
        try WindowText.checkFields(modified, window: window, hitWindow: false) {
          fatalError("a timeout must not be retried")
        }
      }
    }
    var failure = AXError.failure
    let failed = AXValueCreate(.axError, &failure)!
    var recoverable = fields
    recoverable[1] = failed
    let focus = Array(recoverable.prefix(6))
    for subrole in ["AXDialog", "AXSecureTextField", "AXSheet"] {
      try blocked("unsafe focused subrole after retry") {
        try WindowText.checkFields(focus, window: nil, hitWindow: false) { subrole as NSString }
      }
    }
    for answer in [NSNull(), "AXText" as NSString] as [AnyObject] {
      var retries = 0
      try WindowText.checkFields(recoverable, window: window, hitWindow: false) {
        retries += 1
        return answer
      }
      check(retries == 1, "only a proven single subrole response recovers")
    }
    for answer in [nil, failed, "AXSecureTextField" as NSString, "AXDialog" as NSString]
      as [AnyObject?]
    {
      try blocked("unknown or protected standalone subrole") {
        try WindowText.checkFields(recoverable, window: window, hitWindow: false) { answer }
      }
    }
    for other in [0, 2, 3, 4, 5, 6, 7, 8] {
      var modified = recoverable
      modified[other] = failed
      try blocked("a second unreadable field cannot be dropped") {
        try WindowText.checkFields(modified, window: window, hitWindow: false) {
          fatalError("do not retry a non-isolated subrole error")
        }
      }
    }
  }

  func run() throws {
    try labels()
    try surfaces()
    try dockCover()
    try securityFields()
    try recognition()
    print("PASS \(total) window text checks using in-memory synthetic data only")
  }
}

@main
private enum WindowTextTests {
  static func main() throws { try TextFixtures().run() }
}
