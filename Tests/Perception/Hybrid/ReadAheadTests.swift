import ApplicationServices
import Foundation
import VoiceCore

@MainActor enum ReadAheadTests {
  static func check() {
    typealias Turn = ReadAhead<Int>
    let frame = CGRect(x: 0, y: 0, width: 640, height: 360)
    let calc = Turn.Key(
      process: 12, window: 20, document: 30, frame: frame, bundle: "com.apple.calculator")
    let finder = Turn.Key(
      process: 11, window: 24, document: 36, frame: frame, bundle: "com.apple.finder")
    let forbidden = Turn.Key(
      process: 10, window: 10, document: 10, frame: frame, bundle: "com.apple.securityagent")
    let draft = "在计算器里点"
    let final = "在计算器里点击数字七"
    let view = "在访达的「设计」窗口里点击显示侧边栏"
    let pin: (Lookup) -> Turn.Key? = { name in
      if name == Lookup(app: "计算器", title: nil) { return calc }
      if name == Lookup(app: "访达", title: "设计") { return finder }
      return nil
    }
    func button(_ n: Int, _ text: String) -> ContextButton<Int> {
      let rect = CGRect(x: 64 * n, y: 10, width: 44, height: 40)
      return ContextButton(element: 100 + n, label: Target(n, text, "AXButton", rect))
    }
    let seven = button(1, "7")
    let eight = button(2, "8")
    let sidebar = button(3, "Show Sidebar")
    let current = Turn.Snapshot(key: calc, buttons: [seven, eight])
    let target = Turn.Snapshot(key: finder, buttons: [sidebar])
    func started() -> Turn {
      let turn = Turn()
      let request = turn.partial(draft, at: 100, pin: pin)!
      precondition(turn.partial(draft + "击数字", at: 110, pin: pin) == nil)
      precondition(turn.complete(request, with: current, at: 125))
      precondition(turn.partial(final, at: 132, pin: pin) == nil)
      precondition(turn.requests == 1 && turn.coalesced == 2)
      return turn
    }
    func finish(_ turn: Turn, _ text: String = "在计算器里点击数字七", _ now: Double = 140) -> ContextButton<
      Int
    >? {
      turn.finish(
        text, at: now, clock: { now + 1 }, pin: pin, fresh: { $0 == calc ? current : target })
    }
    for word in [
      "在计算器里", "关闭计算器的所有窗口", "在计算器里输入一段文字", "在计算器里全选",
      "在计算器里点击屏幕文字「七」", "在计算器里点击发送", "在计算器里点击密码",
      "在计算器里点击数字七，不对", "你知道在计算器里点哪里吗", "在计算器里点击七然后点击八",
      "不要点计算器", "点击下一步", "现在把我的 Chrome 窗口都关掉。",
    ] {
      precondition(Lookup.namedButton(word) == nil, word)
      precondition(finish(started(), word) == nil, word)
    }
    precondition(Turn().partial(draft, at: 0) { _ in forbidden } == nil)
    precondition(Turn().partial("在没有运行的程序里点", at: 0, pin: pin) == nil)
    let accepted = started()
    precondition(finish(accepted) == seven)
    precondition(finish(accepted) == nil && accepted.partial(draft, at: 180, pin: pin) == nil)
    // Only a tree was read in advance. Resolve the requested button from
    // the FINAL, even when the earlier partial mentioned another target.
    precondition(finish(started(), "在计算器里点击数字八。") == eight)
    precondition(finish(started(), "在计算器里点击7号") == nil)
    precondition(finish(started(), final, 850) == nil)
    precondition(finish(started(), view) == nil)
    let switched = Turn()
    let old = switched.partial(draft, at: 30, pin: pin)!
    let newer = switched.partial(view, at: 42, pin: pin)!
    precondition(!switched.complete(old, with: current, at: 44))
    precondition(switched.complete(newer, with: target, at: 48))
    precondition(finish(switched, view) == sidebar)
    let unfinished = Turn()
    let waiting = unfinished.partial(draft, at: 100, pin: pin)!
    precondition(finish(unfinished) == nil)
    precondition(!unfinished.complete(waiting, with: current, at: 141))
    let interrupted = started()
    interrupted.cancel()
    precondition(finish(interrupted) == nil)
    let partial = Turn()
    let call = partial.partial(draft, at: 31, pin: pin)!
    precondition(partial.partial("不对，算了", at: 32, pin: pin) == nil)
    precondition(!partial.complete(call, with: current, at: 33))
    let stale = started()
    stale.display(.refresh, in: finder)
    stale.display(.unchanged, in: calc)
    precondition(finish(stale) == seven)
    for signal in [DisplayDamage.Decision.refresh, .fullRefresh, .stop] {
      let lost = started()
      lost.display(signal, in: calc)
      precondition(finish(lost) == nil)
    }
    for signal in [
      kAXFocusedWindowChangedNotification, kAXSheetCreatedNotification, kAXTitleChangedNotification,
      kAXApplicationDeactivatedNotification, kAXValueChangedNotification,
      kAXLayoutChangedNotification,
    ] {
      let lost = started()
      lost.accessibility(signal, in: calc)
      precondition(finish(lost) == nil)
    }
    let flicker = Turn()
    for i in 1...3 {
      let old = flicker.partial(draft, at: Double(i), pin: pin)!
      flicker.accessibility(kAXLayoutChangedNotification, in: calc)
      precondition(!flicker.complete(old, with: current, at: Double(i) + 0.5))
    }
    precondition(flicker.partial(draft, at: 4, pin: pin) == nil)
    precondition(finish(flicker) == nil)
    for next in [
      Turn.Snapshot(key: calc, buttons: [seven, button(2, "7")]),
      Turn.Snapshot(key: calc, buttons: [seven, eight], complete: false),
      Turn.Snapshot(key: calc, buttons: [seven, eight], blocked: true), target,
    ] {
      precondition(
        started().finish(final, at: 140, clock: { 141 }, pin: pin, fresh: { _ in next }) == nil)
    }
    let pending = started()
    precondition(
      pending.finish(
        final, at: 140, clock: { 141 }, pin: pin,
        fresh: { _ in
          pending.display(.stop, in: calc)
          return current
        }) == nil)
    var clockNow = 140.0
    precondition(
      started().finish(
        final, at: 140, clock: { clockNow }, pin: pin,
        fresh: { _ in
          clockNow = 299
          return current
        }) == nil)
  }
}
