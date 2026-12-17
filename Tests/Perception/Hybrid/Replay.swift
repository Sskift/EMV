import AppKit
import ScreenCaptureKit
import VoiceCore

@main @MainActor struct Replay {
  static func main() throws {
    let app = NSApplication.shared
    precondition(app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited))
    try checkContext()
    BufferFixture.check()
    ReadAheadTests.check()
    checkFrames()
    let panel = PanelFixture()
    typealias Mode = PanelFixture.Mode
    typealias Event = PanelFixture.Event
    var rows = [PanelFixture.Result]()
    for i in 0..<32 {
      for event in Event.allCases {
        for k in Mode.allCases.indices {
          let mode = Mode.allCases[(k + i) % Mode.allCases.count]
          let r = panel.run(mode, event)
          if i >= 2 { rows.append(r) }
        }
      }
    }
    precondition(!app.windows.contains(where: { $0.isVisible }))
    for r in rows {
      let miss =
        r.mode == .ax && [Event.silentShift, .silentDuplicate, .missedDuplicate].contains(r.event)
        || r.mode == .mixed && r.event == .missedDuplicate
      precondition(r.correct != miss, "Unexpected \(r.mode) / \(r.event) receipt=\(r.receipt)")
      precondition(r.sent == r.receipt)
      if let dispatch = r.toDispatchMS {
        precondition(r.toReceiptMS.map { $0 >= dispatch && $0 <= r.toDecisionMS } == true)
      }
    }
    print(
      "mode,event,trial,expected_press,sent,receipt,correct,reads,label_passes,prefetch_ms,final_tree_ms,decision_ms,control_send_ms,control_receive_ms"
    )
    var trial = [String: Int]()
    for r in rows {
      let key = r.mode.rawValue + ":" + r.event.rawValue
      let i = trial[key, default: 0]
      trial[key] = i + 1
      let numbers = [r.prefetchMS, r.finalReadMS, r.toDecisionMS, r.toDispatchMS, r.toReceiptMS]
      let ms = numbers.map { $0.map { String(format: "%.6f", $0) } ?? "" }
      let labels = [r.mode.rawValue, r.event.rawValue, String(i)]
      let verdict = [r.shouldReach, r.sent, r.receipt, r.correct].map { $0 ? "1" : "0" }
      print(
        (labels + verdict + [String(r.reads), String(r.labelPasses)] + ms).joined(separator: ","))
    }
  }

  private static func checkContext() throws {
    typealias Store = WindowContext<Int>
    let frame = CGRect(x: 24, y: 90, width: 850, height: 570)
    let key = ContextKey(process: 1, window: 2, document: 4, frame: frame, bundle: "reader")
    let other = ContextKey(process: 1, window: 2, document: 7, frame: frame, bundle: "reader")
    let label = Target(1, "搜索", "AXButton", CGRect(x: 100, y: 180, width: 66, height: 39))
    let item = ContextButton(element: 1, label: label)
    let ok = ContextRead(key: key, buttons: [item])
    func prepared() -> Store {
      let store = Store(key)
      let ticket = store.begin(key, at: 0)!
      precondition(store.publish(ok, with: ticket, at: 5))
      return store
    }
    let base = prepared()
    let a = base.begin(key, at: 10)!
    let b = base.begin(key, at: 11)!
    precondition(!base.publish(ok, with: a, at: 15))
    precondition(base.publish(ok, with: b, at: 16))
    precondition(!base.publish(ok, with: b, at: 17))
    precondition(base.begin(other, at: 17) == nil)
    let stale = base.begin(key, at: 18)!
    base.invalidate(.pixels)
    precondition(!base.publish(ok, with: stale, at: 19))
    let ttl = prepared()
    for t in 1...4 { precondition(ttl.snapshot(at: Double(t * 100)) != nil) }
    precondition(ttl.snapshot(at: 401) == nil)
    precondition(prepared().snapshot(at: 750) == nil)
    let timedOut = prepared()
    precondition(!timedOut.publish(ok, with: timedOut.begin(key, at: 1)!, at: 751))
    precondition(timedOut.snapshot(at: .infinity) == nil)
    for event in [
      Store.Change.focus, .sheet, .replaced, .revoked, .stopped, .dispatched, .gap, .structure,
      .value,
    ] {
      let s = prepared()
      let proposal = s.resolve(final: "点击搜索", at: 9)!
      s.invalidate(event)
      precondition(!s.consume(proposal, final: "点击搜索", live: key, at: 12) { _ in item })
    }
    let draft = prepared()
    let p = draft.resolve(final: "点击搜索", at: 10)!
    precondition(!draft.consume(p, final: "先别点击搜索", live: key, at: 12) { _ in item })
    let changed = prepared()
    let job = changed.resolve(final: "点击搜索", at: 6)!
    precondition(!changed.consume(job, final: "点击搜索", live: other, at: 8) { _ in item })
    let race = prepared()
    let r = race.resolve(final: "点击搜索", at: 8)!
    precondition(
      !race.consume(r, final: "点击搜索", live: key, at: 10) { _ in
        race.invalidate(.value)
        return item
      })
    let first = prepared()
    let accepted = first.resolve(final: "点击搜索", at: 8)!
    precondition(!prepared().consume(accepted, final: "点击搜索", live: key, at: 10) { _ in item })
    precondition(first.consume(accepted, final: "点击搜索", live: key, at: 10) { _ in item })
    precondition(!first.consume(accepted, final: "点击搜索", live: key, at: 12) { _ in item })
    let slow = prepared()
    let lateProbe = slow.resolve(final: "点击搜索", at: 9)!
    precondition(
      !slow.consume(lateProbe, final: "点击搜索", live: key, at: 10, afterProbe: { 110 }) { _ in item })
    let moved = prepared()
    let oldKey = moved.resolve(final: "点击搜索", at: 9)!
    var currentKey = key
    precondition(
      !moved.consume(oldKey, final: "点击搜索", live: currentKey, at: 10) { _ in
        currentKey = other
        return item
      })
    let delayed = prepared()
    let old = delayed.resolve(final: "点击搜索", at: 9)!
    precondition(!delayed.consume(old, final: "点击搜索", live: key, at: 109) { _ in item })
    for trigger in ["点击 1 号", "点击不存在", "不要点击搜索", "指向搜索", "输入文字", "关闭所有窗口"] {
      precondition(prepared().resolve(final: trigger, at: 9) == nil)
    }
    let blocked = prepared()
    let blockedRead = blocked.begin(key, at: 32)!
    precondition(
      !blocked.publish(
        ContextRead(key: key, buttons: [item], blocked: true),
        with: blockedRead, at: 34))
    precondition(blocked.stopped)
    let cut = prepared()
    let cutRead = cut.begin(key, at: 33)!
    precondition(
      !cut.publish(
        ContextRead(key: key, buttons: [item], complete: false),
        with: cutRead, at: 34))
  }

  private static func checkFrames() {
    let size = CGSize(width: 1280, height: 800)
    let full = CGRect(origin: .zero, size: size)
    let a = CGRect(x: 200, y: 200, width: 20, height: 16)
    let b = CGRect(x: 780, y: 690, width: 14, height: 12)
    func frame(_ tick: UInt64, _ dirty: [CGRect]?) -> DisplayUpdate {
      DisplayUpdate(status: .frame, tick: tick, pixelSize: size, dirty: dirty)
    }
    var window = DisplayDamage()
    precondition(window.receive(frame(1, [])) == .fullRefresh)
    let first = window.begin()!
    precondition(first.region == full && window.finish(first, recognized: true))
    precondition(window.receive(frame(2, [])) == .unchanged)
    precondition(window.begin() == nil)
    let parsed = DisplayUpdate.decode(
      [
        .status: SCFrameStatus.complete.rawValue,
        .displayTime: NSNumber(value: UInt64(3)), .dirtyRects: [NSValue(rect: a)],
      ], pixelSize: size)
    precondition(parsed?.dirty == [a] && window.receive(parsed) == .refresh)
    let job = window.begin()!
    precondition(job.region == a.insetBy(dx: -112, dy: -24))
    precondition(window.begin() == nil)
    precondition(window.receive(frame(4, [b])) == .refresh)
    precondition(!window.finish(job, recognized: true))
    let both = window.begin()!
    precondition(both.region.contains(a) && both.region.contains(b))
    precondition(window.finish(both, recognized: true))
    precondition(!window.finish(both, recognized: true))
    precondition(window.receive(frame(6, [a]), dropped: true) == .fullRefresh)
    let afterGap = window.begin()!
    precondition(afterGap.region == full && window.finish(afterGap, recognized: true))
    precondition(window.receive(frame(5, [b])) == .fullRefresh && window.begin() == nil)
    precondition(window.receive(frame(7, nil)) == .fullRefresh)
    let failure = window.begin()!
    precondition(!window.finish(failure, recognized: false))
    precondition(window.begin()?.region == full)
    precondition(window.receive(nil) == .stop && window.begin() == nil)
    precondition(window.receive(frame(10, [a])) == .stop)
    var still = DisplayDamage()
    precondition(still.receive(frame(1, nil)) == .fullRefresh)
    let initial = still.begin()!
    precondition(still.finish(initial, recognized: true))
    precondition(still.receive(frame(2, [a])) == .refresh)
    let active = still.begin()!
    precondition(still.receive(frame(3, [])) == .unchanged)
    precondition(still.finish(active, recognized: true))
    let idle = DisplayUpdate(status: .idle, tick: 4, pixelSize: size, dirty: nil)
    precondition(still.receive(idle, dropped: true) == .fullRefresh && still.begin() == nil)
    precondition(still.receive(frame(3, [b])) == .fullRefresh && still.begin() == nil)
    precondition(still.receive(frame(5, [])) == .fullRefresh)
    let outstanding = still.begin()!
    precondition(!still.finish(first, recognized: true))
    precondition(still.finish(outstanding, recognized: true))
    precondition(still.receive(frame(6, [a])) == .refresh)
    let moving = still.begin()!
    precondition(
      still.receive(
        DisplayUpdate(
          status: .frame, tick: 7, pixelSize: CGSize(width: 1024, height: 768), dirty: []))
        == .fullRefresh)
    precondition(!still.finish(moving, recognized: true))
    precondition(still.begin()!.region.size == CGSize(width: 1024, height: 768))
    let malformed = DisplayUpdate.decode(
      [
        .status: SCFrameStatus.complete.rawValue,
        .displayTime: UInt64(9), .dirtyRects: [NSNumber(value: 1)],
      ], pixelSize: size)
    precondition(malformed != nil && malformed?.dirty == nil)
  }
}
