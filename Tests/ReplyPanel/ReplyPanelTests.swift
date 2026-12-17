import AppKit
import Foundation
import QuartzCore
import SwiftUI

// Synthetic, offline checks only: no Control, panel presentation, input, or permissions.
private struct Failure: Error, CustomStringConvertible {
  let description: String
}

@MainActor private final class ReplyPanelActionProbe {
  var stopCalls = 0
}

private struct Scenario {
  let name: String
  let phase: ReplyPhase
  let text: String
  var expanded = false
  var dark = false
  var followsTail = true
  var compactShort = false
}

@main
@MainActor
enum ReplyPanelTests {
  private static let scale: CGFloat = 2
  private static let answer = "按 ⇧⌘4，然后拖出要保留的范围。松开即可截图，按 Esc 可取消。"

  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.appearance = NSAppearance(named: .aqua)
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      guard args.count <= 1 else { throw Failure(description: "usage: ReplyPanelTests [PNG_DIRECTORY]") }
      try checkPrewarm()
      try checkRules()
      if let path = args.first {
        let output = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try renderAll(to: output)
      }
      print("PASS: production reply rules and synthetic native rendering checks; no visible/active windows")
    } catch {
      FileHandle.standardError.write(Data(("FAIL: \(error)\n").utf8))
      exit(EXIT_FAILURE)
    }
  }

  private static func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw Failure(description: message) }
  }

  private static func checkPrewarm() throws {
    let probe = ReplyPanelActionProbe()
    let panel = ReplyPanel()
    panel.onStop = { probe.stopCalls += 1 }
    let initial = panel.prewarmSnapshot
    panel.prewarmIfIdle()
    let first = panel.prewarmSnapshot
    let window = try requireValue(first.window, "prewarm must create a window")
    let hosting = try requireValue(
      window.contentView as? NSHostingView<ReplyPanelView>, "prewarm must create the real hosting view")
    try require(hosting.window === window, "prewarmed hosting view must belong to its window")
    try requireHidden(window, "prewarm")
    let size = window.frame.size
    panel.prewarmIfIdle()
    let repeated = panel.prewarmSnapshot
    try require(repeated.window === window, "prewarm must reuse its window")
    try require(repeated.modelText == initial.modelText && repeated.hasTasks == initial.hasTasks,
                "prewarm must preserve model and task state")
    try require(repeated.window?.frame.size == size, "prewarm must preserve window size")
    try requireHidden(window, "repeated prewarm")

    let nonempty = ReplyPanel()
    nonempty.show("非空", phase: .idle)
    nonempty.prewarmIfIdle()
    try require(nonempty.prewarmSnapshot.window == nil, "nonempty idle state must not prewarm")
    try require(probe.stopCalls == 0, "prewarm must not stop the reply")
  }

  private static func requireValue<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw Failure(description: message) }
    return value
  }

  private static func checkRules() throws {
    try require(!ReplyRules.shouldShow(phase: .idle, manuallyClosed: false), "idle must stay hidden")
    try require(ReplyRules.shouldShow(phase: .thinking, manuallyClosed: false), "thinking must show")
    try require(!ReplyRules.shouldShow(phase: .answer, manuallyClosed: true), "manual close must suppress later states")
    try require(!ReplyRules.canExpire(phase: .streaming, expanded: false, hovered: false), "streaming must not expire")
    try require(!ReplyRules.canExpire(phase: .confirmation, expanded: false, hovered: false), "confirmation must persist")
    try require(ReplyRules.canExpire(phase: .answer, expanded: false, hovered: false), "compact answer must expire")
    try require(!ReplyRules.canExpire(phase: .answer, expanded: true, hovered: false), "expanded answer must persist")
    try require(!ReplyRules.canExpire(phase: .answer, expanded: false, hovered: true), "hover must suspend expiry")
    try require(ReplyPhasePresentation.unexecutedPhases == [.intent, .preview, .confirmation], "unexecuted phase set")
    try require(ReplyPhasePresentation.title(.preview) == "预览 · 尚未执行", "preview title")
    try require(ReplyTiming.streamMilliseconds == 42, "stream throttle")
    try require(ReplyTiming.readingSeconds(for: "  \n\t") == 4.5, "minimum reading time")
    try require(abs(ReplyTiming.readingSeconds(for: String(repeating: "界", count: 100)) - 7.9) < 0.0001, "reading-time calculation")
    try require(ReplyTiming.readingSeconds(for: String(repeating: "界", count: 2000)) == 22, "maximum reading time")
    try require(ReplyTiming.readingSeconds(for: "甲 乙\n丙") == ReplyTiming.readingSeconds(for: "甲乙丙"), "whitespace must not add reading time")

    let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let compact = ReplyPlacement.frame(visibleFrame: area, pointer: CGPoint(x: 100, y: 400), expanded: false)
    try require(compact == CGRect(x: 1042, y: 646, width: 380, height: 236), "top-right compact placement")
    let expanded = ReplyPlacement.frame(visibleFrame: area, pointer: CGPoint(x: 1400, y: 400), expanded: true)
    try require(expanded == CGRect(x: 18, y: 422, width: 380, height: 460), "top-left expanded placement")
    let short = ReplyPlacement.frame(visibleFrame: area, pointer: CGPoint(x: 1400, y: 400), expanded: false, compactShort: true)
    try require(short.height > 0 && short.height < compact.height && short.width == compact.width, "short-message compact height")
    try require(area.contains(short), "short panel must fit its screen")
    let negative = CGRect(x: -800, y: -100, width: 1200, height: 700)
    let left = ReplyPlacement.frame(visibleFrame: negative, pointer: CGPoint(x: -700, y: 0), expanded: false)
    try require(left == CGRect(x: 2, y: 346, width: 380, height: 236), "negative-origin right-corner placement")
    let second = CGRect(x: 1920, y: -240, width: 1440, height: 900)
    let other = ReplyPlacement.frame(visibleFrame: second, pointer: CGPoint(x: 2000, y: 0), expanded: true)
    try require(second.contains(other) && other.origin.x > 1920 && other.height == 460, "secondary-screen containment")
    let tiny = ReplyPlacement.frame(visibleFrame: CGRect(x: 4, y: 8, width: 20, height: 30), pointer: .zero, expanded: true, compactShort: true)
    try require(tiny.width > 0 && tiny.height > 0 && tiny.origin.x.isFinite && tiny.origin.y.isFinite, "tiny-screen finite placement")

    let clear = ReplyPlacement.avoidedFrame(
      visibleFrame: area, currentFrame: compact, pointer: CGPoint(x: 100, y: 400), expanded: false)
    try require(clear == compact, "clear operation point must not move the panel")
    let negativeBlocked = ReplyPlacement.frame(
      visibleFrame: negative, pointer: CGPoint(x: -700, y: 0), expanded: false)
    let negativeAvoided = ReplyPlacement.avoidedFrame(
      visibleFrame: negative, currentFrame: negativeBlocked,
      pointer: CGPoint(x: negativeBlocked.midX, y: negativeBlocked.midY), expanded: false)
    try require(negativeAvoided?.origin.x == -782, "negative-origin collision must switch to the other corner")
    let crampedArea = CGRect(x: 4, y: 8, width: 80, height: 90)
    let cramped = ReplyPlacement.frame(visibleFrame: crampedArea, pointer: .zero, expanded: false)
    let noFit = ReplyPlacement.avoidedFrame(
      visibleFrame: crampedArea, currentFrame: cramped, pointer: CGPoint(x: crampedArea.midX, y: crampedArea.midY), expanded: false)
    try require(noFit == nil, "unavoidable collision must hide the panel")
    let crossScreen = ReplyPlacement.avoidedFrame(
      visibleFrame: area, currentFrame: compact, pointer: CGPoint(x: 2000, y: 0), expanded: false)
    try require(crossScreen == compact, "another screen must not cause drift")
  }

  private static let scenarios = [
    Scenario(name: "01-thinking", phase: .thinking, text: "", compactShort: true),
    Scenario(name: "02-streaming", phase: .streaming, text: "按 ⇧⌘4，指针会变成十字线。接着拖出", followsTail: false, compactShort: true),
    Scenario(name: "03-answer-compact", phase: .answer, text: answer, compactShort: true),
    Scenario(name: "04-answer-dark-expanded", phase: .answer, text: "按 ⇧⌘4，然后拖出要保留的范围。\n\n松开即可截图，按 Esc 可取消。如果选区位置不合适，可以在松开前继续调整。\n\n按住空格键可移动整个选区；按住 ⌃⇧⌘4 则把截图放进剪贴板，方便直接粘贴到备忘录或信息中。", expanded: true, dark: true),
    Scenario(name: "05-preview", phase: .preview, text: "操作目标：关闭 Chrome 的全部窗口。\n仅预览，尚未关闭任何窗口。", compactShort: true),
    Scenario(name: "06-confirmation", phase: .confirmation, text: "即将关闭 Chrome 的全部窗口。\n请检查目标；确认前不会执行。", compactShort: true)
  ]

  private static func view(_ model: ReplyPanelModel, probe: ReplyPanelActionProbe) -> ReplyPanelView {
    ReplyPanelView(model: model, onClose: {}, onToggleExpanded: {}, onFollowTail: {}, onHover: { _ in }, onStop: { probe.stopCalls += 1 })
  }

  private static func renderAll(to output: URL) throws {
    let probe = ReplyPanelActionProbe()
    for item in scenarios {
      let model = ReplyPanelModel(text: item.text, phase: item.phase, isExpanded: item.expanded, followsTail: item.followsTail)
      let frame = ReplyPlacement.frame(visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), pointer: CGPoint(x: 1400, y: 300), expanded: item.expanded, compactShort: item.compactShort)
      let hosting = NSHostingView(rootView: view(model, probe: probe))
      hosting.wantsLayer = true
      hosting.layer?.contentsScale = scale
      let window = NSWindow(contentRect: CGRect(origin: .zero, size: frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.isOpaque = false
      window.backgroundColor = .clear
      window.hasShadow = false
      window.contentView = hosting
      window.setContentSize(frame.size)
      hosting.frame = CGRect(origin: .zero, size: frame.size)
      let appearance = NSAppearance(named: item.dark ? .darkAqua : .aqua)
      window.appearance = appearance
      hosting.appearance = appearance
      try requireHidden(window, item.name)
      settle(hosting)
      let first = try capture(hosting, size: frame.size)
      try write(first, to: output.appendingPathComponent(item.name + ".png"))

      if item.phase == .streaming {
        model.text = answer
        settle(hosting)
        let second = try capture(hosting, size: frame.size)
        try require(second != first, "real streaming text update must change rendered pixels")
        try write(second, to: output.appendingPathComponent("02-streaming-updated.png"))
      }
      try requireHidden(window, item.name + " after rendering")
      print("SYNTHETIC OFFLINE \(item.name): \(Int(frame.width))x\(Int(frame.height)) pt @2x")
    }
    try require(probe.stopCalls == 0, "stop action fired without interaction")
  }

  private static func settle(_ hosting: NSHostingView<ReplyPanelView>) {
    for _ in 0..<8 {
      hosting.needsLayout = true
      hosting.layoutSubtreeIfNeeded()
      hosting.displayIfNeeded()
      hosting.layer?.layoutIfNeeded()
      CATransaction.flush()
      _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.015))
    }
  }

  private static func requireHidden(_ window: NSWindow, _ context: String) throws {
    try require(!window.isVisible && !window.isKeyWindow && !window.isMainWindow, "\(context): window became visible")
    try require(!NSApplication.shared.isActive && NSApplication.shared.activationPolicy() == .prohibited, "\(context): application became active")
  }

  private static func capture(_ hosting: NSHostingView<ReplyPanelView>, size: NSSize) throws -> Data {
    let cached = try bitmap(size)
    cached.size = size
    hosting.cacheDisplay(in: CGRect(origin: .zero, size: size), to: cached)
    var best = cached
    if !nonblank(cached) {
      let layered = try bitmap(size)
      layered.size = size
      if let context = NSGraphicsContext(bitmapImageRep: layered) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        hosting.layer?.render(in: context.cgContext)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
      }
      if colorCount(layered) > colorCount(cached) { best = layered }
    }
    try require(nonblank(best), "offscreen rendering is blank or lacks contrast")
    try require(best.pixelsWide == Int(size.width * scale) && best.pixelsHigh == Int(size.height * scale), "PNG dimensions must be 2x the real component size")
    guard let png = best.representation(using: .png, properties: [:]) else { throw Failure(description: "PNG encoding failed") }
    return png
  }

  private static func bitmap(_ size: NSSize) throws -> NSBitmapImageRep {
    guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { throw Failure(description: "cannot allocate offscreen bitmap") }
    return image
  }

  private static func colorCount(_ image: NSBitmapImageRep) -> Int {
    var colors = Set<UInt32>()
    for row in 0..<64 {
      for column in 0..<64 {
        let x = min(image.pixelsWide - 1, (column * 2 + 1) * image.pixelsWide / 128)
        let y = min(image.pixelsHigh - 1, (row * 2 + 1) * image.pixelsHigh / 128)
        guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.01 else { continue }
        let r = UInt32(max(0, min(1, color.redComponent)) * 255)
        let g = UInt32(max(0, min(1, color.greenComponent)) * 255)
        let b = UInt32(max(0, min(1, color.blueComponent)) * 255)
        colors.insert((r << 16) | (g << 8) | b)
      }
    }
    return colors.count
  }

  private static func nonblank(_ image: NSBitmapImageRep) -> Bool { colorCount(image) > 16 }
  private static func write(_ data: Data, to url: URL) throws { try data.write(to: url, options: .atomic) }
}
