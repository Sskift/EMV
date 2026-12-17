import ApplicationServices
import Foundation
import VoiceCore

/// A number identifies an element in the list that was actually displayed.
/// A new scan can reuse the same index for a different control. Numeric
/// button titles must not override an explicit overlay number either.
struct NumberSelection {
  let id: Int
  let action: Action
  private let explicit: Bool

  init?(_ words: String) {
    guard let query = Router.query(words), let number = Router.number(query.label) else {
      return nil
    }
    id = number
    action = query.click ? .click(number) : .point(number)
    // A suggested badge must never reinterpret a command to press the digit
    // itself, a quoted label, or an ordinal as permission to press the badge.
    var plain = words.folding(
      options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
    ).components(separatedBy: .whitespaces).joined()
    if let end = plain.last, "。.!".contains(end) { plain.removeLast() }
    explicit =
      query.label.hasSuffix("号") && !query.label.hasPrefix("第") && plain == Router.token(words)
  }

  /// Build a one-element view of the original scan. Preserve its window
  /// checks and real ID, exclude all other items and never submit an action.
  static func suggestion(_ action: Action, in scene: Scene, error: Problem) -> Scene? {
    guard error.reason == .unverifiedControl, case .click(let n) = action, (1...160).contains(n),
      scene.numberedSelection == nil, !scene.scanComplete, !scene.blockingSheet,
      scene.window != nil, scene.unnamedButtons.isEmpty,
      let target = scene.targets.first(where: { $0.id == n }), target.role == "AXButton",
      !target.name.isEmpty,
      let node = scene.refs[n], !target.frame.isEmpty, scene.rect.contains(target.center),
      !Router.requiresApproval(target.name), !Desktop.privateName(target.name),
      scene.targets.filter({ $0.id == n }).count == 1
    else { return nil }
    var candidate = scene
    candidate.targets = [target]
    candidate.refs = [n: node]
    candidate.checkedStates = [:]
    return candidate
  }

  func resolve(in old: Scene?, elapsed: Double, context: Scene, suggested: Bool = false) throws
    -> Scene
  {
    if suggested && !explicit { throw Problem("请核对位置，并说完整的「点击几号」。") }
    guard elapsed >= 0, elapsed < 10_000, var scene = old, scene.pid == context.pid,
      scene.bundle == context.bundle, let window = scene.window
    else { throw Problem("请先用 ⌃⌥N 显示编号，并在 10 秒内选择。") }
    let title = scene.requiredTitle ?? scene.scannedTitle
    guard context.window.map({ CFEqual(window, $0) }) ?? true,
      context.requiredTitle.map({ $0 == title }) ?? true,
      context.scannedTitle.map({ $0 == title }) ?? true,
      scene.requiredTitle == nil || scene.scannedTitle == nil
        || scene.requiredTitle == scene.scannedTitle
    else { throw Problem("编号对应的窗口或文档已经变化，请重新显示编号。") }
    guard let target = scene.targets.first(where: { $0.id == id }),
      scene.targets.filter({ $0.id == id }).count == 1, scene.refs[id] != nil
    else {
      throw Problem("当前没有这个编号，请重新显示编号。")
    }
    if target.name.isEmpty || scene.isUnnamedNumber(id) {
      guard explicit, !suggested, !context.blockingSheet, scene.validUnnamedNumber(target)
      else { throw Problem("请核对无名按钮的位置，并说完整的「点击几号」。") }
    }
    scene.requiredTitle = title
    scene.numberedSelection = id
    return scene
  }
}
