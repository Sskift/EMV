import Foundation

// Isolate the observer and command-stop methods from Control's real UI,
// microphone, permission checks and workspace. The center is process-local.
final class NSRunningApplication: NSObject {
  enum Policy { case regular, accessory }
  var activationPolicy = Policy.regular
  var processIdentifier: pid_t = .max
  var isTerminated = false
  var bundleIdentifier: String? = "test.editor"
  let localizedName: String?
  init(_ name: String) { localizedName = name }
}

final class NotificationCenter {
  let local = Foundation.NotificationCenter()
  var added = 0
  var removed = 0
  var delayed: [Notification.Name: @Sendable (Notification) -> Void] = [:]
  func addObserver(
    forName name: Notification.Name, object: Any?, queue: OperationQueue?,
    using block: @escaping @Sendable (Notification) -> Void
  ) -> NSObjectProtocol {
    precondition(queue === OperationQueue.main && object == nil)
    added += 1
    delayed[name] = block
    return local.addObserver(forName: name, object: object, queue: queue, using: block)
  }
  func removeObserver(_ token: NSObjectProtocol) {
    removed += 1
    local.removeObserver(token)
  }
}

final class NSWorkspace {
  static let shared = NSWorkspace()
  static let applicationUserInfoKey = "app"
  static let didActivateApplicationNotification = Notification.Name("activated")
  static let didTerminateApplicationNotification = Notification.Name("terminated")
  let notificationCenter = NotificationCenter()
  var front = NSRunningApplication("Editor")
  var reads = 0
  var frontmostApplication: NSRunningApplication? {
    let center = notificationCenter
    precondition(center.added - center.removed == 2, "initial read must follow both subscriptions")
    reads += 1
    return front
  }
  func notification(_ app: NSRunningApplication, exit: Bool = false) -> Notification {
    Notification(
      name: exit
        ? Self.didTerminateApplicationNotification : Self.didActivateApplicationNotification,
      userInfo: [Self.applicationUserInfoKey: app])
  }
}

@MainActor class CommandFixture {
  enum Phase { case streaming, thinking, intent, confirmation, stopped }
  struct Surface {
    func clear() {}
    func dismiss() {}
  }
  var desktopTarget = ""
  var session = UUID()
  var speechTask: Task<Void, Never>?
  var observation: Task<Void, Never>?
  var pinned: Task<Void, Never>?
  var invalidated = false
  var numbered: Int?
  var overlay = Surface()
  var message = ""
  var problem = false
  var replyPanel = Surface()
  var replyPhase = Phase.intent
  var replyText = ""
  func invalidateCommand() {}
  func finishSpeech() {}
  func reply(_ text: String, _ phase: Phase) {}
}

@main enum Check {
  @MainActor static func main() {
    let workspace = NSWorkspace.shared
    let center = workspace.notificationCenter
    let editor = workspace.front
    let calculator = NSRunningApplication("Calculator")
    let control = Control()
    control.observeDesktop()
    control.observeDesktop()
    precondition(center.added == 2 && workspace.reads == 1 && control.desktopTarget == "Editor")
    let previous = center.delayed
    for round in 0..<6 {
      control.stop(silent: round.isMultiple(of: 2))
      center.local.post(workspace.notification(calculator))
      precondition(control.desktopTarget == "Calculator")
      center.local.post(workspace.notification(editor))
      precondition(control.desktopTarget == "Editor" && center.removed == 0)
    }
    let blocked = NSRunningApplication("Blocked")
    blocked.bundleIdentifier = "com.apple.SecurityAgent"
    center.local.post(workspace.notification(blocked))
    center.local.post(workspace.notification(calculator, exit: true))
    precondition(control.desktopTarget == "Editor")
    center.local.post(workspace.notification(editor, exit: true))
    precondition(control.desktopTarget.isEmpty)
    control.stopObservingDesktop()
    control.stopObservingDesktop()
    center.local.post(workspace.notification(calculator))
    precondition(center.removed == 2 && control.desktopTarget.isEmpty)
    control.observeDesktop()
    previous[NSWorkspace.didActivateApplicationNotification]?(workspace.notification(calculator))
    previous[NSWorkspace.didTerminateApplicationNotification]?(
      workspace.notification(editor, exit: true))
    precondition(control.desktopTarget == "Editor" && center.added == 4 && workspace.reads == 2)
    control.stopObservingDesktop()
    precondition(center.removed == 4 && control.desktopTarget.isEmpty)
    weak var released: Control?
    do {
      let temporary = Control()
      temporary.observeDesktop()
      released = temporary
    }
    precondition(released == nil && center.added == 6 && center.removed == 6)
    print("PASS workspace subscriptions, six command stops, stale callbacks and observer teardown")
  }
}
