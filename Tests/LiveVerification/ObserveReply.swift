import AppKit
import CoreGraphics

// Metadata only. Never request the window's name, content, or a screen image.
let identifier = "io.github.sskift.EMV"
let path = NSHomeDirectory() + "/Applications/EMV.app"
func installed() -> [NSRunningApplication] {
  NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
    $0.bundleURL?.path == path && !$0.isTerminated
  }
}
let initial = Set(installed().map(\.processIdentifier))
let layer = NSWindow.Level.statusBar.rawValue - 1
let start = ProcessInfo.processInfo.systemUptime
var observed: Set<pid_t> = []
var active = 0
var last = ""
var changes = 0
var samples = 0
var withPanel = 0
print("ready", initial.count, "layer", layer)
fflush(stdout)
while ProcessInfo.processInfo.systemUptime - start < 20 {
  let visible =
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []).filter { ($0[kCGWindowLayer as String] as? Int) == layer }
  let possible = Set(visible.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 })
  let others = possible.subtracting(initial).compactMap {
    NSRunningApplication(processIdentifier: $0)
  }.filter { $0.bundleIdentifier == identifier && $0.bundleURL?.path == path }
  let apps = installed().filter { !initial.contains($0.processIdentifier) } + others
  let ids = Set(apps.map(\.processIdentifier))
  if !observed.isEmpty && ids.isEmpty
    && observed.allSatisfy({ NSRunningApplication(processIdentifier: $0) == nil })
  {
    break
  }
  observed.formUnion(ids)
  if !ids.isEmpty {
    samples += 1
    if apps.contains(where: { $0.isActive }) { active += 1 }
    autoreleasepool {
      let list =
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
      let rects = list.compactMap { row -> String? in
        guard let pid = row[kCGWindowOwnerPID as String] as? Int32, ids.contains(pid),
          row[kCGWindowLayer as String] as? Int == layer,
          let b = row[kCGWindowBounds as String] as? [String: Any], let w = b["Width"] as? Int,
          let h = b["Height"] as? Int, w > 200, h > 80
        else { return nil }
        return "\(w)x\(h)"
      }.sorted().joined(separator: ",")
      if !rects.isEmpty { withPanel += 1 }
      if rects != last {
        changes += 1
        print(
          "seconds", String(format: "%.3f", ProcessInfo.processInfo.systemUptime - start), "panel",
          rects.isEmpty ? "off" : rects)
        fflush(stdout)
        last = rects
      }
    }
  }
  RunLoop.current.run(until: Date().addingTimeInterval(0.025))
}
print(
  "diagnostic count", observed.count, "polls", samples, "with panel", withPanel, "foreground polls",
  active, "changes", changes)
