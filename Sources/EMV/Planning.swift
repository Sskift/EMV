import AppKit
import VoiceCore

/// Equality includes the live AX window, not a concatenated hash of label text.
/// The planner never receives a PID, a window title or a frame.
extension Scene {
  func sameSurface(_ other: Scene) -> Bool {
    guard pid == other.pid, bundle == other.bundle, app == other.app, targets == other.targets,
      rect == other.rect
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
    self.work = Overlap(mode)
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
  func offer(_ text: String, in scene: Scene, planner: PlannerConfig) {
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
    return try await work.resolve(text, sameContext: surface?.sameSurface(scene) == true) { p in
      try await Network.timedPlan(
        planner, proposal: p, app: scene.app, targets: scene.targets, allowRetry: retry)
    }
  }
  func completed(_ final: String, in scene: Scene, step: Step) {
    if work.mode == .predict { memory.remember(final, in: scene, step: step) }
  }
}
