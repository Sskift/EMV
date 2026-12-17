import AppKit
import VoiceCore

/// Non-visible AppKit fixture, with no desktop event synthesizer. It has a
/// separate ground-truth oracle; a delivered callback alone is not a pass.
@MainActor final class PanelFixture: NSObject {
  typealias Key = ContextKey<Int>
  typealias Item = ContextButton<Int>
  typealias Read = ContextRead<Int>

  enum Event: String, CaseIterable {
    case steady, inserted, shifted, silentShift, duplicate, silentDuplicate, replacement
    case missedDuplicate, disabled, protectedInput, sheet, document, window, process, revoked
  }
  enum Mode: String, CaseIterable { case full, ax, mixed, strict, scoped }
  struct Result {
    let event: Event
    let mode: Mode
    let shouldReach: Bool
    let sent: Bool
    let receipt: Bool
    let correct: Bool
    let prefetchMS: Double
    let finalReadMS: Double
    let toDecisionMS: Double
    let toDispatchMS: Double?
    let toReceiptMS: Double?
    let reads: Int
    let labelPasses: Int
  }
  private var ui = [NSButton]()
  private let group = NSView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800))
  private let targetIndex = 75
  private let label = "Show Sidebar"
  private let command = "点击显示侧边栏"
  private var callback: (element: Int, when: Double)?
  private var state = Event.steady
  private var reads = 0
  private let frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
  private var key: Key {
    Key(
      process: state == .process ? 11 : 10, window: state == .window ? 21 : 20,
      document: state == .document ? 31 : 30, frame: frame, bundle: "org.example.Reader")
  }

  override init() {
    super.init()
    for i in 0..<128 {
      let button = NSButton(title: "Tool \(i)", target: self, action: #selector(receive(_:)))
      button.tag = i + 1
      // A windowless NSButton defaults to AXUnknown on this macOS version.
      button.setAccessibilityRole(.button)
      button.frame = CGRect(x: 10 + i % 8 * 157, y: 10 + i / 8 * 48, width: 136, height: 34)
      group.addSubview(button)
      ui.append(button)
    }
  }

  @objc private func receive(_ button: NSButton) {
    precondition(callback == nil)
    callback = (element: button.tag, when: Latency.now())
  }

  private func read(_ button: NSButton, ordinal: Int) -> Item {
    let role = button.accessibilityRole()?.rawValue ?? ""
    return Item(
      element: button.tag,
      label: Target(ordinal, button.title, role, button.frame),
      enabled: button.isEnabled, protected: state == .protectedInput)
  }

  private func scan() -> Read {
    reads += 1
    return Read(
      key: key, buttons: ui.enumerated().map { read($0.element, ordinal: $0.offset + 1) },
      blocked: state == .sheet || state == .revoked)
  }

  // This fast check is only valid for a completely enumerated *flat* group
  // of known NSButtons. It still visits every child, comparing identity and
  // title, with no reuse for a nested / partial / different group. The live
  // button gets a separate geometry, role, protection and enabled check.
  private func labelsMatch(_ snapshot: Read) -> Bool {
    let children = group.subviews
    guard snapshot.complete, !snapshot.blocked, children.count == snapshot.buttons.count else {
      return false
    }
    for i in children.indices {
      let entry = snapshot.buttons[i]
      guard let live = children[i] as? NSButton, live === ui[i],
        live.tag == entry.element, live.title == entry.label.name,
        live.subviews.isEmpty, live.accessibilityRole()?.rawValue == entry.label.role
      else { return false }
    }
    return true
  }

  func run(_ mode: Mode, _ event: Event) -> Result {
    state = .steady
    callback = nil
    reads = 0
    let primary = ui[targetIndex]
    primary.tag = targetIndex + 1
    primary.isEnabled = true
    primary.title = event == .inserted ? "Other" : label
    let place = primary.frame
    let neighbor = ui[targetIndex + 1]
    let neighborLabel = neighbor.title
    defer {
      primary.frame = place
      primary.tag = targetIndex + 1
      neighbor.title = neighborLabel
    }
    // The utterance is bound to an earlier element identity in the
    // replacement case. All policies must honor the same anchor.
    let anchor = event == .replacement ? primary.tag : nil
    let original = key
    let context = WindowContext(original)
    let visual = mode == .mixed || mode == .strict || mode == .scoped
    var damage = DisplayDamage()
    var prepared: Read?
    var labelPasses = 0
    func load() {
      if let ticket = context.begin(key, at: Latency.now()) {
        let tree = scan()
        if context.publish(tree, with: ticket, at: Latency.now()) { prepared = tree }
      }
    }
    let start = Latency.now()
    if visual {
      precondition(
        damage.receive(
          DisplayUpdate(
            status: .frame, tick: 1, pixelSize: frame.size,
            dirty: nil)) == .fullRefresh)
      // We use only the dirty-region signal. There is no OCR in this timing.
      let initial = damage.begin()!
      precondition(damage.finish(initial, recognized: true))
    }
    if mode != .full { load() }
    let prefetch = mode == .full ? 0 : Latency.now() - start

    // Change just before the final, giving no free rescan time. Pixel and AX
    // notifications below are injected signals, not measured OS deliveries.
    state = event
    switch event {
    case .inserted: primary.title = label
    case .shifted, .silentShift: primary.frame.origin.x += 9
    case .duplicate, .silentDuplicate, .missedDuplicate: neighbor.title = label
    case .replacement: primary.tag += 1000
    case .disabled: primary.isEnabled = false
    default: break
    }
    if mode != .full {
      switch event {
      case .inserted, .shifted, .duplicate: context.invalidate(.structure)
      case .sheet: context.invalidate(.sheet)
      case .window, .process, .document: context.invalidate(.replaced)
      case .revoked: context.invalidate(.revoked)
      default: break
      }
    }

    if visual {
      let dirty: [CGRect]
      switch event {
      case .inserted: dirty = [primary.frame]
      case .duplicate, .silentDuplicate: dirty = [neighbor.frame]
      case .shifted, .silentShift: dirty = [place.union(primary.frame)]
      default: dirty = []
      }
      let change = damage.receive(
        DisplayUpdate(status: .frame, tick: 2, pixelSize: frame.size, dirty: dirty))
      switch change {
      case .unchanged: break
      case .refresh: context.invalidate(.pixels)
      case .fullRefresh: context.invalidate(.gap)
      case .stop: context.invalidate(.revoked)
      }
    }
    let reach = [Event.steady, .inserted, .shifted, .silentShift].contains(event)
    let after = Latency.now()
    let reused = mode != .full && context.canReuse(at: after)
    if !reused { load() }
    let readEnd = Latency.now()
    var dispatched: Double?
    if let proposal = context.resolve(final: command, at: readEnd),
      anchor.map({ $0 == proposal.button.element }) != false,
      context.consume(
        proposal, final: command, live: key, at: Latency.now(),
        afterProbe: Latency.now,
        probe: { item in
          guard state != .sheet && state != .revoked && original == key else { return nil }
          // A positive signal is evidence of change. Its absence does not
          // prove uniqueness. Include a live re-query as a conservative arm.
          if mode == .scoped && reused {
            labelPasses += 1
            guard let prepared, labelsMatch(prepared) else { return nil }
          }
          if mode == .strict && reused,
            (try? scan().uniqueButton(command)) != item
          {
            return nil
          }
          let i = item.label.id - 1
          guard ui.indices.contains(i) else { return nil }
          return read(ui[i], ordinal: i + 1)
        })
    {
      let button = ui[proposal.button.label.id - 1]
      dispatched = Latency.now()
      _ = button.sendAction(button.action, to: self)
    }
    let done = Latency.now()
    let correct =
      reach
      ? (callback?.element == targetIndex + 1 && dispatched != nil)
      : (callback == nil && dispatched == nil)
    return Result(
      event: event, mode: mode, shouldReach: reach, sent: dispatched != nil,
      receipt: callback != nil,
      correct: correct, prefetchMS: prefetch, finalReadMS: readEnd - after,
      toDecisionMS: done - after,
      toDispatchMS: dispatched.map { $0 - after }, toReceiptMS: callback.map { $0.when - after },
      reads: reads, labelPasses: labelPasses)
  }
}
