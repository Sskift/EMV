import AppKit
import ApplicationServices

/// A read-only invalidation hint for one pinned window. Register at the app
/// root so focus changes, sibling sheets and edits in descendants are covered.
/// This deliberately over-invalidates on events from other windows of the same
/// instance. No title, field value, userInfo or AX reference reaches the client.
@MainActor
final class AXWindowSignal {
  private(set) var subscribed = 0
  private(set) var subscribedEvents: Set<String> = []

  /// Even complete registration cannot guarantee that an app emits events.
  /// Never use a quiet observer in place of rechecking the target at dispatch.
  var observesCoreChanges: Bool {
    Self.core.isSubset(of: subscribedEvents)
  }

  private static let core: Set<String> = [
    kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
    kAXTitleChangedNotification, kAXLayoutChangedNotification, kAXValueChangedNotification,
    kAXUIElementDestroyedNotification, kAXSheetCreatedNotification,
  ]

  // A C callback carries no retained Swift pointer. The observer itself stays
  // alive until its source and its unique entry have both been removed.
  private static var routes: [ObjectIdentifier: @MainActor (String) -> Void] = [:]
  private var attachment: Attachment?
  private var callback: (@MainActor (String) -> Void)?

  init?(
    pid: pid_t, window: AXUIElement, onChange: @escaping @MainActor (String) -> Void
  ) async {
    guard !Task.isCancelled, pid > 0, pid != getpid(), AXIsProcessTrusted(),
      let app = NSRunningApplication(processIdentifier: pid),
      app.activationPolicy == .regular, !app.isTerminated,
      WindowOwner.canTarget(app.bundleIdentifier)
    else { return nil }
    let target = Target(pid: pid, application: app, window: window)
    let job = Task.detached(priority: .utility) { target.register() }
    let result = await withTaskCancellationHandler {
      await job.value
    } onCancel: {
      job.cancel()
    }
    guard let result, !Task.isCancelled, target.isCurrent else { return nil }
    let source = AXObserverGetRunLoopSource(result.observer)
    guard CFRunLoopSourceIsValid(source) else { return nil }
    let key = ObjectIdentifier(result.observer)
    let active = Attachment(observer: result.observer, source: source)
    attachment = active
    callback = onChange
    subscribedEvents = result.events
    subscribed = result.events.count
    Self.routes[key] = { [weak self] event in
      guard let self, self.subscribedEvents.contains(event) else { return }
      guard target.isCurrent else {
        self.stop()
        return
      }
      self.callback?(event)
    }
    active.termination = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let ended = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        ended.isEqual(target.application)
      else { return }
      Task { @MainActor [weak self] in self?.stop() }
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    guard CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes),
      !Task.isCancelled, target.isCurrent
    else {
      stop()
      return nil
    }
  }

  func stop() {
    callback = nil
    subscribedEvents.removeAll()
    subscribed = 0
    attachment?.detach()
    attachment = nil
  }

  deinit {
    // ARC may release the final reference outside the main actor. Routes
    // hold self weakly, so no event can reach the client during this hop.
    if let attachment { Task { @MainActor in attachment.detach() } }
  }

  fileprivate static func deliver(_ event: String, for key: ObjectIdentifier) {
    routes[key]?(event)
  }

  @MainActor
  private final class Attachment {
    let observer: AXObserver
    let source: CFRunLoopSource
    var termination: NSObjectProtocol?

    init(observer: AXObserver, source: CFRunLoopSource) {
      self.observer = observer
      self.source = source
    }

    func detach() {
      AXWindowSignal.routes[ObjectIdentifier(observer)] = nil
      CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      if let termination { NSWorkspace.shared.notificationCenter.removeObserver(termination) }
      termination = nil
      // Releasing the AXObserver drops its registrations without a series
      // of synchronous cross-process remove calls on the main actor.
    }
  }

  // Immutable AX handles cross the worker boundary once. No run-loop source
  // is attached during registration, so callbacks cannot race registration.
  private struct Registration: @unchecked Sendable {
    let observer: AXObserver
    let events: Set<String>
  }

  private struct Target: @unchecked Sendable {
    let pid: pid_t
    let application: NSRunningApplication
    let window: AXUIElement

    var isCurrent: Bool {
      guard AXIsProcessTrusted(), !application.isTerminated,
        let live = NSRunningApplication(processIdentifier: pid), live.isEqual(application),
        live.activationPolicy == .regular, WindowOwner.canTarget(live.bundleIdentifier)
      else { return false }
      var owner: pid_t = 0
      return AXUIElementGetPid(window, &owner) == .success && owner == pid
    }

    func register() -> Registration? {
      guard !Task.isCancelled, isCurrent else { return nil }
      var role: CFTypeRef?
      guard AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .success,
        role as? String == kAXWindowRole
      else { return nil }
      let root = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(root, 0.10)
      var created: AXObserver?
      guard AXObserverCreate(pid, emvWindowSignalCallback, &created) == .success, let created
      else { return nil }
      let requested = [
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
        kAXTitleChangedNotification, kAXLayoutChangedNotification, kAXValueChangedNotification,
        kAXUIElementDestroyedNotification, kAXSheetCreatedNotification,
        kAXMainWindowChangedNotification, kAXCreatedNotification, kAXWindowCreatedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
        kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
        kAXApplicationHiddenNotification, kAXApplicationShownNotification,
        kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification,
        kAXSelectedTextChangedNotification, kAXRowCountChangedNotification,
        kAXMenuOpenedNotification, kAXMenuClosedNotification, kAXDrawerCreatedNotification,
      ]
      var accepted: Set<String> = []
      for event in requested {
        guard !Task.isCancelled, !application.isTerminated else { return nil }
        switch AXObserverAddNotification(created, root, event as CFString, nil) {
        case .success: accepted.insert(event)
        case .notificationUnsupported: continue
        default: return nil
        }
      }
      guard !accepted.isEmpty, !Task.isCancelled, isCurrent else { return nil }
      return Registration(observer: created, events: accepted)
    }
  }
}

private func emvWindowSignalCallback(
  _ observer: AXObserver, _: AXUIElement, _ notification: CFString, _: UnsafeMutableRawPointer?
) {
  // The only source installation above is on the main run loop.
  guard Thread.isMainThread else { return }
  let key = ObjectIdentifier(observer)
  let event = notification as String
  MainActor.assumeIsolated { AXWindowSignal.deliver(event, for: key) }
}
