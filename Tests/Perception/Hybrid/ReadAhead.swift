import ApplicationServices
import Foundation
import VoiceCore

/// A transient lookup. A name alone is not a stable window identity. The
/// caller must pin one already-running instance and a unique document first.
struct Lookup: Equatable {
  let app: String
  let title: String?

  static func namedButton(_ words: String) -> (Lookup, String)? {
    guard !words.isEmpty, words.count <= 120, !ScreenText.isPrivate(words),
      !Router.requiresApproval(words), !words.contains("屏幕文字"), !words.contains("屏幕上的文字"),
      case .desktop(let phrase, let app?, let title) = RequestRouter.classify(words),
      ["点", "单击", "click "].contains(where: phrase.lowercased().hasPrefix),
      !phrase.contains("然后"), !phrase.contains("接着"),
      (try? ExplicitSequence.parse(phrase)) == nil
    else { return nil }
    return (Lookup(app: app, title: title), phrase)
  }
}

/// Drive with *partial* ASR events. The only work a partial can request is
/// one read. There is no audio, input, screen, model or activation API here.
/// The worker owns any AX handles and may ignore cancellation until an OS call
/// returns. Late replies still have to match the window, epoch and ticket.
@MainActor final class ReadAhead<ID: Hashable> {
  typealias Key = ContextKey<ID>
  typealias Snapshot = ContextRead<ID>
  typealias Store = WindowContext<ID>
  struct Request {
    let key: Key
    fileprivate let ticket: Store.ReadTicket
    fileprivate let nonce: UUID
  }
  private var pending: Request?
  private var store: Store?
  private var lookup: Lookup?
  private var key: Key?
  private(set) var ended = false
  private(set) var requests = 0
  private(set) var coalesced = 0
  private let limit = 3

  /// The pin callback is a lookup in the caller's authorized running-app
  /// index. If there is any uncertainty it returns nil. No app is opened.
  func partial(_ text: String, at now: Double, pin: (Lookup) -> Key?) -> Request? {
    guard !ended else { return nil }
    guard let (query, _) = Lookup.namedButton(text), let identity = pin(query),
      !identity.bundle.isEmpty, WindowOwner.canTarget(identity.bundle), now.isFinite
    else {
      clear()
      return nil
    }
    if lookup != query || key != identity {
      clear()
      lookup = query
      key = identity
      store = Store(identity)
    }
    guard let store else { return nil }
    if pending != nil || store.canReuse(at: now) {
      coalesced += 1
      return nil
    }
    guard requests < limit, let ticket = store.begin(identity, at: now) else { return nil }
    requests += 1
    let r = Request(key: identity, ticket: ticket, nonce: UUID())
    pending = r
    return r
  }

  @discardableResult func complete(_ request: Request, with snapshot: Snapshot?, at now: Double)
    -> Bool
  {
    guard !ended, let store, request.nonce == pending?.nonce else { return false }
    pending = nil
    guard let snapshot else {
      store.invalidate(.gap)
      return false
    }
    let accepted = store.publish(snapshot, with: request.ticket, at: now)
    if store.stopped { cancel() }
    return accepted
  }

  private func clear() {
    pending = nil
    store?.invalidate(.stopped)
    store = nil
    key = nil
    lookup = nil
  }
  func cancel() {
    ended = true
    clear()
  }

  /// Scope events to an opaque application instance and window, not a PID.
  /// For this experiment each binding must be attached before beginning reads.
  func invalidate(_ change: Store.Change, in identity: Key) {
    guard !ended, identity == key, let store else { return }
    store.invalidate(change)
    pending = nil
    if store.stopped { cancel() }
  }

  func accessibility(_ name: String, in identity: Key) {
    let change: Store.Change
    switch name {
    case kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
      kAXMainWindowChangedNotification, kAXApplicationActivatedNotification,
      kAXApplicationDeactivatedNotification, kAXApplicationHiddenNotification,
      kAXWindowMiniaturizedNotification:
      change = .focus
    case kAXSheetCreatedNotification, kAXMenuOpenedNotification:
      change = .sheet
    case kAXTitleChangedNotification, kAXWindowCreatedNotification,
      kAXUIElementDestroyedNotification:
      change = .replaced
    case kAXValueChangedNotification:
      change = .value
    default:
      change = .structure
    }
    invalidate(change, in: identity)
  }

  func display(_ update: DisplayDamage.Decision, in identity: Key) {
    switch update {
    case .unchanged: return
    case .refresh: invalidate(.pixels, in: identity)
    case .fullRefresh: invalidate(.gap, in: identity)
    case .stop: invalidate(.revoked, in: identity)
    }
  }

  /// This does not send input. A missing result means start over from fresh
  /// evidence in the normal route, or stop entirely if consent was withdrawn.
  /// Never wait behind speculative work once the final has arrived.
  func finish(
    _ text: String, at now: Double, clock: @escaping () -> Double,
    pin: (Lookup) -> Key?, fresh: (Key) -> Snapshot?
  ) -> ContextButton<ID>? {
    guard !ended else { return nil }
    defer { cancel() }
    guard let (query, phrase) = Lookup.namedButton(text), query == lookup,
      let key, let store, let initial = pin(query), key == initial,
      let candidate = store.resolve(final: phrase, at: now)
    else { return nil }
    guard
      store.consume(
        candidate, final: phrase, live: initial, at: clock(),
        afterProbe: { clock() },
        probe: { _ in
          guard let updated = fresh(key), updated.key == key,
            let item = try? updated.uniqueButton(phrase), pin(query) == key
          else { return nil }
          return item
        })
    else { return nil }
    return candidate.button
  }
}
