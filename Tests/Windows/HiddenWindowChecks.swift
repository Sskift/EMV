import AppKit
import VoiceCore

/// Three never-shown NSWindows in this process. No external AX lookup, event
/// posting, screen access, real application discovery or permission requests.
@MainActor
enum HiddenWindowChecks {
  static func run() async throws {
    guard
      NSApplication.shared.activationPolicy() == .prohibited
        || NSApplication.shared.setActivationPolicy(.prohibited)
    else {
      print("SKIP hidden AppKit windows: test host could not suppress activation")
      return
    }
    let fixtures = Fixtures()
    defer { fixtures.cleanUp() }
    let driver = LocalWindows(fixtures: fixtures)
    let state = try driver.snapshot(driver.owner)
    let one = try state.actionWindow(title: "Document A", foreground: false)
    let ambiguous = try? state.actionWindow(title: "Document B", foreground: false)
    precondition(one == ObjectIdentifier(fixtures.windows[0]) && ambiguous == nil)
    precondition(
      state.items.allSatisfy(\.closable) && fixtures.windows.allSatisfy { !$0.isVisible })

    func plan() throws -> WindowPlan<ObjectIdentifier> {
      guard
        case .window(.closeAll, let name?, nil) =
          RequestRouter.classify("现在把我的 Example 窗口都关掉。")
      else { throw Problem("Expected local close-all intent") }
      return try WindowPlan.prepare(.closeAll, app: name, title: nil, frontPID: nil, using: driver)
    }
    let stale = try plan()
    precondition(stale.requiresConfirmation && stale.count == 3)
    let denied = try? await stale.execute(confirmed: false, using: driver)
    precondition(denied == nil && fixtures.closed.isEmpty)
    fixtures.windows[1].title = "Updated"
    let changed = try? await stale.execute(confirmed: true, using: driver)
    precondition(changed == nil && fixtures.closed.isEmpty)
    let ready = try plan()
    let receipt = try await ready.execute(confirmed: true, using: driver)
    precondition(receipt.success && receipt.completed == 3 && receipt.sent != nil)
    precondition(fixtures.closed == fixtures.windows.map(ObjectIdentifier.init))
    let repeated = try? await ready.execute(confirmed: true, using: driver)
    precondition(repeated == nil && fixtures.closed.count == 3)
    print(
      "PASS AppKit duplicate names, denial, stale titles, 3 local close receipts and replay rejection"
    )
  }
}

@MainActor private final class Fixtures: NSObject, NSWindowDelegate {
  private(set) var windows: [NSWindow] = []
  private(set) var closed: [ObjectIdentifier] = []
  override init() {
    super.init()
    windows = ["Document A", "Document B", "Document B"].map { title in
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 180),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.title = title
      window.delegate = self
      precondition(!window.isVisible)
      return window
    }
  }

  func windowWillClose(_ note: Notification) {
    guard let window = note.object as? NSWindow, windows.contains(where: { $0 === window }) else {
      preconditionFailure("Unexpected close sender")
    }
    closed.append(ObjectIdentifier(window))
  }

  var remaining: [NSWindow] { windows.filter { !closed.contains(ObjectIdentifier($0)) } }

  func cleanUp() {
    for window in remaining { window.close() }
  }
}

/// The production plan executes off the main actor. Only this test driver's
/// own AppKit data needs to be read and mutated on the main thread.
private struct LocalWindows: WindowDriver {
  typealias ID = ObjectIdentifier
  fileprivate let fixtures: Fixtures
  let owner = WindowOwner(
    pid: 1_000_000, name: "Example", bundle: "example.test", url: nil, launch: nil)
  var running: [WindowOwner] { [owner] }
  var front: pid_t? { nil }
  func isCurrent(_ target: WindowOwner) -> Bool { target == owner }
  func installed(named name: String) throws -> WindowOwner? { nil }
  func activate(_ target: WindowOwner, markSent: () throws -> Void) async throws -> pid_t {
    throw Problem("Activation not supported")
  }
  private func local<T>(_ perform: @MainActor () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try MainActor.assumeIsolated { try perform() } }
    return try DispatchQueue.main.sync { try perform() }
  }
  func snapshot(_ target: WindowOwner) throws -> WindowSnapshot<ID> {
    precondition(isCurrent(target))
    return local {
      let windows = fixtures.remaining.map { window in
        precondition(!window.isVisible)
        return ManagedWindow(
          id: ObjectIdentifier(window), title: window.title, frame: window.frame,
          minimized: window.isMiniaturized, fullscreen: window.styleMask.contains(.fullScreen),
          closable: window.standardWindowButton(.closeButton) != nil)
      }
      return WindowSnapshot(items: windows, focused: nil)
    }
  }
  func send(
    _ kind: WindowOperation, to item: ManagedWindow<ID>, in target: WindowOwner,
    markSent: () throws -> Void
  ) throws {
    try local {
      guard kind == .closeAll, isCurrent(target),
        let window = fixtures.remaining.first(where: { ObjectIdentifier($0) == item.id }),
        window.title == item.title, !window.isVisible
      else { throw Problem("Invalid local fixture") }
      try markSent()
      window.performClose(nil)
    }
  }
}
