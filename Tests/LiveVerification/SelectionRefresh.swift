import Foundation
import VoiceCore

/// Isolate the pause between an action receipt and the next model request.
/// Both paths use the same static, in-memory AX target and the same clock.
/// No prompts, external processes, timers for simulated AX cost or real input.
@main @MainActor private enum SelectionRefresh {
  static func main() async throws {
    let pairs = CommandLine.arguments.contains("--compare") ? 24 : 1
    print("pair,verified,scans,validations,refresh_ms")
    for pair in 1...pairs {
      for verified in (pair.isMultiple(of: 2) ? [true, false] : [false, true]) {
        let f = Fixture.reset()
        f.fieldB["AXNumberOfCharacters"] = NSNumber(value: 9)
        f.fieldB["AXSelectedTextRange"] = NSValue(range: NSRange(location: 9, length: 0))
        let scene = Desktop.scan(f.scene)
        precondition(scene.scanComplete && !scene.targets.isEmpty)
        let selection = try Desktop.execute(.key(.selectAll), scene, point: .zero)
        guard let pin = selection.pin else {
          fatalError("the editor did not acknowledge selection")
        }
        let startScans = f.controlScans
        var validations = 0
        let start = Latency.now()
        let next = try await scene.refreshForPlan(
          context: f.scene, afterSelection: verified ? pin : nil,
          validate: { current in
            validations += 1
            try await Task.detached(priority: .userInitiated) { try current.checked() }.value
          },
          read: { context in
            await Task.detached(priority: .userInitiated) { Desktop.scan(context) }.value
          })
        let elapsed = Latency.now() - start
        let scans = f.controlScans - startScans
        precondition(next.targets == scene.targets && next.window == scene.window)
        precondition(scans == (verified ? 1 : 3) && validations == (verified ? 0 : 3))
        precondition(f.events == ["AXSelectedTextRange:Editor B"])
        print("\(pair),\(verified ? 1 : 0),\(scans),\(validations),\(elapsed)")
      }
    }
    let f = Fixture.reset()
    let scene = Desktop.scan(f.scene)
    var checks = 0
    let next = try await scene.refreshForPlan(
      context: f.scene, afterSelection: nil, validate: { _ in checks += 1 },
      read: { context in
        f.button["AXTitle"] = "Changed" as NSString
        return Desktop.scan(context)
      })
    precondition(checks == 1 && scene.targets != next.targets && f.events.isEmpty)
  }
}
