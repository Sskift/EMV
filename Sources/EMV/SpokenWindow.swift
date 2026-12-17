import Foundation
import VoiceCore

/// Typed requests already have a final intent. Pin enough context to detect
/// replacement, but do not traverse the source app when resolveTarget will
/// necessarily inspect the destination after activation.
enum InitialRead {
  case none, window, controls

  static func displayingNumbers(_ text: String) -> Bool {
    ["显示编号", "显示数字", "编号", "shownumbers"].contains(Router.token(text))
  }

  static func forTyped(_ intent: RequestIntent, dashboard: Bool, forcePlanner: Bool) -> Self {
    switch intent {
    case .answer, .applications, .help, .clarify, .stop:
      return .none
    case .window:
      return .window
    case .desktop(let text, let app, _):
      if dashboard || app != nil { return .window }
      if !forcePlanner {
        // The explicit local-only pass will include eligible unnamed keys.
        if displayingNumbers(text) { return .window }
        if (try? Router.route(text)) != nil || (try? RequestRouter.screenText(text)) != nil {
          return .window
        }
        if let query = Router.query(text), Router.number(query.label) != nil { return .window }
      }
      return .controls
    }
  }
}

/// A partial may only select an already running app for a read of its window
/// list. No control lookup, model request, screen capture or activation.
struct SpokenWindow: Equatable {
  let app: String
  let title: String?

  init?(_ intent: RequestIntent) {
    guard case .desktop(let phrase, let name?, let title) = intent,
      !phrase.isEmpty, phrase.count <= 100, !ScreenText.isPrivate(name),
      !ScreenText.isPrivate(phrase), !ScreenText.isPrivate(title ?? ""),
      !Router.requiresApproval(phrase),
      ["点击", "点一下", "单击", "指向", "click ", "point "].contains(where: phrase.lowercased().hasPrefix)
        || ["全选", "跳到文档开头", "跳到文档末尾", "跳转到文档开头", "跳转到文档末尾"].contains(Router.token(phrase)),
      !["屏幕", "然后", "接着", "选择", "取消", "关闭"].contains(where: phrase.contains),
      (try? ExplicitSequence.parse(phrase)) == nil
    else { return nil }
    app = name
    self.title = title
  }
}

/// Owned by one speech turn. Never wait for a partial if the final arrived first.
/// A returned plan can only be used by the existing focus path, which rechecks
/// process identity, every window title, modality and the user's authority.
@MainActor final class EarlyWindow<Plan> {
  private var key: SpokenWindow?
  private var task: Task<Void, Never>?
  private var value: Plan?
  private var stamp = 0.0
  private var ticket = UUID()
  private(set) var reads = 0

  private func clear() {
    ticket = UUID()
    task?.cancel()
    task = nil
    key = nil
    value = nil
  }
  func reset() {
    clear()
    reads = 0
  }
  private func current(_ now: Double) -> Bool { now >= stamp && now - stamp < 750 }

  func offer(
    _ intent: RequestIntent, now: Double,
    read: @escaping @MainActor (SpokenWindow) async throws -> Plan
  ) {
    guard let next = SpokenWindow(intent), now.isFinite else {
      clear()
      return
    }
    if key == next && current(now) { return }
    clear()
    guard reads < 3 else { return }
    reads += 1
    stamp = now
    key = next
    let id = ticket
    task = Task { [weak self] in
      guard !Task.isCancelled else { return }
      let result = try? await read(next)
      guard !Task.isCancelled, let self, ticket == id else { return }
      value = result
      task = nil
    }
  }

  func take(_ intent: RequestIntent, now: Double) -> Plan? {
    defer { reset() }
    guard let key, key == SpokenWindow(intent), current(now) else { return nil }
    return value
  }
}
