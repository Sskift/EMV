import AppKit
import Carbon

#if EMV_OBSERVER
  import Combine
#endif

/// Short-lived accessory processes compare the same 24 ms poll with
/// and without an activation observer. No AX queries, capture, input, window
/// titles or application launches. Unknown apps are never identified.
@main private enum WatchFront {
  private static func label(_ app: NSRunningApplication?) -> String {
    switch app?.bundleIdentifier {
    case "com.apple.TextEdit": return "editor"
    case "com.apple.calculator": return "calc"
    default: return "other"
    }
  }

  private static let deadline = 8_000.0
  private static func time() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

  private static func write(_ start: Double, _ row: String) {
    let at = time() - start
    print(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), at), row)
    fflush(stdout)
  }

  @MainActor static func main() {
    let args = CommandLine.arguments
    var modes = ["poll", "notify"]
    #if EMV_OBSERVER
      modes.append("control")
    #endif
    guard args.count == 3, modes.contains(args[1]),
      let start = Double(args[2]), start.isFinite,
      (0..<3000).contains(time() - start), !IsSecureEventInputEnabled()
    else { exit(1) }
    let instance = NSApplication.shared
    instance.setActivationPolicy(.accessory)
    let workspace = NSWorkspace.shared
    let editors = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.TextEdit")
    let calculators = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.calculator")
    guard editors.count == 1, let editor = editors.first,
      calculators.count == 1, let calc = calculators.first,
      label(workspace.frontmostApplication) != "other"
    else { exit(1) }
    var keepAlive = [AnyObject]()
    #if EMV_OBSERVER
      // Subscribe only through the real controller. The sink listens to
      // its published target, not to the system notification center.
      if args[1] == "control" {
        let controller = Control()
        let names = [editor.localizedName, calc.localizedName]
        guard !names.contains(nil), names[0] != names[1] else { exit(1) }
        controller.observeDesktop()
        guard controller.desktopTarget == names[0] else { exit(1) }
        let sink = controller.$desktopTarget.dropFirst().sink { value in
          let target = value == names[0] ? "editor" : (value == names[1] ? "calc" : "other")
          write(start, "note " + target)
        }
        keepAlive.append(controller)
        keepAlive.append(sink)
      }
    #endif
    if args[1] == "notify" {
      let note = workspace.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { n in
        let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        write(start, "note " + label(app))
      }
      keepAlive.append(note)
    }
    Task.detached(priority: .userInitiated) {
      var seen = false
      while time() - start < deadline && !Task.isCancelled {
        let count = NSRunningApplication.runningApplications(
          withBundleIdentifier: "io.github.sskift.EMV"
        ).count
        if count == 2 { seen = true }
        let front = label(NSWorkspace.shared.frontmostApplication)
        let active = label([editor, calc].first(where: { $0.isActive }))
        write(start, "read \(front) \(active) \(count)")
        if count > 2 || front == "other" || IsSecureEventInputEnabled() { exit(1) }
        if seen && count == 1 { exit(0) }
        try? await Task.sleep(for: .milliseconds(24))
      }
      exit(1)
    }
    withExtendedLifetime(keepAlive) { instance.run() }
  }
}
