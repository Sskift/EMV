import AppKit
import QuartzCore
import VoiceCore

extension CGPoint {
  // AX and Quartz use top-left global coordinates. AppKit uses bottom-left.
  // Cocoa's global origin is on the primary screen, including multi-display setups.
  var flipped: CGPoint {
    let primaryHeight = NSScreen.screens.first?.frame.maxY ?? CGDisplayBounds(CGMainDisplayID()).maxY
    return CGPoint(x: x, y: primaryHeight - y)
  }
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

private let mint = NSColor(srgbRed: 0.35, green: 0.84, blue: 0.70, alpha: 1)
private let ink = NSColor(srgbRed: 0.035, green: 0.070, blue: 0.065, alpha: 1)

private final class CursorView: NSView {
  var click = false
  var progress: Double = 0
  var clickProgress: Double = 1
  var draft = false
  var heading = naturalPointerAngle
  var drawCallbacks: [() -> Void] = []

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let color = draft ? NSColor.systemYellow : mint
    let travel = CGFloat(min(1, max(0, progress)))
    let pulse = CGFloat(min(1, max(0, clickProgress)))
    let energy = sin(travel * .pi)

    context.saveGState()
    let radius = 12 + energy * 2
    let halo = NSBezierPath(ovalIn: CGRect(x: 48 - radius, y: 48 - radius,
                                           width: radius * 2, height: radius * 2))
    color.withAlphaComponent(0.09 + energy * 0.08).setFill()
    halo.fill()
    color.withAlphaComponent(draft ? 0.82 : 0.60).setStroke()
    halo.lineWidth = draft ? 1.25 : 1
    if draft { halo.setLineDash([3, 3], count: 2, phase: 0) }
    halo.stroke()

    if click {
      let expansion = 1 - pow(1 - pulse, 3)
      let ringRadius = 16 + expansion * 12
      let ring = NSBezierPath(ovalIn: CGRect(x: 48 - ringRadius, y: 48 - ringRadius,
                                             width: ringRadius * 2, height: ringRadius * 2))
      color.withAlphaComponent(0.52 * (1 - pulse)).setStroke()
      ring.lineWidth = 1.4
      ring.stroke()
      if pulse < 0.5 {
        let impact = NSBezierPath(ovalIn: CGRect(x: 43, y: 43, width: 10, height: 10))
        color.withAlphaComponent(0.18 * (1 - pulse * 2)).setFill()
        impact.fill()
      }
    }
    context.restoreGState()

    // The arrow has a light outer keyline and a dark inner keyline, so the tip
    // stays legible over both bright documents and dark full-screen applications.
    context.saveGState()
    context.translateBy(x: 48, y: 48)
    context.rotate(by: heading - naturalPointerAngle)
    if click, pulse < 1 {
      let scale = 1 + 0.045 * sin(pulse * .pi)
      context.scaleBy(x: scale, y: scale)
    }
    let arrow = NSBezierPath()
    arrow.move(to: .zero)
    for point in [
      CGPoint(x: 4, y: -24), CGPoint(x: 11, y: -15), CGPoint(x: 18, y: -25),
      CGPoint(x: 23, y: -21), CGPoint(x: 15, y: -11), CGPoint(x: 26, y: -8),
    ] {
      arrow.line(to: point)
    }
    arrow.close()
    arrow.lineJoinStyle = .round
    arrow.lineCapStyle = .round

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.shadowBlurRadius = 4
    shadow.shadowOffset = CGSize(width: 0, height: -1.5)
    shadow.set()
    NSColor.white.withAlphaComponent(0.94).setStroke()
    arrow.lineWidth = 5.5
    arrow.stroke()
    context.setShadow(offset: .zero, blur: 0, color: nil)
    ink.setStroke()
    arrow.lineWidth = 3.2
    arrow.stroke()
    color.setFill()
    arrow.fill()
    context.restoreGState()

    // This is deliberately tied to AppKit's real draw pass, never to a timer or
    // to the end of the decorative flight. Remove before invoking to make each
    // callback strictly one-shot even if a callback causes another draw request.
    let callbacks = drawCallbacks
    drawCallbacks.removeAll()
    callbacks.forEach { $0() }
  }
}

private final class BadgeView: NSView {
  var badges: [(CGPoint, String)] = []
  override func draw(_ dirtyRect: NSRect) {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
      .foregroundColor: ink,
    ]
    for (point, string) in badges {
      let size = string.size(withAttributes: attributes)
      let rect = CGRect(x: point.x, y: point.y, width: size.width + 14, height: 22)
      let pill = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
      NSColor.white.withAlphaComponent(0.85).setStroke()
      pill.lineWidth = 3
      pill.stroke()
      mint.setFill()
      pill.fill()
      ink.withAlphaComponent(0.25).setStroke()
      pill.lineWidth = 0.7
      pill.stroke()
      string.draw(at: CGPoint(x: point.x + 7, y: point.y + 3), withAttributes: attributes)
    }
  }
}

private final class TrailView: NSView {
  var markerOnRight = false
  override func draw(_ dirtyRect: NSRect) {
    let x: CGFloat = markerOnRight ? 78 : 22
    let ring = NSBezierPath(ovalIn: CGRect(x: x - 8, y: 14, width: 16, height: 16))
    mint.withAlphaComponent(0.12).setFill()
    ring.fill()
    mint.withAlphaComponent(0.75).setStroke()
    ring.lineWidth = 1.4
    ring.stroke()
    let center = NSBezierPath(ovalIn: CGRect(x: x - 2, y: 20, width: 4, height: 4))
    mint.setFill()
    center.fill()

    let rect = CGRect(x: markerOnRight ? 5 : 34, y: 12, width: 58, height: 20)
    let pill = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
    ink.withAlphaComponent(0.82).setFill()
    pill.fill()
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 10, weight: .medium),
      .foregroundColor: NSColor.white.withAlphaComponent(0.9),
    ]
    "上一步".draw(at: CGPoint(x: rect.minX + 12, y: 15), withAttributes: attributes)
  }
}

@MainActor final class Overlay {
  private let cursor = FloatingPanel(size: CGSize(width: 96, height: 96))
  private let pointer = CursorView(frame: CGRect(x: 0, y: 0, width: 96, height: 96))
  private var displayLink: CADisplayLink?
  private var activeFlight: PointerFlight?
  private var clickBegan: Double?
  private var reduceMotion = false
  private var lastTick = 0.0
  private var generation = 0
  private var draftHandoff: (
    position: CGPoint, heading: CGFloat, flight: PointerFlight?, time: Double
  )?
  private var labels: [FloatingPanel] = []
  private var previous: FloatingPanel?
  private var trailExpiry: Task<Void, Never>?

  /// A rapid second dispatch can overtake the cursor's first animation. Mark
  /// the first destination without holding the executor for visual animation.
  func trail(at point: CGPoint) {
    trailExpiry?.cancel()
    previous?.orderOut(nil)
    let panel = FloatingPanel(size: CGSize(width: 100, height: 44))
    let view = TrailView(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
    let p = point.flipped
    let screen = NSScreen.screens.first(where: { $0.frame.contains(p) })
    view.markerOnRight = p.x + 92 > (screen?.frame.maxX ?? p.x + 93)
    panel.contentView = view
    let markerX: CGFloat = view.markerOnRight ? 78 : 22
    panel.setFrameOrigin(CGPoint(x: p.x - markerX, y: p.y - 22))
    panel.orderFrontRegardless()
    previous = panel
    trailExpiry = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(900))
      guard !Task.isCancelled else { return }
      self?.previous?.orderOut(nil)
      self?.previous = nil
    }
  }

  private let caption = FloatingPanel(size: CGSize(width: 480, height: 58))
  private let line = NSTextField(labelWithString: "")
  private let mark = NSTextField(labelWithString: "")
  private let statusDot = NSView(frame: CGRect(x: 18, y: 25, width: 7, height: 7))
  private var flight: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var labelExpiry: Task<Void, Never>?
  private var last: CGPoint?

  init() {
    cursor.contentView = pointer

    let plate = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: 480, height: 58))
    plate.material = .hudWindow
    plate.blendingMode = .withinWindow
    plate.state = .active
    plate.wantsLayer = true
    plate.layer?.cornerRadius = 16
    plate.layer?.masksToBounds = true
    plate.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
    plate.layer?.borderWidth = 0.7

    statusDot.wantsLayer = true
    statusDot.layer?.cornerRadius = 3.5
    statusDot.layer?.backgroundColor = mint.cgColor
    plate.addSubview(statusDot)

    mark.frame = CGRect(x: 34, y: 18, width: 72, height: 22)
    mark.font = .systemFont(ofSize: 11, weight: .semibold)
    mark.textColor = mint
    mark.lineBreakMode = .byTruncatingTail
    plate.addSubview(mark)

    line.frame = CGRect(x: 112, y: 17, width: 350, height: 24)
    line.font = .systemFont(ofSize: 13, weight: .medium)
    line.textColor = .labelColor
    line.lineBreakMode = .byTruncatingMiddle
    plate.addSubview(line)

    caption.contentView = plate
    caption.hasShadow = true
  }

  func say(_ status: String, _ text: String, hold: Bool = false) {
    expiry?.cancel()
    mark.stringValue = status
    line.stringValue = text
    let color: NSColor
    switch status {
    case "未执行": color = .systemOrange
    case "推理": color = .systemPurple
    case "预览": color = .systemYellow
    default: color = mint
    }
    mark.textColor = color
    statusDot.layer?.backgroundColor = color.cgColor
    let mouse = NSEvent.mouseLocation
    if let frame = (NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main)?
      .visibleFrame
    {
      caption.setFrameOrigin(CGPoint(x: frame.midX - 240, y: frame.minY + 28))
    }
    caption.orderFrontRegardless()
    if !hold {
      expiry = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(1850))
        guard !Task.isCancelled else { return }
        self?.caption.orderOut(nil)
      }
    }
  }

  func move(
    to destination: CGPoint, click: Bool = false, draft: Bool = false, didDraw: (() -> Void)? = nil
  ) {
    let now = CACurrentMediaTime() * 1000
    let end = destination.flipped
    let wasVisible = cursor.isVisible
    // Control clears a draft immediately before confirming a local action. Keep
    // only its value-state handoff for 180 ms; the draft panel itself is already
    // hidden and there is no extra timer or desktop dependency.
    let handoff = draftHandoff.flatMap { candidate in
      now - candidate.time <= 180 ? candidate : nil
    }
    let previous = wasVisible ? activeFlight : handoff?.flight
    let previousTime = wasVisible ? now : (handoff?.time ?? now)
    let oldSample = previous?.sample(at: previousTime)
    let start = wasVisible
      ? (oldSample?.position ?? last ?? NSEvent.mouseLocation)
      : (handoff?.position ?? NSEvent.mouseLocation)
    draftHandoff = nil
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let continuing = !reduced && wasVisible && activeFlight?.end == end
      && now < (activeFlight?.ends ?? now)

    flight?.cancel()
    generation += 1
    let token = generation
    if !continuing {
      pauseDisplayLink()
      activeFlight = PointerMotion.makeFlight(
        start: start, end: end, began: now, reduceMotion: reduced,
        previous: previous, previousTime: previousTime)
      lastTick = now
      if !wasVisible { pointer.heading = handoff?.heading ?? naturalPointerAngle }
    }
    guard let activeFlight else { return }
    reduceMotion = reduced

    // A repeated draft for the same destination must not restart its easing.
    // Confirmation changes semantics in place and starts its click pulse either
    // at arrival, or immediately if that arrival has already happened.
    let wasConfirmedClick = pointer.click && !pointer.draft
    if click {
      clickBegan = continuing && wasConfirmedClick ? clickBegan : max(now, activeFlight.ends)
    } else {
      clickBegan = nil
    }
    pointer.draft = draft
    pointer.click = click
    // Only the newest request owns the next real draw. In particular, a stale
    // draft must never report the confirmed pointer's first draw.
    pointer.drawCallbacks.removeAll()
    if let didDraw { pointer.drawCallbacks.append(didDraw) }

    show(at: now)
    if !cursor.isVisible { cursor.orderFrontRegardless() }
    // orderFront can be the first time this panel has a valid content layout.
    // Keep the real AppKit draw request live; never invoke didDraw from a timer.
    pointer.needsDisplay = true
    let animationEnd = PointerMotion.animationEnd(
      flight: activeFlight, clickBegan: clickBegan, reduceMotion: reduced)
    if animationEnd > now { startDisplayLink() }

    let motionEnd = activeFlight.ends
    let hold = draft ? 700.0 : 1050.0
    // CADisplayLink is allowed not to fire for a hidden or detached view. These
    // main-actor sleeps are only visual watchdog/lifetime work; they guarantee
    // the final pose and cleanup without blocking or delaying desktop dispatch.
    flight = Task { [weak self] in
      let motionDelay = max(0, motionEnd - now)
      if motionDelay > 0 {
        try? await Task.sleep(for: .milliseconds(Int(ceil(motionDelay))))
      }
      guard let self, !Task.isCancelled, self.generation == token else { return }
      self.show(at: motionEnd)
      let animationDelay = max(0, animationEnd - motionEnd)
      if animationDelay > 0 {
        try? await Task.sleep(for: .milliseconds(Int(ceil(animationDelay))))
      }
      guard !Task.isCancelled, self.generation == token else { return }
      self.show(at: animationEnd)
      self.pauseDisplayLink()
      try? await Task.sleep(for: .milliseconds(Int(hold)))
      guard !Task.isCancelled, self.generation == token else { return }
      self.stopDisplayLink()
      self.cursor.orderOut(nil)
      self.last = nil
      self.flight = nil
    }
  }

  private func startDisplayLink() {
    guard displayLink == nil else { return }
    let link = pointer.displayLink(target: self, selector: #selector(displayTick(_:)))
    // Ask for the smoothest available cadence only while something is moving.
    // 60 Hz displays simply deliver their native maximum; sampling uses time.
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  @objc private func displayTick(_ link: CADisplayLink) {
    guard let activeFlight else {
      pauseDisplayLink()
      return
    }
    let now = CACurrentMediaTime() * 1000
    show(at: now)
    let end = PointerMotion.animationEnd(
      flight: activeFlight, clickBegan: clickBegan, reduceMotion: reduceMotion)
    if now >= end { pauseDisplayLink() }
  }

  private func show(at time: Double) {
    guard let flight = activeFlight else { return }
    let frame = PointerMotion.frame(
      flight: flight, at: time, previousHeading: pointer.heading, previousTime: lastTick,
      clickBegan: clickBegan, reduceMotion: reduceMotion)
    pointer.heading = frame.heading
    pointer.progress = frame.progress
    pointer.clickProgress = frame.clickProgress
    cursor.setFrameOrigin(CGPoint(x: frame.position.x - 48, y: frame.position.y - 48))
    pointer.needsDisplay = true
    last = frame.position
    lastTick = time
  }

  private func pauseDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
  }

  private func stopDisplayLink() {
    pauseDisplayLink()
    activeFlight = nil
    clickBegan = nil
    lastTick = 0
  }

  func number(_ targets: [Target]) {
    clearLabels()
    for screen in NSScreen.screens {
      let panel = FloatingPanel(size: screen.frame.size)
      let view = BadgeView(frame: CGRect(origin: .zero, size: screen.frame.size))
      for target in targets where screen.frame.contains(target.center.flipped) {
        let point = target.center.flipped
        var location = CGPoint(
          x: min(max(0, point.x - screen.frame.minX - 12), screen.frame.width - 48),
          y: min(max(0, point.y - screen.frame.minY - 9), screen.frame.height - 23))
        while view.badges.contains(where: {
          abs(location.x - $0.0.x) < 31 && abs(location.y - $0.0.y) < 20
        }) && location.y > 23 {
          location.y -= 23
        }
        view.badges.append((location, String(target.id)))
      }
      guard !view.badges.isEmpty else { continue }
      panel.contentView = view
      panel.setFrameOrigin(screen.frame.origin)
      panel.orderFrontRegardless()
      labels.append(panel)
    }
    labelExpiry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(10))
      guard !Task.isCancelled else { return }
      self?.clearLabels()
    }
  }

  func clearLabels() {
    labelExpiry?.cancel()
    labelExpiry = nil
    labels.forEach { $0.orderOut(nil) }
    labels.removeAll()
  }

  func clearDraft() {
    if pointer.draft {
      let now = CACurrentMediaTime() * 1000
      if let position = activeFlight?.sample(at: now).position ?? last {
        draftHandoff = (position, pointer.heading, activeFlight, now)
      }
      generation += 1
      flight?.cancel()
      flight = nil
      stopDisplayLink()
      pointer.drawCallbacks.removeAll()
      cursor.orderOut(nil)
      last = nil
    } else {
      draftHandoff = nil
    }
  }

  func clear() {
    trailExpiry?.cancel()
    previous?.orderOut(nil)
    previous = nil
    flight?.cancel()
    flight = nil
    expiry?.cancel()
    generation += 1
    draftHandoff = nil
    stopDisplayLink()
    pointer.drawCallbacks.removeAll()
    cursor.orderOut(nil)
    caption.orderOut(nil)
    last = nil
    clearLabels()
  }
}
