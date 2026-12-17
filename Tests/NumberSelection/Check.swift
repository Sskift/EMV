import Foundation
import VoiceCore

@main enum NumberTests {
  static func main() throws {
    let f = Fixture.reset()
    var snap = f.scene
    snap.scannedTitle = "B"
    snap.requiredTitle = nil
    snap.targets = [
      Target(1, "2号", "AXButton", .zero), Target(2, "Next", "AXButton", .zero),
    ]
    snap.refs = [1: f.fieldB, 2: f.button]
    snap.scanComplete = false
    let query = NumberSelection("点击 2 号")!
    let chosen = try query.resolve(in: snap, elapsed: 9999.9, context: f.scene)
    precondition(query.action == .click(2) && chosen.numberedSelection == 2)
    precondition(chosen.requiredTitle == "B" && chosen.refs[2] === f.button)
    precondition(NumberSelection("指向第二个")?.action == .point(2))
    for name in ["点击数字七", "关闭 2 号", "点击 2 号，然后取消", "点击 161 号", "点击2或3", "点击删除"] {
      precondition(NumberSelection(name) == nil)
    }
    var tests = 0
    func reject(_ displayed: Scene?, _ now: Scene, _ elapsed: Double = 1) {
      precondition((try? query.resolve(in: displayed, elapsed: elapsed, context: now)) == nil)
      tests += 1
    }
    reject(nil, f.scene)
    for time: Double in [-1, .infinity, .nan, 10_000] { reject(snap, f.scene, time) }
    for change: (inout Scene) -> Void in [
      { $0.pid = 2 }, { $0.bundle = "other" }, { $0.window = f.a },
      { $0.requiredTitle = "Different" }, { $0.scannedTitle = "Other" },
    ] {
      var current = f.scene
      change(&current)
      reject(snap, current)
    }
    for change: (inout Scene) -> Void in [
      { $0.window = nil }, { $0.refs[2] = nil }, { $0.targets = [] },
      { $0.targets.append($0.targets[1]) }, { $0.requiredTitle = "Different" },
    ] {
      var prior = snap
      change(&prior)
      reject(prior, f.scene)
    }
    precondition(f.events.isEmpty)
    print("PASS number selection, 15 invalid contexts and numeric titles", tests)
    try checkSuggestion()
    try unnamed()
  }

  static func unnamed() throws {
    let f = Fixture.reset()
    f.button["AXTitle"] = nil
    let scene = Desktop.numberedScene(Desktop.scan(f.scene))
    precondition(scene.isUnnamedNumber(2) && scene.unnamedButtons.count == 1)
    for words in ["点击2", "点击第二个", "点击二", "点击「2号」", "点击‘二号’", "点击第2号", "点击2，号", "点击2号？"] {
      let query = NumberSelection(words)!
      precondition((try? query.resolve(in: scene, elapsed: 1, context: f.scene)) == nil)
    }
    for words in ["请点击 2 号。", "指向二号", "点一下２号"] {
      let query = NumberSelection(words)!
      let pick = try query.resolve(in: scene, elapsed: 9999, context: f.scene)
      precondition(pick.numberedSelection == 2 && pick.isUnnamedNumber(2))
      precondition(pick.refs[2] === f.button && pick.requiredTitle == "B")
    }
    let select = NumberSelection("点击2号")!
    for time: Double in [10_000, -1, .nan] {
      precondition((try? select.resolve(in: scene, elapsed: time, context: f.scene)) == nil)
    }
    precondition(
      (try? select.resolve(in: scene, elapsed: 1, context: f.scene, suggested: true)) == nil)
    for change: (inout Scene) -> Void in [
      { $0.unnamedButtons = [:] }, { $0.refs[2] = f.fieldB }, { $0.blockingSheet = true },
      { $0.targets[1] = Target(2, "New", "AXButton", $0.targets[1].frame) },
      { $0.targets[1] = Target(2, "", "AXLink", $0.targets[1].frame) },
      { $0.targets[1] = Target(2, "", "AXButton", .zero) },
    ] {
      var bad = scene
      change(&bad)
      precondition((try? select.resolve(in: bad, elapsed: 1, context: f.scene)) == nil)
    }
    precondition(f.events.isEmpty)
    print("PASS explicit unnamed badge selection without dispatch")
  }

  static func checkSuggestion() throws {
    let f = Fixture.reset()
    let group = AXUIElement("group", role: "AXGroup")
    group["AXChildren"] = f.errorField
    f.b["AXChildren"] = [f.fieldB, f.button, group] as NSArray
    let scene = Desktop.scan(f.scene)
    let key = scene.targets.first { $0.name == "Next" }!
    let action = Action.click(key.id)
    func rejected(_ s: Scene) -> Problem {
      do {
        _ = try Desktop.execute(action, s, point: key.center)
        fatalError("An incomplete tree cannot prove uniqueness")
      } catch let p as Problem { return p } catch { fatalError("Wrong rejection") }
    }
    let problem = rejected(scene)
    guard let suggestion = NumberSelection.suggestion(action, in: scene, error: problem) else {
      fatalError("No visible candidate after rediscovering an unchanged button")
    }
    precondition(suggestion.targets == [key] && suggestion.refs.count == 1)
    precondition(suggestion.refs[key.id] === f.button && suggestion.numberedSelection == nil)
    precondition(NumberSelection.suggestion(.point(key.id), in: scene, error: problem) == nil)
    precondition(
      NumberSelection.suggestion(action, in: scene, error: Problem("AXPress 未确认")) == nil)
    for change: (inout Scene) -> Void in [
      { $0.scanComplete = true }, { $0.numberedSelection = key.id }, { $0.window = nil },
      { $0.blockingSheet = true }, { $0.refs[key.id] = nil }, { $0.rect = .zero },
      { $0.targets = [Target(key.id, "删除", "AXButton", key.frame)] },
      { $0.targets = [Target(key.id, key.name, "AXTextField", key.frame)] },
      { $0.targets.append(key) },
    ] {
      var invalid = scene
      change(&invalid)
      precondition(NumberSelection.suggestion(action, in: invalid, error: problem) == nil)
    }
    precondition(key.id == 2)
    for words in ["点击二", "点击2", "点击第二个", "点击「2号」", "点击1号"] {
      let pick = NumberSelection(words)!
      precondition(
        (try? pick.resolve(in: suggestion, elapsed: 1, context: f.scene, suggested: true)) == nil)
    }
    let accept = NumberSelection("请点击 2 号。")!
    let accepted = try accept.resolve(in: suggestion, elapsed: 1, context: f.scene, suggested: true)
    precondition(accepted.numberedSelection == key.id && accepted.refs[key.id] === f.button)
    precondition(
      (try? accept.resolve(in: suggestion, elapsed: 10_000, context: f.scene, suggested: true))
        == nil)
    let replacement = AXUIElement(key.name, role: key.role)
    f.b["AXChildren"] = [f.fieldB, replacement, group] as NSArray
    precondition(rejected(scene).reason == nil)
    f.b["AXChildren"] = [f.fieldB, group] as NSArray
    precondition(rejected(scene).reason == nil)
    precondition(f.events.isEmpty)
    print("PASS explicit follow-up, identity and zero events for incomplete trees")
  }
}
