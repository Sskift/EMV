import AppKit
import SwiftUI

// MARK: - Pure presentation and policy

internal enum ReplyPhasePresentation {
  static func title(_ phase: ReplyPhase) -> String {
    switch phase {
    case .idle: return ""
    case .thinking: return "正在理解"
    case .streaming: return "正在回答"
    case .answer: return "回答"
    case .intent: return "计划 · 尚未执行"
    case .preview: return "预览 · 尚未执行"
    case .action: return "执行状态"
    case .confirmation: return "等待确认"
    case .error: return "未能完成"
    case .stopped: return "已停止"
    }
  }

  static func symbol(_ phase: ReplyPhase) -> String {
    switch phase {
    case .idle: return "waveform"
    case .thinking: return "ellipsis"
    case .streaming, .answer: return "text.bubble"
    case .intent: return "list.bullet"
    case .preview: return "eye"
    case .action: return "cursorarrow.rays"
    case .confirmation: return "hand.raised"
    case .error: return "exclamationmark.triangle"
    case .stopped: return "stop.circle"
    }
  }

  static func emptyMessage(_ phase: ReplyPhase) -> String {
    switch phase {
    case .thinking: return "正在理解，尚无文字内容"
    case .streaming: return "回答尚未开始"
    case .confirmation: return "等待确认，尚无说明"
    default: return "当前阶段没有文字内容"
    }
  }

  static var unexecutedPhases: Set<ReplyPhase> { [.intent, .preview, .confirmation] }
}

internal enum ReplyRules {
  static func shouldShow(phase: ReplyPhase, manuallyClosed: Bool) -> Bool {
    phase != .idle && !manuallyClosed
  }

  static func canExpire(phase: ReplyPhase, expanded: Bool, hovered: Bool) -> Bool {
    guard !expanded, !hovered else { return false }
    switch phase {
    case .idle, .thinking, .streaming, .confirmation: return false
    case .answer, .intent, .preview, .action, .error, .stopped: return true
    }
  }
}

internal enum ReplyTiming {
  static let streamMilliseconds: UInt64 = 42

  static func readingSeconds(for text: String) -> TimeInterval {
    let readable = text.unicodeScalars.reduce(into: 0) { count, scalar in
      if !CharacterSet.whitespacesAndNewlines.contains(scalar) { count += 1 }
    }
    return min(22, max(4.5, 3.4 + Double(readable) * 0.045))
  }
}

internal enum ReplyPlacement {
  /// Chooses a top corner away from the initial pointer. The caller keeps this
  /// anchor for the whole request, so later pointer motion never moves the panel.
  static func frame(
    visibleFrame: CGRect, pointer: CGPoint, expanded: Bool, compactShort: Bool = false
  ) -> CGRect {
    let valid = visibleFrame.origin.x.isFinite && visibleFrame.origin.y.isFinite
      && visibleFrame.width.isFinite && visibleFrame.height.isFinite
      && visibleFrame.width > 0 && visibleFrame.height > 0
    let area = valid ? visibleFrame.standardized : CGRect(x: 0, y: 0, width: 800, height: 600)
    let margin = min(18, max(0, min(area.width, area.height) * 0.04))
    let width = min(380, max(1, area.width - margin * 2))
    let preferredHeight: CGFloat = expanded ? 460 : (compactShort ? 168 : 236)
    let height = min(preferredHeight, max(1, area.height - margin * 2))
    let pointerIsLeft = pointer.x.isFinite && pointer.x < area.midX
    let x = pointerIsLeft
      ? area.maxX - margin - width
      : area.minX + margin
    let y = max(area.minY + margin, area.maxY - margin - height)
    return CGRect(x: x, y: y, width: width, height: height).integral
  }

  /// Returns the current frame when clear, the opposite corner when blocked,
  /// or nil when even the opposite corner cannot protect the operation point.
  static func avoidedFrame(
    visibleFrame: CGRect, currentFrame: CGRect, pointer: CGPoint,
    expanded: Bool, compactShort: Bool = false, safety: CGFloat = 24
  ) -> CGRect? {
    guard visibleFrame.contains(pointer) else { return currentFrame }
    guard currentFrame.insetBy(dx: -safety, dy: -safety).contains(pointer) else {
      return currentFrame
    }
    let opposite = frame(
      visibleFrame: visibleFrame, pointer: pointer,
      expanded: expanded, compactShort: compactShort)
    return opposite.insetBy(dx: -safety, dy: -safety).contains(pointer) ? nil : opposite
  }
}

// MARK: - Dynamic appearance

private enum ReplyPalette {
  static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
  }

  static let accent = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.045, green: 0.40, blue: 0.31, alpha: 1),
    NSColor(srgbRed: 0.43, green: 0.84, blue: 0.70, alpha: 1)))
  static let ink = Color(nsColor: .labelColor)
  static let secondary = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.32, green: 0.35, blue: 0.36, alpha: 1),
    NSColor(srgbRed: 0.70, green: 0.73, blue: 0.74, alpha: 1)))
  static let window = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.965, green: 0.972, blue: 0.974, alpha: 0.98),
    NSColor(srgbRed: 0.080, green: 0.089, blue: 0.094, alpha: 0.98)))
  static let sunken = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.925, green: 0.940, blue: 0.943, alpha: 1),
    NSColor(srgbRed: 0.112, green: 0.124, blue: 0.130, alpha: 1)))
  static let line = Color(nsColor: dynamic(
    NSColor.black.withAlphaComponent(0.12), NSColor.white.withAlphaComponent(0.14)))
  static let error = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.65, green: 0.16, blue: 0.18, alpha: 1),
    NSColor(srgbRed: 0.82, green: 0.39, blue: 0.40, alpha: 1)))
  static let warning = Color(nsColor: dynamic(
    NSColor(srgbRed: 0.50, green: 0.30, blue: 0.035, alpha: 1),
    NSColor(srgbRed: 0.88, green: 0.68, blue: 0.31, alpha: 1)))

  static func status(_ phase: ReplyPhase) -> Color {
    switch phase {
    case .error: return error
    case .intent, .preview, .confirmation: return warning
    case .stopped, .idle: return secondary
    default: return accent
    }
  }
}

// MARK: - SwiftUI presentation (kept separate for off-screen rendering)

@MainActor internal final class ReplyPanelModel: ObservableObject {
  @Published var text: String
  @Published var phase: ReplyPhase
  @Published var isExpanded: Bool
  @Published var followsTail: Bool

  internal init(
    text: String = "", phase: ReplyPhase = .idle,
    isExpanded: Bool = false, followsTail: Bool = true
  ) {
    self.text = text
    self.phase = phase
    self.isExpanded = isExpanded
    self.followsTail = followsTail
  }
}

internal struct ReplyContentView: View {
  @ObservedObject var model: ReplyPanelModel
  private let bottom = "reply-bottom"

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 8) {
          if model.text.isEmpty {
            Text(ReplyPhasePresentation.emptyMessage(model.phase))
              .foregroundStyle(ReplyPalette.secondary)
          } else {
            Text(model.text)
              .foregroundStyle(ReplyPalette.ink)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
          Color.clear.frame(height: 1).id(bottom)
        }
        .font(.system(size: 14, weight: .regular))
        .lineSpacing(4)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
      }
      .scrollIndicators(.automatic)
      .background(ReplyPalette.sunken, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .stroke(ReplyPalette.line.opacity(0.72), lineWidth: 0.65))
      .accessibilityLabel("EMV 当前内容")
      .onAppear { follow(proxy) }
      .onChange(of: model.text) { _, _ in
        if model.followsTail { follow(proxy) }
      }
      .onChange(of: model.followsTail) { _, follows in
        if follows { follow(proxy) }
      }
      .onChange(of: model.isExpanded) { _, expanded in
        if expanded { follow(proxy) }
      }
    }
  }

  private func follow(_ proxy: ScrollViewProxy) {
    // Deliberately not animated: streaming updates must remain cheap and calm.
    proxy.scrollTo(bottom, anchor: .bottom)
  }
}

private struct ReplyIconButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(ReplyPalette.secondary)
      .frame(width: 26, height: 26)
      .background(
        ReplyPalette.sunken.opacity(configuration.isPressed ? 1 : 0.01),
        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }
}

internal struct ReplyPanelView: View {
  @ObservedObject var model: ReplyPanelModel
  let onClose: () -> Void
  let onToggleExpanded: () -> Void
  let onFollowTail: () -> Void
  let onHover: (Bool) -> Void
  let onStop: (() -> Void)?

  internal init(
    model: ReplyPanelModel,
    onClose: @escaping () -> Void,
    onToggleExpanded: @escaping () -> Void,
    onFollowTail: @escaping () -> Void,
    onHover: @escaping (Bool) -> Void,
    onStop: (() -> Void)? = nil
  ) {
    self.model = model
    self.onClose = onClose
    self.onToggleExpanded = onToggleExpanded
    self.onFollowTail = onFollowTail
    self.onHover = onHover
    self.onStop = onStop
  }

  private var canStop: Bool {
    [.thinking, .streaming, .intent, .confirmation].contains(model.phase)
  }

  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: 7) {
        ZStack {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(ReplyPalette.accent.opacity(0.13))
          Image(systemName: "waveform")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(ReplyPalette.accent)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
        Text("EMV")
          .font(.system(size: 11.5, weight: .bold, design: .rounded))
          .foregroundStyle(ReplyPalette.ink)
        Label(
          ReplyPhasePresentation.title(model.phase),
          systemImage: ReplyPhasePresentation.symbol(model.phase))
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(ReplyPalette.status(model.phase))
          .lineLimit(1)
        Spacer(minLength: 2)
        if canStop, let onStop {
          Button("停止", role: .destructive, action: onStop)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.system(size: 11, weight: .semibold))
            .tint(ReplyPalette.error)
            .accessibilityLabel("停止当前任务")
            .help("停止当前任务；关闭按钮仅隐藏面板")
        }
        if model.phase == .streaming && !model.followsTail {
          Button(action: onFollowTail) {
            Image(systemName: "arrow.down.to.line")
          }
          .buttonStyle(ReplyIconButtonStyle())
          .accessibilityLabel("回到最新回答")
          .help("回到最新回答并继续跟随")
        }
        Button(action: onToggleExpanded) {
          Image(systemName: model.isExpanded ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(ReplyIconButtonStyle())
        .accessibilityLabel(model.isExpanded ? "收起回答" : "展开回答")
        .help(model.isExpanded ? "收起回答" : "展开阅读；展开时暂停自动跟随")
        Button(action: onClose) {
          Image(systemName: "xmark")
        }
        .buttonStyle(ReplyIconButtonStyle())
        .accessibilityLabel("关闭回答窗")
        .help("仅关闭回答窗，不停止任务")
      }

      ReplyContentView(model: model)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      if ReplyPhasePresentation.unexecutedPhases.contains(model.phase) {
        HStack(spacing: 5) {
          Circle().fill(ReplyPalette.warning).frame(width: 5, height: 5)
          Text(model.phase == .confirmation ? "等待你的确认，尚未执行" : "仅展示当前内容，尚未执行")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(ReplyPalette.secondary)
          Spacer()
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(ReplyPalette.window, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .stroke(ReplyPalette.line, lineWidth: 0.8))
    .tint(ReplyPalette.accent)
    .onHover(perform: onHover)
    .accessibilityElement(children: .contain)
  }
}

// MARK: - Nonactivating window and snapshot coordination

private final class ReplyWindow: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init() {
    super.init(
      contentRect: CGRect(x: 0, y: 0, width: 380, height: 236),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
    ignoresMouseEvents = false
    acceptsMouseMovedEvents = true
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isReleasedWhenClosed = false
    isMovable = false
    isMovableByWindowBackground = false
    animationBehavior = .none
    sharingType = .none
  }
}

@MainActor final class ReplyPanel {
  private let model = ReplyPanelModel()
  private var window: ReplyWindow?
  private lazy var host = NSHostingView(rootView: ReplyPanelView(
    model: model,
    onClose: { [weak self] in self?.closeFromUser() },
    onToggleExpanded: { [weak self] in self?.toggleExpanded() },
    onFollowTail: { [weak self] in self?.followTail() },
    onHover: { [weak self] in self?.hover($0) },
    onStop: { [weak self] in self?.onStop?() }))
  var onStop: (() -> Void)?

  private var latestText = ""
  private var latestPhase: ReplyPhase = .idle
  private var manuallyClosed = false
  private var hovered = false
  private var compactShort = false
  private var generation: UInt = 0
  private var flushTask: Task<Void, Never>?
  private var expiryTask: Task<Void, Never>?
  private var anchorScreen: NSScreen?
  private var anchorPointer = CGPoint.zero
  private var avoidedPointer: CGPoint?
  private var pendingAvoidedDesktopPoint: CGPoint?
  private var avoidanceBlocked = false
  private var screenObserver: NSObjectProtocol?

  init() {
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.screensChanged() }
    }
  }

  deinit {
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
  }

  func prewarmIfIdle() {
    guard window == nil, !manuallyClosed, flushTask == nil, expiryTask == nil,
          latestText.isEmpty, model.text.isEmpty,
          latestPhase == .idle, model.phase == .idle,
          !hovered, !compactShort, anchorScreen == nil, anchorPointer == .zero,
          avoidedPointer == nil, pendingAvoidedDesktopPoint == nil,
          !avoidanceBlocked, !model.isExpanded, model.followsTail else { return }
    _ = prepareWindow()
    host.layoutSubtreeIfNeeded()
  }

  var prewarmSnapshot: (window: NSWindow?, modelText: String, hasTasks: Bool) {
    (window, model.text, flushTask != nil || expiryTask != nil)
  }

  func show(_ text: String, phase: ReplyPhase) {
    latestText = text
    latestPhase = phase

    guard phase != .idle else {
      generation &+= 1
      cancelTasks()
      hovered = false
      model.text = text
      model.phase = .idle
      window?.orderOut(nil)
      window?.alphaValue = 1
      return
    }
    guard ReplyRules.shouldShow(phase: phase, manuallyClosed: manuallyClosed) else { return }

    let phaseChanged = model.phase != phase
    let needsImmediatePresentation = window?.isVisible != true || phaseChanged || phase != .streaming
    if needsImmediatePresentation {
      flushTask?.cancel()
      flushTask = nil
      publish(text, phase: phase)
      return
    }

    // A single pending task always reads the newest complete snapshot. There is
    // no per-token window or hosting-view work, and the final fragment is kept.
    guard flushTask == nil else { return }
    let token = generation
    flushTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: ReplyTiming.streamMilliseconds * 1_000_000)
      guard let self, !Task.isCancelled, self.generation == token,
            !self.manuallyClosed, self.latestPhase == .streaming,
            self.window?.isVisible == true else { return }
      self.flushTask = nil
      self.model.text = self.latestText
    }
  }

  func avoid(_ desktopPoint: CGPoint) {
    // No message means no coordinate conversion, screen lookup, or view creation.
    guard let window, window.isVisible, let anchorScreen else {
      pendingAvoidedDesktopPoint = desktopPoint
      return
    }
    pendingAvoidedDesktopPoint = nil
    let point = desktopPoint.flipped
    let area = anchorScreen.visibleFrame
    guard area.contains(point) else {
      avoidedPointer = nil
      return
    }
    avoidedPointer = point
    guard let target = ReplyPlacement.avoidedFrame(
      visibleFrame: area, currentFrame: window.frame, pointer: point,
      expanded: model.isExpanded, compactShort: compactShort
    ) else {
      avoidanceBlocked = true
      window.orderOut(nil)
      return
    }
    avoidanceBlocked = false
    if target != window.frame { window.setFrame(target, display: true) }
  }

  func dismiss() {
    generation &+= 1
    cancelTasks()
    hovered = false
    window?.orderOut(nil)
    window?.alphaValue = 1
    // Keep the snapshot and placement. A later show may explicitly reopen it;
    // a user's manual close remains authoritative until reset().
  }

  func reset() {
    generation &+= 1
    cancelTasks()
    latestText = ""
    latestPhase = .idle
    manuallyClosed = false
    hovered = false
    compactShort = false
    anchorScreen = nil
    anchorPointer = .zero
    avoidedPointer = nil
    pendingAvoidedDesktopPoint = nil
    avoidanceBlocked = false
    model.text = ""
    model.phase = .idle
    model.isExpanded = false
    model.followsTail = true
    window?.orderOut(nil)
    window?.alphaValue = 1
  }

  private func publish(_ text: String, phase: ReplyPhase) {
    expiryTask?.cancel()
    expiryTask = nil
    // Keep the streaming size fixed from its first snapshot, not per token.
    if phase != .streaming || model.phase != .streaming {
      compactShort = !model.isExpanded && isShort(text)
    }
    model.text = text
    model.phase = phase
    let window = prepareWindow()
    placeIfNeeded()
    guard !avoidanceBlocked else { return }
    window.alphaValue = 1
    if !window.isVisible { window.orderFrontRegardless() }
    scheduleExpiry()
  }

  private func isShort(_ text: String) -> Bool {
    text.split(separator: "\n", omittingEmptySubsequences: false).count <= 2
      && text.count <= 56
  }

  private func prepareWindow() -> ReplyWindow {
    if let window { return window }
    let window = ReplyWindow()
    window.contentView = host
    self.window = window
    return window
  }

  private func closeFromUser() {
    generation &+= 1
    manuallyClosed = true
    hovered = false
    cancelTasks()
    window?.orderOut(nil)
    window?.alphaValue = 1
    // No controller call: closing a reply never means stop, confirm, or execute.
  }

  private func toggleExpanded() {
    model.isExpanded.toggle()
    model.followsTail = !model.isExpanded
    if !model.isExpanded { compactShort = isShort(latestText) }
    layout()
    if model.isExpanded {
      expiryTask?.cancel()
      expiryTask = nil
      window?.alphaValue = 1
    } else {
      scheduleExpiry()
    }
  }

  private func followTail() {
    model.followsTail = true
  }

  private func hover(_ inside: Bool) {
    hovered = inside
    if inside {
      expiryTask?.cancel()
      expiryTask = nil
      window?.alphaValue = 1
    } else {
      scheduleExpiry()
    }
  }

  private func scheduleExpiry() {
    expiryTask?.cancel()
    expiryTask = nil
    guard window?.isVisible == true,
          ReplyRules.canExpire(
            phase: latestPhase, expanded: model.isExpanded, hovered: hovered) else { return }
    let delay = ReplyTiming.readingSeconds(for: latestText)
    let token = generation
    expiryTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard let self, !Task.isCancelled, self.generation == token,
            self.window?.isVisible == true, !self.hovered, !self.model.isExpanded else { return }
      // Synchronous hiding cannot leave an obsolete fade running into a new turn.
      self.hovered = false
      self.window?.orderOut(nil)
      self.window?.alphaValue = 1
    }
  }

  private func cancelTasks() {
    flushTask?.cancel()
    flushTask = nil
    expiryTask?.cancel()
    expiryTask = nil
  }

  private func placeIfNeeded() {
    if let anchorScreen,
       !NSScreen.screens.contains(where: { $0 === anchorScreen }) {
      self.anchorScreen = nil
    }
    if anchorScreen == nil {
      anchorPointer = NSEvent.mouseLocation
      anchorScreen = NSScreen.screens.first(where: { $0.frame.contains(anchorPointer) })
        ?? NSScreen.main ?? NSScreen.screens.first
    }
    layout(animated: false)
  }

  private func layout(animated: Bool = true) {
    guard let window else { return }
    let area = anchorScreen?.visibleFrame ?? NSScreen.main?.visibleFrame
      ?? CGRect(x: 0, y: 0, width: 800, height: 600)
    if let pendingAvoidedDesktopPoint, anchorScreen != nil {
      self.pendingAvoidedDesktopPoint = nil
      let point = pendingAvoidedDesktopPoint.flipped
      avoidedPointer = area.contains(point) ? point : nil
    }
    var target = ReplyPlacement.frame(
      visibleFrame: area, pointer: anchorPointer, expanded: model.isExpanded,
      compactShort: compactShort)
    var avoiding = false
    avoidanceBlocked = false
    if let avoidedPointer, area.contains(avoidedPointer) {
      avoiding = true
      guard let avoided = ReplyPlacement.avoidedFrame(
        visibleFrame: area, currentFrame: target, pointer: avoidedPointer,
        expanded: model.isExpanded, compactShort: compactShort
      ) else {
        avoidanceBlocked = true
        window.orderOut(nil)
        return
      }
      target = avoided
    }
    guard target != window.frame else { return }
    if animated && !avoiding && window.isVisible
        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        window.animator().setFrame(target, display: true)
      }
    } else {
      window.setFrame(target, display: true)
    }
  }

  private func screensChanged() {
    if let anchorScreen,
       !NSScreen.screens.contains(where: { $0 === anchorScreen }) {
      self.anchorScreen = NSScreen.main ?? NSScreen.screens.first
    }
    if window?.isVisible == true { layout(animated: false) }
  }
}
