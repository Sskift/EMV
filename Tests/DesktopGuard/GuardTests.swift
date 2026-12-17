import Foundation
import VoiceCore

private final class Checks {
  var count = 0

  func check(_ condition: Bool, _ context: String, line: UInt = #line) {
    guard condition else { fatalError("L\(line) \(context)") }
    count += 1
  }

  func blocked(
    _ context: String, _ expected: [String] = [], contains: String? = nil,
    _ run: () throws -> Delivery
  ) throws {
    do {
      _ = try run()
      fatalError("Unexpectedly allowed \(context)")
    } catch let reason as Problem {
      if let contains { check(reason.localizedDescription.contains(contains), context) }
    } catch is CancellationError {
      check(Task.isCancelled, context)
    }
    check(Fixture.current.events == expected, context)
  }

  func type(_ value: String = "new text") throws -> Delivery {
    try Desktop.execute(.type(value), Fixture.current.scene, point: .zero)
  }

  func writing() throws {
    for missing in ["", "AXWindow", "AXTopLevelUIElement"] {
      let f = Fixture.reset()
      if !missing.isEmpty { f.fieldB[missing] = nil }
      let receipt = try type()
      check(receipt.route == "AXSelectedText" && receipt.sent != nil, "native input")
      check(f.events == ["AXSelectedText:Editor B"], "one direct write to the selected document")
    }
    let stale = Fixture.reset()
    stale.root["AXFocusedUIElement"] = stale.fieldA
    try blocked("old document's editor is still focused") { try type() }

    let changes: [(Fixture) -> Void] = [
      { $0.root["AXFocusedUIElement"] = $0.fieldA },
      { $0.root["AXFocusedWindow"] = $0.a },
      { $0.fieldB["AXWindow"] = $0.a },
      { $0.fieldB["AXTopLevelUIElement"] = $0.sheet },
      {
        $0.fieldB["AXWindow"] = nil
        $0.fieldB["AXTopLevelUIElement"] = nil
      },
      { $0.fieldB["AXEnabled"] = NSNumber(value: false) },
      { $0.fieldB["AXSubrole"] = "AXSecureTextField" as NSString },
      { $0.fieldB["AXProtectedContent"] = NSNumber(value: true) },
      { $0.fieldB["AXRole"] = "AXButton" as NSString },
      { $0.b["AXTitle"] = "Another tab" as NSString },
      { $0.secure = true }, { $0.front = false }, { $0.trusted = false },
    ]
    for (i, change) in changes.enumerated() {
      let direct = Fixture.reset()
      direct.inspectWritable = { change(direct) }
      try blocked("changed between write query and native input \(i)") { try type() }

      let unicode = Fixture.reset()
      unicode.writable = false
      unicode.afterBatch = { change(unicode) }
      try blocked("changed before Unicode chunk 2, case \(i)", ["keyDown", "keyUp"]) {
        try type(String(repeating: "A", count: 60))
      }
      check(unicode.batches.map(\.count) == [20], "stop after one whole key pair")
    }

    let unsupported = Fixture.reset()
    unsupported.settableResult = .attributeUnsupported
    let literal = String(repeating: "文", count: 19) + "🐇" + String(repeating: "x", count: 21)
    let sent = try type(literal)
    check(sent.route == "CGUnicode" && sent.sent != nil, "unsupported property fallback")
    check(unsupported.batches.count == 3, "split by Unicode scalar")
    check(
      unsupported.batches.map { String(decoding: $0, as: UTF16.self) }.joined() == literal,
      "preserve surrogate pairs and content")
    let busy = Fixture.reset()
    busy.settableResult = .cannotComplete
    try blocked("unknown write capability") { try type() }
    let timeout = Fixture.reset()
    timeout.writeResult = .cannotComplete
    try blocked("ambiguous native write is never repeated", ["AXSelectedText:Editor B"]) {
      try type()
    }
  }

  func clicks() throws {
    for label in ["Close", "关闭", "關閉", "×", "Fermer", "Schließen"] {
      let f = Fixture.reset()
      f.button["AXTitle"] = label as NSString
      let old = Desktop.scan(f.scene)
      guard let target = old.targets.first(where: { $0.name == label }) else {
        fatalError("missing regular button")
      }
      f.button["AXSubrole"] = "AXCloseButton" as NSString
      f.button["AXChildren"] = [AXUIElement("nested", role: "AXButton")] as NSArray
      let new = Desktop.scan(old)
      check(
        !new.targets.contains { $0.name == label || $0.name == "nested" },
        "exclude window-close control and descendants \(label)")
      try blocked("cached numbered close \(label)", contains: "关闭窗口") {
        try Desktop.execute(.click(target.id), old, point: .zero)
      }
    }
    let changes: [(Fixture) -> Void] = [
      { $0.button["AXSubrole"] = "AXCloseButton" as NSString },
      { $0.button["AXWindow"] = $0.a },
      { $0.button["AXEnabled"] = NSNumber(value: false) },
      { $0.button["AXPosition"] = NSValue(point: CGPoint(x: 210, y: 200)) },
      { $0.button["AXProtectedContent"] = NSNumber(value: true) },
      { $0.button["AXTitle"] = "Different" as NSString },
      { $0.b["AXTitle"] = "Other tab" as NSString },
      { $0.root["AXFocusedWindow"] = $0.a },
      { $0.front = false }, { $0.trusted = false },
    ]
    for (i, change) in changes.enumerated() {
      for physical in [false, true] {
        let f = Fixture.reset()
        let scene = Desktop.scan(f.scene)
        if physical {
          f.button.actions = []
          f.inspectHit = { change(f) }
        } else {
          f.inspectActions = { change(f) }
        }
        try blocked("target changed during action discovery or hit-test \(i)") {
          try Desktop.execute(.click(1), scene, point: .zero)
        }
      }
    }
    let live = Fixture.reset()
    let scene = Desktop.scan(live.scene)
    check(try Desktop.execute(.click(1), scene, point: .zero).route == "AXPress", "native press")
    check(live.events == ["AXPress:Next"], "one native press")
    live.events = []
    live.button.actions = []
    check(
      try Desktop.execute(.click(1), scene, point: .zero).route == "CGEvent",
      "verified mouse fallback")
    check(live.events == ["leftMouseDown", "leftMouseUp"], "whole mouse pair")
    live.events = []
    live.hit = live.fieldA
    try blocked("occluded target") { try Desktop.execute(.click(1), scene, point: .zero) }
    live.writeResult = .cannotComplete
    try blocked("uncertain input focus is not retried", ["AXFocused:Editor B"]) {
      try Desktop.execute(.click(2), scene, point: .zero)
    }
    live.events = []
    live.b["AXTitle"] = "changed" as NSString
    let stale = Desktop.scan(scene)
    check(stale.targets.isEmpty && stale.window == nil && stale.refs.isEmpty, "no stale snapshot")
    try blocked("changed document before scroll") {
      try Desktop.execute(.scroll(100), scene, point: .zero)
    }
    try blocked("changed document before shortcut") {
      try Desktop.execute(.key(.copy), scene, point: .zero)
    }
  }

  func cancellation() async throws {
    for mode in 0..<4 {
      try await Task {
        let f = Fixture.reset()
        let scene = Desktop.scan(f.scene)
        let cancel = {
          withUnsafeCurrentTask { $0?.cancel() }
          return
        }
        switch mode {
        case 0: f.inspectWritable = cancel
        case 1:
          f.writable = false
          f.afterBatch = cancel
        case 2: f.inspectActions = cancel
        default:
          f.button.actions = []
          f.inspectHit = cancel
        }
        try self.blocked(
          "cancelled before emission \(mode)", mode == 1 ? ["keyDown", "keyUp"] : []
        ) {
          if mode < 2 { return try self.type(String(repeating: "t", count: 43)) }
          return try Desktop.execute(.click(1), scene, point: .zero)
        }
      }.value
    }
  }
}

@main
private enum GuardTests {
  static func main() async throws {
    let cases = Checks()
    try cases.writing()
    try cases.clicks()
    try await cases.cancellation()
    print("PASS \(cases.count) desktop guard checks using simulated macOS interfaces only")
  }
}
