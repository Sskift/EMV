import ApplicationServices
import Foundation
import VoiceCore

/// A number identifies an element in the list that was actually displayed.
/// A new scan can reuse the same index for a different control. Numeric
/// button titles must not override an explicit overlay number either.
struct NumberSelection {
  let id: Int
  let action: Action

  init?(_ words: String) {
    guard let query = Router.query(words), let number = Router.number(query.label) else {
      return nil
    }
    id = number
    action = query.click ? .click(number) : .point(number)
  }

  func resolve(in old: Scene?, elapsed: Double, context: Scene) throws -> Scene {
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
    guard scene.targets.filter({ $0.id == id }).count == 1, scene.refs[id] != nil else {
      throw Problem("当前没有这个编号，请重新显示编号。")
    }
    scene.requiredTitle = title
    scene.numberedSelection = id
    return scene
  }
}
