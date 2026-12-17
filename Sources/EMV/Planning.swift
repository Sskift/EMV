import AppKit
import VoiceCore

/// Equality includes the live AX window, not a concatenated hash of label text.
/// The planner never receives a PID, a window title or a frame.
extension Scene {
  func sameSurface(_ other: Scene) -> Bool {
    guard pid == other.pid, bundle == other.bundle, app == other.app, targets == other.targets,
      rect == other.rect, requiredTitle == other.requiredTitle, scannedTitle == other.scannedTitle,
      scanComplete == other.scanComplete
    else { return false }
    switch (window, other.window) {
    case (let a?, let b?): return CFEqual(a, b)
    case (nil, nil): return pid == ProcessInfo.processInfo.processIdentifier
    default: return false
    }
  }
}

/// One in-memory window at a time. An idle timer erases even the last window.
@MainActor final class PhraseMemory {
  private var scene: Scene?
  private var words = RecentPhrases()
  private var expiry: Task<Void, Never>?
  func clear() {
    expiry?.cancel()
    expiry = nil
    scene = nil
    words = RecentPhrases()
  }
  func guess(_ partial: String, in current: Scene) -> String? {
    guard scene?.sameSurface(current) == true else {
      clear()
      return nil
    }
    return words.continuation(partial)
  }
  func remember(_ final: String, in current: Scene, step: Step) {
    guard !step.more, case .click(let id) = step.action,
      let button = current.targets.first(where: { $0.id == id }),
      ["AXButton", "AXTab", "AXRadioButton"].contains(button.role),
      !Router.requiresApproval(button.name), !Desktop.privateName(final), Spoken.eligible(final)
    else { return }
    if scene?.sameSurface(current) != true { clear() }
    scene = current
    words.record(final)
    expiry?.cancel()
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(Int(RecentPhrases.lifetime))) } catch { return }
      guard !Task.isCancelled else { return }
      self?.clear()
    }
  }
}

/// The UI and the cross-process benchmark use the same planner and validation
/// code. The caller owns focus checks, action approval, dispatch and receipts.
@MainActor final class PlanningTurn {
  let work: Overlap
  let memory: PhraseMemory
  private let allowRetry: Bool
  private var surface: Scene?
  init(_ mode: OverlapMode, memory: PhraseMemory, allowRetry: Bool = true) {
    self.work = Overlap(mode, policy: .selective)
    self.memory = memory
    self.allowRetry = allowRetry
  }
  func cancel() {
    work.cancel()
    surface = nil
  }
  func discard() {
    work.discard()
    surface = nil
  }
  func offer(_ raw: String, in scene: Scene, planner: PlannerConfig) {
    let text = (work.mode == .predict ? NavigationPair.leading(raw) : nil) ?? raw
    guard work.mode != .serial, !Desktop.privateName(text), Spoken.eligible(text),
      !scene.targets.isEmpty
    else {
      discard()
      return
    }
    if let surface, !surface.sameSurface(scene) { discard() }
    surface = scene
    let phrase = work.mode == .predict ? memory.guess(text, in: scene) : nil
    work.offer(text, targets: scene.targets, predicted: phrase) { p in
      if scene.pid != ProcessInfo.processInfo.processIdentifier {
        try await Task.detached(priority: .userInitiated) { try scene.checked() }.value
      }
      try Task.checkCancellation()
      return try await Network.timedPlan(
        planner, proposal: p, app: scene.app, targets: scene.targets, allowRetry: false)
    }
  }
  func resolve(_ text: String, in scene: Scene, planner: PlannerConfig) async throws -> PlanTimes {
    let retry = allowRetry
    let answer = try await work.resolve(text, sameContext: surface?.sameSurface(scene) == true) {
      p in
      try await Network.timedPlan(
        planner, proposal: p, app: scene.app, targets: scene.targets, allowRetry: retry)
    }
    try TargetCheck.verify(answer.step, text: text, targets: scene.targets)
    return answer
  }
  func completed(_ final: String, in scene: Scene, step: Step) {
    if work.mode == .predict { memory.remember(final, in: scene, step: step) }
  }
}

/// A successful first call does not authorize a stale second action. Re-read
/// the same window immediately, only backing off when a target is still absent.
enum Followup {
  static func prepare(_ pair: NavigationPair, after previous: Scene) async throws -> (Scene, Action)
  {
    for ms in [0, 12, 32, 80, 140] {
      try Task.checkCancellation()
      if ms > 0 { try await Task.sleep(for: .milliseconds(ms)) }
      try previous.checked()
      let next = Desktop.scan(previous)
      try Task.checkCancellation()
      guard let old = previous.window, let now = next.window, CFEqual(old, now)
      else { throw Problem("窗口已切换，已停止后续动作") }
      if let action = try pair.next(in: next.targets) {
        try next.checked()
        return (next, action)
      }
    }
    throw Problem("首步完成，后续控件未出现")
  }
}
