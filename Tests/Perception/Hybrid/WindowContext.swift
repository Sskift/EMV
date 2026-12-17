import Foundation
import VoiceCore

/// An ephemeral key. Opaque IDs and document identities are never included in
/// the planning prompt, persisted or printed. Recreate on each utterance.
struct ContextKey<ID: Hashable>: Equatable {
  let process: ID
  let window: ID
  let document: ID
  let frame: CGRect
  let bundle: String
}

struct ContextButton<ID: Hashable>: Equatable {
  let element: ID
  let label: Target
  var enabled = true
  var protected = false

  var eligible: Bool {
    let r = label.frame
    return enabled && !protected && label.id > 0 && label.role == "AXButton"
      && !r.isNull && !r.isInfinite && r.width > 1 && r.height > 1
      && !label.name.isEmpty && !ScreenText.isPrivate(label.name)
      && !Router.requiresApproval(label.name)
  }
}

struct ContextRead<ID: Hashable> {
  let key: ContextKey<ID>
  let buttons: [ContextButton<ID>]
  var complete = true
  var blocked = false

  func uniqueButton(_ text: String) throws -> ContextButton<ID>? {
    guard complete, !blocked, buttons.count <= 160 else { return nil }
    let targets = buttons.map(\.label)
    // The research path never invokes the planner or performs a desktop action.
    // Use precisely the local parser and localized names shipped in EMV.
    let direct = try Router.route(text, in: targets)
    let op = try direct ?? LocalizedButton.resolve(text, bundle: key.bundle, targets: targets)
    guard case .click(let id) = op,
      let request = Router.query(text), Router.number(request.label) == nil,
      buttons.filter({ $0.label.id == id }).count == 1,
      let item = buttons.first(where: { $0.label.id == id }), item.eligible,
      key.frame.contains(item.label.center),
      buttons.filter({ $0.element == item.element }).count == 1
    else { return nil }
    return item
  }
}

/// The cache is a proposal source only. A reader must always perform the
/// live focus, control, geometry and permission checks before any interaction.
@MainActor final class WindowContext<ID: Hashable> {
  enum Change {
    case structure, value, pixels, gap, dispatched
    case focus, sheet, replaced, revoked, stopped
  }
  struct ReadTicket {
    fileprivate let session: UUID
    fileprivate let version: UInt64
    fileprivate let serial: UInt64
    fileprivate let start: Double
  }
  struct Candidate {
    fileprivate let version: UInt64
    fileprivate let session: UUID
    fileprivate let serial: UInt64
    fileprivate let final: String
    fileprivate let created: Double
    let button: ContextButton<ID>
  }
  private let session = UUID()
  private let key: ContextKey<ID>
  private let maxAgeMS: Double
  private let maxReads: Int
  private var version: UInt64 = 0
  private var latestRead: UInt64 = 0
  private var pending: ReadTicket?
  private var cached: ContextRead<ID>?
  private var readTime = -Double.infinity
  private var reads = 0
  private(set) var stopped = false

  init(_ key: ContextKey<ID>, maxAgeMS: Double = 750, maxReads: Int = 4) {
    self.key = key
    self.maxAgeMS = maxAgeMS
    self.maxReads = maxReads
  }
  func invalidate(_ event: Change) {
    switch event {
    case .focus, .sheet, .replaced, .revoked, .stopped: stopped = true
    case .value, .structure, .pixels, .gap, .dispatched: break
    }
    version &+= 1
    pending = nil
    cached = nil
  }
  func begin(_ request: ContextKey<ID>, at now: Double) -> ReadTicket? {
    guard !stopped, now.isFinite, request == key else { return nil }
    latestRead &+= 1
    let ticket = ReadTicket(session: session, version: version, serial: latestRead, start: now)
    cached = nil
    pending = ticket
    return ticket
  }
  @discardableResult
  func publish(_ data: ContextRead<ID>, with ticket: ReadTicket, at now: Double) -> Bool {
    guard !stopped, ticket.session == session, ticket.version == version,
      pending?.serial == ticket.serial
    else { return false }
    pending = nil
    guard data.key == key else {
      invalidate(.replaced)
      return false
    }
    guard !data.blocked else {
      invalidate(.sheet)
      return false
    }
    guard data.complete, data.buttons.count <= 160, now.isFinite, now >= ticket.start,
      now - ticket.start < maxAgeMS
    else { return false }
    cached = data
    // Start the lifetime at the oldest possible observation.
    readTime = ticket.start
    reads = 0
    return true
  }
  func canReuse(at now: Double) -> Bool {
    !stopped && cached != nil && now >= readTime && now - readTime < maxAgeMS && reads < maxReads
  }
  func snapshot(at now: Double) -> ContextRead<ID>? {
    guard canReuse(at: now), let cached else {
      return nil
    }
    reads += 1
    return cached
  }
  func resolve(final: String, at now: Double) -> Candidate? {
    guard let current = snapshot(at: now),
      let item = try? current.uniqueButton(final)
    else { return nil }
    return Candidate(
      version: version, session: session, serial: latestRead, final: final,
      created: now, button: item)
  }
  /// Consume exactly once, including on a failed recheck. A late notification,
  /// selection replacement or invalid focus cannot be hidden by the cache.
  func consume(
    _ proposal: Candidate, final: String, live: @autoclosure () -> ContextKey<ID>, at now: Double,
    afterProbe: (() -> Double)? = nil,
    probe: (ContextButton<ID>) -> ContextButton<ID>?
  ) -> Bool {
    guard !stopped, proposal.session == session, proposal.serial == latestRead,
      proposal.version == version, cached != nil
    else { return false }
    defer { invalidate(.stopped) }
    guard final == proposal.final, live() == key, now >= proposal.created,
      now - readTime < maxAgeMS, now - proposal.created < 100,
      let checked = probe(proposal.button), checked == proposal.button, checked.eligible,
      live() == key, !stopped, proposal.serial == latestRead, proposal.version == version
    else { return false }
    let end = afterProbe?() ?? now
    return end >= now && end - readTime < maxAgeMS && end - proposal.created < 100
  }
}
