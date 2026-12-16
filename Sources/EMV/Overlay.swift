import AppKit
import VoiceCore

extension CGPoint {
  // AX and Quartz use top-left global coordinates. AppKit uses bottom-left.
  var flipped: CGPoint { CGPoint(x: x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - y) }
  func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

final class FloatingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  init(size: CGSize) {
    super.init(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    level = .statusBar
    ignoresMouseEvents = true
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isReleasedWhenClosed = false
    sharingType = .none
  }
}
private let mint = NSColor(srgbRed: 0.33, green: 0.97, blue: 0.81, alpha: 1)
private let ink = NSColor(srgbRed: 0.045, green: 0.083, blue: 0.10, alpha: 1)
private final class CursorView: NSView {
  var click: Bool = false
  var progress: Double = 0
  var draft: Bool = false
  var didDraw: (() -> Void)?
  override func draw(_ dirtyRect: NSRect) {
    let color = draft ? NSColor.systemYellow : mint
    let r = 13 + min(1, progress * 2) * (click ? 16 : 3)
    let circle = NSBezierPath(ovalIn: CGRect(x: 48 - r, y: 48 - r, width: 2 * r, height: 2 * r))
    color.withAlphaComponent(0.16).setFill()
    circle.fill()
    color.withAlphaComponent(0.9).setStroke()
    circle.lineWidth = click ? 2.8 : 1.5
    circle.stroke()
    let p = NSBezierPath()
    p.move(to: .init(x: 48, y: 48))
    for pt in [
      CGPoint(x: 54, y: 19), CGPoint(x: 60, y: 27), CGPoint(x: 67, y: 17), CGPoint(x: 73, y: 21),
      CGPoint(x: 65, y: 31), CGPoint(x: 76, y: 34),
    ] { p.line(to: pt) }
    p.close()
    p.lineJoinStyle = .round
    ink.setStroke()
    p.lineWidth = 4
    p.stroke()
    color.setFill()
    p.fill()
    didDraw?()
    didDraw = nil
  }
}
private final class BadgeView: NSView {
  var badges: [(CGPoint, String)] = []
  override func draw(_ dirtyRect: NSRect) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: ink,
    ]
    for (point, s) in badges {
      let size = s.size(withAttributes: attrs)
      let rect = CGRect(x: point.x, y: point.y, width: size.width + 12, height: 20)
      let pill = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
      ink.setStroke()
      pill.lineWidth = 3
      pill.stroke()
      mint.setFill()
      pill.fill()
      s.draw(at: CGPoint(x: point.x + 6, y: point.y + 2), withAttributes: attrs)
    }
  }
}

@MainActor final class Overlay {
  private let cursor = FloatingPanel(size: CGSize(width: 96, height: 96))
  private let pointer = CursorView(frame: CGRect(x: 0, y: 0, width: 96, height: 96))
  private var labels: [FloatingPanel] = []
  private var previous: FloatingPanel?
  private var trailExpiry: Task<Void, Never>?
  /// A rapid second dispatch can overtake the cursor's first animation.
  /// Mark the first destination without holding the executor for animation.
  func trail(at point: CGPoint) {
    trailExpiry?.cancel()
    previous?.orderOut(nil)
    let panel = FloatingPanel(size: CGSize(width: 60, height: 36))
    let view = BadgeView(frame: CGRect(x: 0, y: 0, width: 60, height: 36))
    view.badges = [(CGPoint(x: 20, y: 8), "1")]
    panel.contentView = view
    let p = point.flipped
    panel.setFrameOrigin(CGPoint(x: p.x - 30, y: p.y - 18))
    panel.orderFrontRegardless()
    previous = panel
    trailExpiry = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(900))
      if !Task.isCancelled {
        self?.previous?.orderOut(nil)
        self?.previous = nil
      }
    }
  }
  private let caption = FloatingPanel(size: CGSize(width: 396, height: 54))
  private let line = NSTextField(labelWithString: "")
  private let mark = NSTextField(labelWithString: "")
  private var flight: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var labelExpiry: Task<Void, Never>?
  private var last: CGPoint?
  init() {
    cursor.contentView = pointer
    let plate = NSView(frame: CGRect(x: 0, y: 0, width: 396, height: 54))
    plate.wantsLayer = true
    plate.layer?.cornerRadius = 19
    plate.layer?.backgroundColor = ink.withAlphaComponent(0.96).cgColor
    plate.layer?.borderColor = NSColor.white.withAlphaComponent(0.21).cgColor
    plate.layer?.borderWidth = 1
    mark.frame = CGRect(x: 18, y: 17, width: 62, height: 20)
    mark.font = .systemFont(ofSize: 13, weight: .bold)
    mark.textColor = mint
    line.frame = CGRect(x: 82, y: 16, width: 298, height: 22)
    line.font = .systemFont(ofSize: 14, weight: .medium)
    line.textColor = .white
    line.lineBreakMode = .byTruncatingMiddle
    plate.addSubview(mark)
    plate.addSubview(line)
    caption.contentView = plate
  }
  func say(_ status: String, _ text: String, hold: Bool = false) {
    expiry?.cancel()
    mark.stringValue = status
    line.stringValue = text
    let p = NSEvent.mouseLocation
    if let f = (NSScreen.screens.first(where: { $0.frame.contains(p) }) ?? NSScreen.main)?
      .visibleFrame
    {
      caption.setFrameOrigin(CGPoint(x: f.midX - 198, y: f.minY + 30))
    }
    caption.orderFrontRegardless()
    if !hold {
      expiry = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(1850))
        if !Task.isCancelled { self?.caption.orderOut(nil) }
      }
    }
  }
  func move(
    to destination: CGPoint, click: Bool = false, draft: Bool = false, didDraw: (() -> Void)? = nil
  ) {
    flight?.cancel()
    let end = destination.flipped
    let start = cursor.isVisible ? (last ?? NSEvent.mouseLocation) : NSEvent.mouseLocation
    let distance = start.distance(to: end)
    let duration =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      ? 0 : min(145, max(55, distance / 9))
    let t0 = Latency.now()
    pointer.draft = draft
    pointer.click = click
    pointer.didDraw = didDraw
    func show(_ progress: CGFloat) {
      let u = 1 - pow(1 - progress, 3)
      let p = CGPoint(
        x: start.x + (end.x - start.x) * u,
        y: start.y + (end.y - start.y) * u + min(distance * 0.11, 50) * sin(.pi * u))
      cursor.setFrameOrigin(CGPoint(x: p.x - 48, y: p.y - 48))
      pointer.progress = progress
      pointer.needsDisplay = true
      last = p
    }
    show(duration == 0 ? 1 : 0.025)
    if !cursor.isVisible { cursor.orderFrontRegardless() }
    flight = Task { [weak self] in
      if duration > 0 {
        while !Task.isCancelled {
          let progress = min(1, (Latency.now() - t0) / duration)
          show(progress)
          if progress >= 1 { break }
          try? await Task.sleep(for: .milliseconds(8))
        }
      }
      try? await Task.sleep(for: .milliseconds(draft ? 700 : 1050))
      if !Task.isCancelled { self?.cursor.orderOut(nil) }
    }
  }
  func number(_ targets: [Target]) {
    clearLabels()
    for screen in NSScreen.screens {
      let panel = FloatingPanel(size: screen.frame.size)
      let view = BadgeView(frame: CGRect(origin: .zero, size: screen.frame.size))
      for t in targets where screen.frame.contains(t.center.flipped) {
        let p = t.center.flipped
        var loc = CGPoint(
          x: min(max(0, p.x - screen.frame.minX - 12), screen.frame.width - 40),
          y: min(max(0, p.y - screen.frame.minY - 8), screen.frame.height - 21))
        while view.badges.contains(where: { abs(loc.x - $0.0.x) < 30 && abs(loc.y - $0.0.y) < 17 })
          && loc.y > 20
        { loc.y -= 21 }
        view.badges.append((loc, String(t.id)))
      }
      guard !view.badges.isEmpty else { continue }
      panel.contentView = view
      panel.setFrameOrigin(screen.frame.origin)
      panel.orderFrontRegardless()
      labels.append(panel)
    }
    labelExpiry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      if !Task.isCancelled { self?.clearLabels() }
    }
  }
  func clearLabels() {
    labelExpiry?.cancel()
    labels.forEach { $0.orderOut(nil) }
    labels.removeAll()
  }
  func clearDraft() {
    if pointer.draft {
      flight?.cancel()
      cursor.orderOut(nil)
    }
  }
  func clear() {
    trailExpiry?.cancel()
    previous?.orderOut(nil)
    previous = nil
    flight?.cancel()
    expiry?.cancel()
    cursor.orderOut(nil)
    caption.orderOut(nil)
    clearLabels()
  }
}
