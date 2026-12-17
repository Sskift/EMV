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
    func info(_ id: UInt32, _ owner: Int32, _ bounds: CGRect, alpha: Double = 1) -> [String: Any] {
      [
        kCGWindowNumber as String: NSNumber(value: id),
        kCGWindowOwnerPID as String: NSNumber(value: owner),
        kCGWindowBounds as String: bounds.dictionaryRepresentation,
        kCGWindowAlpha as String: NSNumber(value: alpha),
      ]
    }
    let window = info(7, 41, frame)
    let target = CGRect(x: -1100, y: 180, width: 80, height: 20)
    let panel = info(12, 51, target)
    let pointer = info(22, getpid(), target)
    let outside = info(5, 51, target.offsetBy(dx: 350, dy: 100))
    let clear = info(4, 41, frame, alpha: 0)
    try Surface.checkStack(
      [pointer, outside, clear, window, panel], rect: target, pid: 41,
      windowID: 7, ignoring: [22])
    check(true, "clear target despite lower windows and transparent pointer")
    for stack in [
      [panel, window], [info(88, 41, frame), window], [info(7, 51, frame)],
      [outside, panel], [[:], window], [pointer, window],
    ] {
      try blocked("covered, malformed or missing window") {
        try Surface.checkStack(stack, rect: target, pid: 41, windowID: 7, ignoring: [])
      }
    }
    let gate = WindowText.Approval()
    try blocked("unconfirmed click") { try gate.claim(confirmed: false) }
    try gate.claim(confirmed: true)
    try blocked("replayed approval") { try gate.claim(confirmed: true) }
  }

  func run() throws {
    try labels()
    try surfaces()
    try recognition()
    print("PASS \(total) window text checks using in-memory synthetic data only")
  }
}

@main
private enum WindowTextTests {
  static func main() throws { try TextFixtures().run() }
}
