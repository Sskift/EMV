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
  }
}
