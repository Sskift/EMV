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

  func selecting() async throws {
    let range = "AXSelectedTextRange"
    let count = "AXNumberOfCharacters"
    let one = ["AXSelectedTextRange:Editor B"]
    let shortcut = ["keyDown", "keyUp"]
    check(
      Delivery.SelectionResult.verified.confirmed
        && Delivery.SelectionResult.alreadySelected.confirmed
        && !Delivery.SelectionResult.shortcutOnly.confirmed
        && !Delivery.SelectionResult.empty.confirmed,
      "only a confirmed nonempty selection can advance model history")
    func fixture(_ n: Int = 9, _ location: Int = 9, _ length: Int = 0) -> Fixture {
      let f = Fixture.reset()
      f.fieldB[count] = NSNumber(value: n)
      f.fieldB[range] = NSValue(range: NSRange(location: location, length: length))
      f.inspectRead = { keys in
        precondition(!keys.contains("AXValue") && !keys.contains("AXSelectedText"))
      }
      return f
    }
    func select(_ f: Fixture) throws -> Delivery {
      try Desktop.execute(.key(.selectAll), f.scene, point: .zero)
    }
    for role in ["AXTextField", "AXSearchField", "AXTextArea"] {
      let f = fixture(8, 1, 2)
      f.fieldB["AXRole"] = role as NSString
      let result = try select(f)
      check(result.selection == .verified && result.sent != nil, "native selection \(role)")
      check(
        f.events == one
          && (f.fieldB[range] as? NSValue)?.rangeValue == NSRange(location: 0, length: 8),
        "one full range write")
      let already = try select(f)
      check(
        already.selection == .alreadySelected && already.sent == nil && f.events == one,
        "no fake dispatch for existing selection")
    }
    let blank = fixture(0, 0, 0)
    let empty = try select(blank)
    check(
      empty.selection == .empty && empty.sent == nil && empty.pin == nil && blank.events.isEmpty,
      "empty field")
    for mode in 0..<5 {
      let f = fixture()
      switch mode {
      case 0: f.fieldB[range] = nil
      case 1: f.fieldB[count] = nil
      case 2: f.writable = false
      case 3: f.settableResult = .attributeUnsupported
      default: f.root["AXFocusedUIElement"] = f.button
      }
      let result = try select(f)
      check(
        f.events == shortcut && result.selection == .shortcutOnly && result.sent != nil
          && result.pin == nil,
        "only absent range or non-editor uses shortcut \(mode)")
    }
    for mode in 0..<18 {
      let f = fixture()
      switch mode {
      case 0: f.fieldB["AXSubrole"] = "AXSecureTextField" as NSString
      case 1: f.fieldB["AXProtectedContent"] = NSNumber(value: true)
      case 2: f.fieldB[range] = f.errorField
      case 3: f.fieldB[count] = NSNumber(value: -1)
      case 4: f.fieldB[count] = NSNumber(value: true)
      case 5: f.fieldB[count] = NSNumber(value: 2.5)
      case 6: f.fieldB[range] = NSValue(point: CGPoint.zero)
      case 7: f.fieldB[range] = NSValue(range: NSRange(location: Int.max, length: 1))
      case 8: f.fieldB[range] = NSValue(range: NSRange(location: 1, length: Int.max))
      case 9: f.fieldB[count] = NSNumber(value: NSNotFound)
      case 10: f.settableResult = .cannotComplete
      case 11:
        f.fieldB[range] = nil
        f.fieldB[count] = NSNumber(value: -5)
      case 12:
        f.fieldB[count] = nil
        f.fieldB[range] = NSValue(point: .zero)
      case 13: f.fieldB["AXProtectedContent"] = "false" as NSString
      case 14: f.fieldB["AXEnabled"] = "true" as NSString
      case 15: f.fieldB["AXFocused"] = kCFBooleanFalse
      case 16: f.fieldB["AXSubrole"] = NSNumber(value: 1)
      default: f.fieldB["AXEnabled"] = NSNumber(value: false)
      }
      try blocked("invalid selection metadata \(mode)") { try select(f) }
    }
    let changes: [(Fixture) -> Void] = [
      { $0.root["AXFocusedUIElement"] = $0.fieldA },
      { $0.fieldB["AXSubrole"] = "AXSecureTextField" as NSString },
      { $0.fieldB["AXWindow"] = $0.a }, { $0.fieldB["AXTopLevelUIElement"] = $0.sheet },
      { $0.fieldB["AXRole"] = "AXSearchField" as NSString },
      { $0.fieldB[count] = NSNumber(value: 10) },
      { $0.fieldB[range] = NSValue(range: NSRange(location: 0, length: 2)) },
      { $0.b["AXTitle"] = "changed" as NSString }, { $0.fieldB.pid -= 1 },
      { $0.secure = true }, { $0.trusted = false }, { $0.front = false },
      { $0.instance += 1 }, { $0.ended = true },
    ]
    for (i, change) in changes.enumerated() {
      let f = fixture()
      f.inspectWritable = { [unowned f] in change(f) }
      try blocked("selection changed before write \(i)") { try select(f) }
      let g = fixture()
      g.onSelectionWrite = { [unowned g] selected in
        g.fieldB[range] = NSValue(range: selected)
        change(g)
      }
      try blocked("selection changed after write \(i)", one, contains: "未能核实选区") {
        try select(g)
      }
    }
    let ignored = fixture()
    ignored.onSelectionWrite = { _ in }
    try blocked("ignored selection", one, contains: "未能核实选区") { try select(ignored) }
    let timeout = fixture()
    timeout.writeResult = .cannotComplete
    try blocked("never retry a range write", one, contains: "没有重复") { try select(timeout) }
    for mode in 0..<10 {
      let f = fixture(9, mode == 8 ? 0 : 9, mode == 8 ? 9 : 0)
      if mode == 9 {
        f.fieldB[count] = NSNumber(value: 0)
        f.fieldB[range] = NSValue(range: .init())
      }
      f.writable = mode != 0 && mode != 1
      var round = 0
      f.onSelectionRead = { [unowned f] in
        round += 1
        guard round == ((mode == 6 || mode == 7) ? 4 : 2) else { return }
        switch mode {
        case 0, 2: f.fieldB["AXSubrole"] = "AXSecureTextField" as NSString
        case 1, 3: f.fieldB["AXProtectedContent"] = kCFBooleanTrue
        case 4: f.fieldB["AXEnabled"] = kCFBooleanFalse
        case 5: f.trusted = false
        case 6, 8: f.fieldB[range] = NSValue(range: NSRange(location: 9, length: 0))
        default: f.fieldB[count] = NSNumber(value: 10)
        }
      }
      try blocked(
        "selection changed in final metadata batch \(mode)", (6...7).contains(mode) ? one : []
      ) {
        try select(f)
      }
    }
    // The first read establishes a binding. A preflight and an independent
    // readback bracket the (potentially slow) sheet check with editor reads.
    for readAt in [2, 4] {
      let transitions: [(Fixture) -> Void] = [
        { f in
          let other = AXUIElement("Other", role: "AXTextArea")
          other["AXWindow"] = f.b
          f.root["AXFocusedUIElement"] = other
        },
        { $0.root["AXFocusedWindow"] = $0.a },
        { $0.b["AXTitle"] = "Other" as NSString },
        { $0.b["AXSheets"] = [$0.sheet] as NSArray },
        { $0.b["AXProtectedContent"] = kCFBooleanTrue },
        { $0.secure = true }, { $0.instance += 1 }, { $0.trusted = false },
        { $0.fieldB.pid -= 1 },
      ]
      for (i, change) in transitions.enumerated() {
        let f = fixture()
        var round = 0
        f.onSelectionRead = { [unowned f] in
          round += 1
          if round == readAt { change(f) }
        }
        try blocked("binding changed in editor batch \(readAt)/\(i)", readAt == 2 ? [] : one) {
          try select(f)
        }
      }
    }
    for missing in [count, range, "both"] {
      for stable in [false, true] {
        let f = fixture()
        if missing != range { f.fieldB[count] = nil }
        if missing != count { f.fieldB[range] = nil }
        f.root["AXMainWindow"] = f.b
        if stable {
          f.root["AXFocusedWindow"] = nil
          let receipt = try select(f)
          check(receipt.selection == .shortcutOnly && f.events == shortcut, "main only \(missing)")
        } else {
          var n = 0
          f.onSelectionRead = { [unowned f] in
            n += 1
            if n == 2 { f.root["AXFocusedWindow"] = nil }
          }
          try blocked("focus must not downgrade to main \(missing)") { try select(f) }
        }
      }
    }
    let measured = fixture()
    var reads = 0
    var beforeWrite = 0
    measured.inspectRead = { keys in
      precondition(!keys.contains("AXValue") && !keys.contains("AXSelectedText"))
      reads += 1
    }
    measured.onSelectionWrite = { [unowned measured] value in
      beforeWrite = reads
      measured.fieldB[range] = NSValue(range: value)
    }
    let observed = try select(measured)
    check(observed.selection == .verified && measured.events == one, "one verified AX write")
    check(beforeWrite <= 9 && reads <= 14, "bounded editor reads for a simple text area")
    for before in [true, false] {
      try await Task {
        let f = fixture()
        func cancel() { withUnsafeCurrentTask { $0?.cancel() } }
        if before { f.inspectWritable = cancel } else { f.onSelectionWrite = { _ in cancel() } }
        try self.blocked("selection cancellation", before ? [] : one) { try select(f) }
      }.value
    }
  }

  func afterSelection() throws {
    let range = "AXSelectedTextRange"
    let length = "AXNumberOfCharacters"
    let one = ["AXSelectedTextRange:Editor B"]
    func anchor() throws -> (Fixture, Delivery.SelectionPin) {
      let f = Fixture.reset()
      f.fieldB[length] = NSNumber(value: 9)
      f.fieldB[range] = NSValue(range: NSRange(location: 9, length: 0))
      f.inspectRead = { keys in
        precondition(!keys.contains("AXValue") && !keys.contains("AXSelectedText"))
      }
      let result = try Desktop.execute(.key(.selectAll), f.scene, point: .zero)
      guard let pin = result.pin else { fatalError("verified selection needs a binding") }
      return (f, pin)
    }
    for i in 0..<6 {
      let (f, pin) = try anchor()
      var next = f.scene
      switch i {
      case 0: next.pid -= 1
      case 1: next.window = f.a
      case 2: next.scannedTitle = "another tab"
      case 3: next.blockingSheet = true
      case 4: next.bundle = "another.app"
      default: f.ended = true
      }
      try blocked("cannot plan on a different surface \(i)", one) {
        try pin.checkRefresh(from: f.scene, to: next)
        return Delivery("unexpected")
      }
    }
    for action in [Action.type("OK"), .key(.copy)] {
      for i in 0..<12 {
        let (f, pin) = try anchor()
        try pin.checkRefresh(from: f.scene, to: f.scene)
        switch i {
        case 0:
          _ = try Desktop.execute(action, f.scene, point: .zero, afterSelection: pin)
          let expected = action == .key(.copy) ? ["keyDown", "keyUp"] : ["AXSelectedText:Editor B"]
          check(f.events == one + expected, "confirmed selection can advance")
          continue
        case 1: f.instance += 1
        case 2: f.fieldB[range] = NSValue(range: NSRange(location: 1, length: 8))
        case 3:
          f.fieldB[length] = NSNumber(value: 10)
          f.fieldB[range] = NSValue(range: NSRange(location: 0, length: 10))
        case 4: f.fieldB["AXRole"] = "AXSearchField" as NSString
        case 5: f.fieldB["AXSubrole"] = "AXSecureTextField" as NSString
        case 6: f.fieldB[range] = nil
        case 7: f.fieldB[length] = nil
        case 8: f.b["AXSheets"] = [f.sheet] as NSArray
        case 9: f.root["AXFocusedUIElement"] = f.button
        case 10: f.b["AXTitle"] = "another tab" as NSString
        default:
          let other = AXUIElement("Identical metadata", role: "AXTextArea")
          other.attributes = f.fieldB.attributes
          f.root["AXFocusedUIElement"] = other
        }
        try blocked("model/approval gap must not redirect selection \(i)", one) {
          try Desktop.execute(action, f.scene, point: .zero, afterSelection: pin)
        }
      }
    }
    let (changed, prior) = try anchor()
    changed.inspectWritable = { [unowned changed] in
      changed.fieldB[range] = NSValue(range: NSRange(location: 9, length: 0))
    }
    try blocked("selection collapsed while checking native input", one) {
      try Desktop.execute(.type("OK"), changed.scene, point: .zero, afterSelection: prior)
    }
    let (unicode, pin) = try anchor()
    unicode.writable = false
    unicode.afterBatch = { [unowned unicode] in
      unicode.fieldB[range] = NSValue(range: NSRange(location: 20, length: 0))
      unicode.fieldB[length] = NSNumber(value: 20)
    }
    let literal = String(repeating: "A", count: 23)
    let receipt = try Desktop.execute(
      .type(literal), unicode.scene, point: .zero, afterSelection: pin)
    check(
      receipt.route == "CGUnicode" && unicode.batches.map(\.count) == [20, 3],
      "only the first chunk replaces the verified selection")
  }

  func resolvedWindows() throws {
    let messages = [
      "目标应用已退出", "桌面控制已关闭", "辅助功能权限", "前台应用已变化", "前台应用已变化",
      "未能核实目标窗口", "控件属性读取失败", "目标窗口已切换", "控件树读取失败", "已达扫描上限",
    ]
    for (index, message) in messages.enumerated() {
      let f = Fixture.reset()
      let app = NSRunningApplication()
      var context = f.scene
      switch index {
      case 0: f.ended = true
      case 1: break
      case 2: f.trusted = false
      case 3: f.front = false
      case 4: f.instance += 1
      case 7: context.window = f.a
      default:
        context.window = nil
        if index == 6 { context.scanIssue = .attributes }
        if index == 8 { context.scanIssue = .structure }
        if index == 9 { context.scanIssue = .budget }
      }
      try blocked("resolution error \(index)", contains: message) {
        try context.verifyResolvedWindow(f.b, owner: app, drive: true, enabled: index != 1)
        return Delivery("unexpected")
      }
    }
    let f = Fixture.reset()
    let app = NSRunningApplication()
    try f.scene.verifyResolvedWindow(f.b, owner: app, drive: true, enabled: true)
    f.front = false
    try f.scene.verifyResolvedWindow(f.b, owner: app, drive: false, enabled: false)
    check(f.events.isEmpty, "preview may resolve a background target without invoking it")
  }

  func writing() throws {
    let invalid: [(Fixture) -> Void] = [
      { $0.fieldB["AXWindow"] = "bad" as NSString },
      { $0.fieldB["AXTopLevelUIElement"] = "bad" as NSString },
      { $0.fieldB["AXFocused"] = kCFBooleanFalse },
      { $0.fieldB["AXSubrole"] = "AXSheet" as NSString },
      { $0.fieldB["AXSubrole"] = NSNumber(value: 3) },
      { $0.fieldB["AXProtectedContent"] = "false" as NSString },
      { $0.fieldB["AXEnabled"] = "yes" as NSString },
      { $0.fieldB["AXHidden"] = kCFBooleanTrue },
      { $0.fieldB["AXVisible"] = kCFBooleanFalse },
      { $0.b["AXSubrole"] = NSNumber(value: 1) },
      { $0.b["AXHidden"] = kCFBooleanTrue },
      { $0.b["AXVisible"] = kCFBooleanFalse },
      { $0.b["AXProtectedContent"] = kCFBooleanTrue },
      { $0.b["AXSheets"] = [$0.sheet] as NSArray },
      { $0.fieldB["AXEnabled"] = kCFBooleanFalse },
      { $0.fieldB["AXSubrole"] = "AXSecureTextField" as NSString },
      { $0.fieldB["AXProtectedContent"] = kCFBooleanTrue },
      { $0.trusted = false }, { $0.instance += 1 }, { $0.secure = true },
    ]
    for (index, change) in invalid.enumerated() {
      for action in [Action.key(.selectAll), .type("test")] {
        for when in [1, 2] {
          let f = Fixture.reset()
          f.fieldB["AXNumberOfCharacters"] = NSNumber(value: 9)
          f.fieldB["AXSelectedTextRange"] = NSValue(range: NSRange(location: 9, length: 0))
          var n = 0
          f.inspectRead = { [unowned f] keys in
            precondition(!keys.contains("AXValue") && !keys.contains("AXSelectedText"))
            guard keys.contains("AXSheets") else { return }
            n += 1
            if n == when { change(f) }
          }
          try blocked("input metadata changed during window check \(index)/\(when)") {
            try Desktop.execute(action, f.scene, point: .zero)
          }
        }
      }
    }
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

  func windowAuthority() throws {
    let changes: [(Fixture) -> Void] = [
      { $0.fieldB["AXTopLevelUIElement"] = $0.sheet },
      { $0.fieldB["AXWindow"] = $0.a },
      { $0.fieldB["AXTopLevelUIElement"] = $0.errorField },
      { $0.root["AXFocusedUIElement"] = $0.sheet },
      { $0.root["AXFocusedUIElement"] = $0.fieldA },
      { $0.root["AXFocusedUIElement"] = $0.errorField },
      {
        $0.root["AXFocusedWindow"] = nil
        $0.root["AXMainWindow"] = $0.b
        $0.root["AXFocusedUIElement"] = $0.fieldA
      },
      {
        $0.root["AXFocusedWindow"] = nil
        $0.root["AXMainWindow"] = $0.b
        $0.root["AXFocusedUIElement"] = nil
      },
      { $0.b["AXModal"] = NSNumber(value: true) },
      { $0.b["AXMinimized"] = NSNumber(value: true) },
      { $0.b["AXSubrole"] = "AXDialog" as NSString },
      { $0.b["AXSubrole"] = "AXSystemDialog" as NSString },
      { $0.b["AXSheets"] = [$0.sheet] as NSArray },
      { $0.b["AXChildren"] = [$0.button, $0.fieldB, $0.sheet] as NSArray },
      { $0.b["AXSheets"] = $0.errorField },
      { $0.b.batchFailure = true },
      { $0.fieldB.batchFailure = true },
    ]
    for (i, change) in changes.enumerated() {
      let f = Fixture.reset()
      let scene = Desktop.scan(f.scene)
      change(f)
      for action in [Action.key(.selectAll), .click(1), .scroll(120), .type("Hello")] {
        try blocked("reject sheet, uncertain or conflicting owner \(i), \(action)") {
          try Desktop.execute(action, scene, point: .zero)
        }
      }
    }
    let controlChanges: [(Fixture) -> Void] = [
      { $0.button["AXTopLevelUIElement"] = $0.sheet },
      { $0.button["AXTopLevelUIElement"] = $0.a },
      {
        $0.button["AXTopLevelUIElement"] = $0.b
        $0.button["AXWindow"] = $0.a
      },
      {
        $0.button["AXTopLevelUIElement"] = $0.a
        $0.button["AXWindow"] = nil
      },
      { $0.button["AXWindow"] = nil },
      { $0.button["AXTopLevelUIElement"] = $0.errorField },
      { $0.fieldB["AXTopLevelUIElement"] = $0.sheet },
    ]
    for (i, change) in controlChanges.enumerated() {
      for physical in [false, true] {
        let f = Fixture.reset()
        let scene = Desktop.scan(f.scene)
        if physical {
          f.button.actions = []
          f.inspectHit = { change(f) }
        } else {
          f.inspectActions = { change(f) }
        }
        try blocked("button or focus owner changed before dispatch \(i)") {
          try Desktop.execute(.click(1), scene, point: .zero)
        }
      }
    }
    let sheet = Fixture.reset()
    sheet.b["AXChildren"] = [sheet.button, sheet.sheet] as NSArray
    let overlay = Desktop.scan(sheet.scene)
    check(
      overlay.targets.isEmpty && !overlay.scanComplete, "do not expose sheet or parent controls")
    try blocked("sheet visible in AXChildren only") {
      try Desktop.execute(.key(.copy), overlay, point: .zero)
    }
    for budget in [0.0, 145.0] {
      let fixture = Fixture.reset()
      var context = fixture.scene
      context.requiredTitle = nil
      fixture.b["AXTitle"] = fixture.errorField
      let failedPin = Desktop.scan(context, budget: budget)
      fixture.b["AXTitle"] = "new document" as NSString
      try blocked("a failed title read cannot act on the next document") {
        try Desktop.execute(.key(.copy), failedPin, point: .zero)
      }
      let captured = Desktop.scan(context, budget: budget)
      let ocr = captured.windowOnly()
      check(
        ocr.scannedTitle == "new document"
          && ocr.directChildren == [fixture.button, fixture.fieldB],
        "keep the document and child scope when discarding labels")
      check(
        ocr.targets.isEmpty && ocr.refs.isEmpty && ocr.checkedStates.isEmpty
          && ocr.numberedSelection == nil && !ocr.scanComplete, "OCR retains no control labels")
      try ocr.checked()
      fixture.b["AXTitle"] = fixture.errorField
      try blocked("title timeout when checking OCR") {
        try ocr.checked()
        return Delivery("unexpected")
      }
      fixture.b["AXTitle"] = "changed tab" as NSString
      try blocked("changed title at OCR time", contains: "文档") {
        try ocr.windowOnly(frame: ocr.rect).checked()
        return Delivery("unexpected")
      }
      fixture.b["AXTitle"] = "new document" as NSString
      fixture.b["AXChildren"] = [fixture.button, fixture.sheet, fixture.fieldB] as NSArray
      try blocked("attached sheet appeared before recognition", contains: "对话框") {
        try ocr.checked()
        return Delivery("unexpected")
      }
      let during = Desktop.scan(context, budget: budget)
      check(during.blockingSheet, "AXSheets unsupported, detect existing sheet in direct children")
      for action in [Action.key(.selectAll), .scroll(45), .type("Hello")] {
        try blocked("existing sheet on initial read") {
          try Desktop.execute(action, during, point: .zero)
        }
      }
      try blocked("existing sheet before the OCR scope was copied") {
        try during.windowOnly().checked()
        return Delivery("unexpected")
      }
    }
    for mode in 0..<6 {
      let f = Fixture.reset()
      switch mode {
      case 0: f.b["AXSheets"] = f.errorField
      case 1: f.button["AXModal"] = NSNumber(value: true)
      case 2: f.button["AXSubrole"] = "AXDialog" as NSString
      case 3: f.button.batchFailure = true
      case 4: f.b["AXSheets"] = [f.sheet] as NSArray
      default:
        f.b["AXSheets"] = [] as NSArray
        f.b["AXChildren"] = [f.fieldB, f.sheet] as NSArray
      }
      let scene = Desktop.scan(f.scene, budget: 0)
      try blocked("reject unsafe shortcut pin \(mode)") {
        try Desktop.execute(.key(.selectAll), scene, point: .zero)
      }
    }
    let unsupported = Fixture.reset()
    unsupported.b["AXTitle"] = unsupported.errorField
    unsupported.fieldError = .attributeUnsupported
    var noTitle = unsupported.scene
    noTitle.requiredTitle = nil
    let untitled = Desktop.scan(noTitle, budget: 0)
    _ = try Desktop.execute(.key(.copy), untitled, point: .zero)
    check(unsupported.events == ["keyDown", "keyUp"], "untitled window may remain untitled")
    unsupported.events = []
    unsupported.b["AXTitle"] = "new document" as NSString
    try blocked("a new title appeared", contains: "文档") {
      try Desktop.execute(.key(.copy), untitled, point: .zero)
    }
    let fast = Fixture.reset()
    let shallow = Desktop.scan(fast.scene, budget: 0)
    fast.b["AXChildren"] = [fast.sheet, fast.button, fast.fieldB] as NSArray
    try blocked("new sheet on key-only path", contains: "对话框") {
      try Desktop.execute(.key(.copy), shallow, point: .zero)
    }
    fast.b["AXChildren"] =
      [fast.button, fast.fieldB, AXUIElement("Hint", role: "AXGroup")] as NSArray
    _ = try Desktop.execute(.key(.copy), shallow, point: .zero)
    check(fast.events == ["keyDown", "keyUp"], "ordinary additions to a changing UI")
    fast.root["AXFocusedWindow"] = fast.a
    fast.a["AXTitle"] = "B" as NSString
    for budget in [0.0, 145.0] {
      let other = Desktop.scan(shallow, budget: budget)
      check(other.window == nil && other.targets.isEmpty, "same-title window cannot replace a pin")
    }
    let secure = Fixture.reset()
    secure.secure = true
    try blocked("secure input active") {
      try Desktop.execute(.key(.copy), secure.scene, point: .zero)
    }
    for mode in 0...3 {
      let f = Fixture.reset()
      f.button["AXWindow"] = nil
      f.button["AXTopLevelUIElement"] = f.b
      f.b["AXSheets"] = f.errorField
      f.fieldError = .attributeUnsupported
      switch mode {
      case 0: f.root["AXFocusedUIElement"] = nil
      case 1: f.root["AXFocusedUIElement"] = f.b
      case 2:
        f.root["AXFocusedWindow"] = nil
        f.root["AXMainWindow"] = f.b
      default: f.fieldB["AXTopLevelUIElement"] = nil
      }
      let scene = Desktop.scan(f.scene)
      _ = try Desktop.execute(.click(1), scene, point: .zero)
      _ = try Desktop.execute(.key(.selectAll), scene, point: .zero)
      _ = try Desktop.execute(.scroll(40), scene, point: .zero)
      check(f.events == ["AXPress:Next", "keyDown", "keyUp", "scroll"], "valid ownership \(mode)")
    }
  }

  func truncation() throws {
    func controls(
      _ count: Int, duplicate: Bool = false, groups: Bool = false,
      first: String = "继续", last: String? = nil
    ) -> Fixture {
      let f = Fixture.reset()
      f.b["AXSize"] = NSValue(size: CGSize(width: 2048, height: 1600))
      let nodes = (1...count).map { i -> AXUIElement in
        let primary = i == 1 || (i == count && duplicate)
        let label = primary ? first : i == count ? (last ?? "项目\(i)") : "项目\(i)"
        let node = AXUIElement(label, role: primary || !groups ? "AXButton" : "AXGroup")
        node["AXWindow"] = f.b
        node["AXSize"] = NSValue(size: CGSize(width: 40, height: 24))
        node["AXPosition"] = NSValue(point: CGPoint(x: 20 + (i % 40) * 49, y: 30 + (i / 40) * 31))
        return node
      }
      f.b["AXChildren"] = nodes as NSArray
      f.hit = nodes.first
      return f
    }
    let calculator = "com.apple.calculator"
    for (bundle, first, last, request) in [
      (calculator, "Point", "Decimal", "点击小数点"),
      (calculator, "Decimal", "小数点", "点击小数点"),
      (calculator, "Add", "加号", "点击加号"),
      (calculator, "7", "数字7", "点击数字七"),
      ("fixture", "Show Sidebar", "显示侧边栏", "点击显示侧边栏"),
    ] {
      let f = controls(161, first: first, last: last)
      var context = f.scene
      context.bundle = bundle
      var scene = Desktop.scan(context, budget: 2_000)
      let action = try LocalizedButton.resolve(request, bundle: bundle, targets: scene.targets)
      check(!scene.scanComplete && action == .click(1), "apparent unique match for \(request)")
      try blocked("hidden alias \(last) of \(first)", contains: "编号") {
        try Desktop.execute(action!, scene, point: .zero)
      }
      scene.numberedSelection = 1
      _ = try Desktop.execute(.click(1), scene, point: .zero)
      check(f.events == ["AXPress:\(first)"], "explicit number still identifies \(first)")
    }
    let seven = Target(1, "数字7", "AXButton", .zero)
    check(
      LocalizedButton.verificationTokens(for: seven, bundle: calculator) == ["7", "数字7", "数字七"],
      "all aliases sharing a keypad digit are indexed together")
    for physical in [false, true] {
      let f = Fixture.reset()
      var original = Desktop.scan(f.scene)
      let second = AXUIElement("Next", role: "AXButton")
      second["AXWindow"] = f.b
      let append = { f.b["AXChildren"] = [f.button, f.fieldB, second] as NSArray }
      if physical {
        f.button.actions = []
        f.inspectHit = append
      } else {
        f.inspectActions = append
      }
      check(original.scanComplete, "late duplicate starts from a complete tree")
      try blocked("new button appended after planning", contains: "控件列表") {
        try Desktop.execute(.click(1), original, point: .zero)
      }
      f.inspectHit = nil
      f.inspectActions = nil
      original.numberedSelection = 1
      _ = try Desktop.execute(.click(1), original, point: .zero)
      check(
        f.events == (physical ? ["leftMouseDown", "leftMouseUp"] : ["AXPress:Next"]),
        "number can still identify the original button")
      f.events = []
      f.b["AXChildren"] = [second, f.fieldB] as NSArray
      try blocked("detached original must not be replaced by its namesake", contains: "编号") {
        try Desktop.execute(.click(1), original, point: .zero)
      }
    }
    for (bundle, count) in [(calculator, 2), ("fixture", 161)] {
      let f = controls(count, first: "Point", last: "Decimal")
      var context = f.scene
      context.bundle = bundle
      let scene = Desktop.scan(context, budget: 2_000)
      let action = try Router.route("点击「Point」", in: scene.targets)
      check(action == .click(1), "literal title selects Point")
      _ = try Desktop.execute(action!, scene, point: .zero)
      check(f.events == ["AXPress:Point"], "preserve complete trees and non-keypad routing")
    }
    for count in [2, 160, 161, 750] {
      let f = controls(count, duplicate: true)
      let scene = Desktop.scan(f.scene, budget: 2_000)
      check(scene.scanComplete == (count <= 160), "control cap \(count)")
      check(scene.scanIssue == (count <= 160 ? nil : .budget), "classify control cap")
      check(scene.scannedTitle == "B", "capture title locally")
      try blocked("duplicate at index \(count)", contains: "同名") {
        guard let action = try Router.route("点击继续", in: scene.targets) else {
          fatalError("missing route")
        }
        return try Desktop.execute(action, scene, point: .zero)
      }
      var numbered = scene
      numbered.numberedSelection = 1
      try blocked("number does not authorize another button", contains: "编号") {
        try Desktop.execute(.click(2), numbered, point: .zero)
      }
      _ = try Desktop.execute(.click(1), numbered, point: .zero)
      check(f.events == ["AXPress:继续"], "explicit number binds only selected control")
      f.events = []
      let again = Desktop.scan(numbered, budget: 0)
      check(
        again.numberedSelection == nil && !again.scanComplete && again.scannedTitle == "B"
          && again.targets.isEmpty, "window-only scan cannot retain a numbered selection")
      _ = try Desktop.execute(.key(.copy), again, point: .zero)
      check(f.events == ["keyDown", "keyUp"], "window-only shortcut")
    }
    for count in [161, 750, 951, 1_801] {
      let f = controls(count, groups: count > 161)
      var scene = Desktop.scan(f.scene, budget: 2_000)
      check(!scene.scanComplete, "partial tree at \(count) nodes")
      check(scene.scanIssue == .budget, "node and queue caps are scanning limits")
      if count > 1_800 {
        try blocked("still truncated after bounded verification", contains: "编号") {
          try Desktop.execute(.click(1), scene, point: .zero)
        }
        scene.numberedSelection = 1
      }
      _ = try Desktop.execute(.click(1), scene, point: .zero)
      check(f.events == ["AXPress:继续"], "safe large-window click \(count)")
    }
    let hidden = controls(161)
    var children = hidden.b["AXChildren"] as! [AXUIElement]
    children.insert(hidden.sheet, at: 161)
    hidden.b["AXChildren"] = children as NSArray
    var partialScope = Desktop.scan(hidden.scene, budget: 2_000)
    check(
      !partialScope.scanComplete && partialScope.uncheckedChildren.contains(hidden.sheet),
      "unvisited direct children do not count as known")
    partialScope.numberedSelection = 1
    try blocked("a sheet was beyond the candidate cap", contains: "对话框") {
      try Desktop.execute(.click(1), partialScope, point: .zero)
    }
    try blocked("retain unknown children through the OCR scope", contains: "对话框") {
      try partialScope.windowOnly().checked()
      return Delivery("unexpected")
    }
    let beyond = controls(951, duplicate: true, groups: true)
    let sparse = Desktop.scan(beyond.scene, budget: 2_000)
    try blocked("duplicate beyond queue cap", contains: "同名") {
      try Desktop.execute(.click(1), sparse, point: .zero)
    }
    let fault = Fixture.reset()
    fault.fieldB.batchFailure = true
    fault.root["AXFocusedUIElement"] = fault.b
    let partial = Desktop.scan(fault.scene)
    check(!partial.scanComplete, "unread subtree")
    try blocked("read failure persisted", contains: "编号") {
      try Desktop.execute(.click(1), partial, point: .zero)
    }
    fault.fieldB.batchFailure = false
    _ = try Desktop.execute(.click(1), partial, point: .zero)
    check(fault.events == ["AXPress:Next"], "recovered read verifies same node")
    fault.events = []
    let replacement = AXUIElement("Next", role: "AXButton")
    replacement["AXWindow"] = fault.b
    fault.b["AXChildren"] = [replacement] as NSArray
    try blocked("same label and geometry, new AX identity") {
      try Desktop.execute(.click(1), partial, point: .zero)
    }
    let broken = Fixture.reset()
    broken.fieldB["AXChildren"] = broken.errorField
    let incomplete = Desktop.scan(broken.scene)
    check(!incomplete.scanComplete, "per-attribute timeouts count as missing data")
    try blocked("AXChildren read timed out", contains: "编号") {
      try Desktop.execute(.click(1), incomplete, point: .zero)
    }
    broken.fieldError = .noValue
    check(Desktop.scan(broken.scene).scanComplete, "optional absent AXChildren is a valid leaf")
    let numbered = Fixture.reset()
    var bare = numbered.scene
    bare.requiredTitle = nil
    var original = Desktop.scan(bare)
    let pinned = Desktop.scan(bare, budget: 0)
    numbered.b["AXTitle"] = "Different tab" as NSString
    try blocked("foreground control moved to another tab", contains: "文档") {
      try Desktop.execute(.click(1), original, point: .zero)
    }
    try blocked("foreground shortcut moved to another tab", contains: "文档") {
      try Desktop.execute(.key(.selectAll), pinned, point: .zero)
    }
    original.numberedSelection = 1
    try blocked("numbered document changed", contains: "文档") {
      try Desktop.execute(.click(1), original, point: .zero)
    }
  }

  func numberedHitTesting() throws {
    func sample(editable: Bool = false) -> (
      f: Fixture, scene: Scene, outer: AXUIElement, group: AXUIElement, icon: AXUIElement,
      text: AXUIElement
    ) {
      let f = Fixture.reset()
      let outer = AXUIElement("Panel", role: "AXGroup")
      let group = AXUIElement("Row", role: "AXGroup")
      let image = AXUIElement("Icon", role: "AXImage")
      let text = AXUIElement("Label", role: "AXStaticText")
      let decoration = AXUIElement("Content", role: "AXGroup")
      for child in [image, text, decoration] { child.actions = [] }
      decoration["AXChildren"] = [image, text] as NSArray
      if editable { f.button["AXRole"] = "AXTextField" as NSString }
      f.button["AXChildren"] = [decoration] as NSArray
      group["AXChildren"] = [f.button] as NSArray
      outer["AXChildren"] = [group] as NSArray
      f.b["AXChildren"] = [outer] as NSArray
      f.root["AXFocusedUIElement"] = f.b
      var scene = Desktop.scan(f.scene)
      scene.numberedSelection = 1
      return (f, scene, outer, group, image, text)
    }
    for mode in 0..<5 {
      let s = sample(editable: mode == 3)
      let f = s.f
      if mode == 1 { f.hit = s.icon }
      if mode == 2 { f.hit = s.text }
      if mode == 4 { f.button.actions = [] }
      _ = try Desktop.execute(.click(1), s.scene, point: .zero)
      let events =
        mode == 4
        ? ["leftMouseDown", "leftMouseUp"] : [mode == 3 ? "AXFocused:Next" : "AXPress:Next"]
      check(f.events == events, "invoke the numbered target itself \(mode)")
      check(f.hitPoints == [s.scene.targets[0].center], "one hit at the displayed center \(mode)")
    }
    let ordinary = sample()
    var named = ordinary.scene
    named.numberedSelection = nil
    ordinary.f.hit = nil
    _ = try Desktop.execute(.click(1), named, point: .zero)
    check(
      ordinary.f.events == ["AXPress:Next"] && ordinary.f.hitPoints.isEmpty,
      "native named buttons keep their fast path")

    // Even a direct window child must still be the same visible control.
    for mode in 0..<5 {
      let f = Fixture.reset()
      var scene = Desktop.scan(f.scene)
      scene.numberedSelection = 1
      switch mode {
      case 0: f.button["AXModal"] = NSNumber(value: true)
      case 1: f.button["AXSubrole"] = "AXDialog" as NSString
      case 2: f.button.pid = Fixture.pid - 1
      case 3: f.hit = f.fieldB
      default:
        f.button["AXPosition"] = NSValue(point: CGPoint(x: 20, y: 20))
        f.button["AXSize"] = NSValue(size: CGSize(width: 80, height: 30))
      }
      try blocked("changed direct child with identical center \(mode)", contains: "编号") {
        try Desktop.execute(.click(1), scene, point: .zero)
      }
    }

    // Preserve the old AX object, label, window, coordinates and even the
    // old AXParent. Only the live parent's list exposes this replacement.
    for mode in 0..<5 {
      let s = sample()
      let copy = AXUIElement("Next", role: "AXButton")
      copy["AXWindow"] = s.f.b
      switch mode {
      case 0: s.f.hit = copy
      case 1:
        s.group["AXChildren"] = [copy] as NSArray
        s.f.hit = copy
      case 2: s.group["AXChildren"] = [copy] as NSArray
      case 3: s.outer["AXChildren"] = [copy] as NSArray
      default: s.f.b["AXChildren"] = [copy] as NSArray
      }
      try blocked("overlay or replacement at depth \(mode)", contains: "编号") {
        try Desktop.execute(.click(1), s.scene, point: .zero)
      }
    }
    for mode in 0..<16 {
      let s = sample()
      let f = s.f
      f.hit = s.icon
      switch mode {
      case 0: f.hit = nil
      case 1: s.icon.pid = Fixture.pid - 1
      case 2: s.icon["AXWindow"] = f.a
      case 3: s.icon["AXTopLevelUIElement"] = f.sheet
      case 4: s.icon.actions = ["AXPress"]
      case 5: s.icon["AXRole"] = "AXLink" as NSString
      case 6: s.icon["AXProtectedContent"] = NSNumber(value: true)
      case 7: s.group["AXModal"] = NSNumber(value: true)
      case 8: s.outer.batchFailure = true
      case 9: s.icon["AXParent"] = f.button
      case 10: s.group["AXParent"] = nil
      case 11: s.group["AXParent"] = s.group
      case 12: f.button.actions = []  // physical clicks still require a direct hit
      case 13: s.group.pid = 0
      case 14: s.group["AXRole"] = "AXWindow" as NSString
      default: s.group["AXChildren"] = f.errorField
      }
      try blocked("uncertain hit or unsafe ancestry \(mode)", contains: "编号") {
        try Desktop.execute(.click(1), s.scene, point: .zero)
      }
    }
    for mode in 0..<6 {
      let s = sample(editable: mode == 1)
      let f = s.f
      if mode == 2 { f.button.actions = [] }
      f.inspectHit = {
        switch mode {
        case 3: f.front = false
        case 4: f.secure = true
        case 5: f.button["AXPosition"] = NSValue(point: CGPoint(x: 55, y: 20))
        default: f.button["AXTitle"] = "Delete" as NSString
        }
      }
      try blocked("target changed during a numbered hit test \(mode)") {
        try Desktop.execute(.click(1), s.scene, point: .zero)
      }
    }
  }

  func unnamedNumbers() throws {
    func fixture() -> Fixture {
      let f = Fixture.reset()
      f.button["AXTitle"] = "" as NSString
      f.button["AXHidden"] = kCFBooleanFalse
      f.button["AXVisible"] = kCFBooleanTrue
      return f
    }
    func displayed(_ f: Fixture) -> Scene {
      var view = Desktop.numberedScene(Desktop.scan(f.scene))
      check(view.targets.map(\.name) == ["Editor B", ""], "named targets retain priority")
      check(view.isUnnamedNumber(2) && view.refs[2] === f.button, "bound original empty button")
      view.numberedSelection = 2
      return view
    }
    let plain = fixture()
    let ordinary = Desktop.scan(plain.scene)
    check(
      ordinary.targets.map(\.name) == ["Editor B"] && ordinary.unnamedButtons.isEmpty
        && plain.hitPoints.isEmpty, "automatic discovery never includes unnamed buttons")
    let valid = displayed(plain)
    check(valid.windowOnly().unnamedButtons.isEmpty, "window pins cannot inherit badge authority")
    let rescanned = Desktop.scan(valid)
    check(
      rescanned.targets == ordinary.targets && rescanned.unnamedButtons.isEmpty
        && rescanned.numberedSelection == nil, "subsequent ordinary scans discard badges")
    let sent = try Desktop.execute(.click(2), valid, point: .zero)
    check(
      sent.route == "AXPress" && plain.events == ["AXPress:Next"] && plain.hitPoints.count == 2,
      "one native press after two hit tests")
    let sole = fixture()
    sole.button["AXTitle"] = nil
    sole.b["AXChildren"] = [sole.button] as NSArray
    sole.root["AXFocusedUIElement"] = sole.b
    let initial = Desktop.scan(sole.scene)
    check(initial.targets.isEmpty, "no named controls")
    let overlay = Desktop.numberedScene(initial)
    check(overlay.isUnnamedNumber(1) && overlay.targets.count == 1, "sole unnamed button")
    try blocked("display does not by itself authorize a click") {
      try Desktop.execute(.click(1), overlay, point: .zero)
    }
    let invalid: [(Fixture) -> Void] = [
      { $0.button.actions = [] }, { $0.button.actions = ["AXShowMenu"] },
      { $0.button["AXEnabled"] = kCFBooleanFalse }, { $0.button["AXEnabled"] = nil },
      { $0.button["AXHidden"] = kCFBooleanTrue }, { $0.button["AXVisible"] = kCFBooleanFalse },
      { $0.button["AXHidden"] = $0.errorField }, { $0.button["AXVisible"] = "yes" as NSString },
      { $0.button["AXProtectedContent"] = kCFBooleanTrue },
      { $0.button["AXModal"] = kCFBooleanTrue }, { $0.button["AXTitle"] = " " as NSString },
      { $0.button["AXSubrole"] = "AXCloseButton" as NSString },
      { $0.button["AXSubrole"] = "AXMinimizeButton" as NSString },
      { $0.button["AXSubrole"] = "AXZoomButton" as NSString },
      { $0.b["AXCloseButton"] = $0.button }, { $0.b["AXMinimizeButton"] = $0.button },
      { $0.b["AXZoomButton"] = $0.button }, { $0.b["AXFullScreenButton"] = $0.button },
      { $0.b["AXCloseButton"] = $0.errorField },
      { $0.button["AXRole"] = "AXSecureTextField" as NSString },
      { $0.button["AXRole"] = "AXLink" as NSString },
      { $0.button["AXDescription"] = NSNumber(value: 1) },
      { $0.button["AXPlaceholderValue"] = $0.errorField },
      { $0.button["AXHelp"] = "删除" as NSString },
      { $0.button["AXTitle"] = "Next" as NSString },
      { $0.button["AXWindow"] = $0.a }, { $0.button["AXTopLevelUIElement"] = $0.sheet },
      { $0.button["AXTopLevelUIElement"] = "bad" as NSString },
      { $0.button["AXChildren"] = "bad" as NSString }, { $0.button["AXParent"] = $0.a },
      { $0.button["AXChildren"] = $0.errorField }, { $0.button.pid = Fixture.pid - 1 },
      { $0.b["AXTitle"] = "Doc C" as NSString }, { $0.root["AXFocusedWindow"] = $0.a },
      { $0.b["AXSheets"] = [$0.sheet] as NSArray }, { $0.hit = nil }, { $0.hit = $0.fieldB },
      { $0.trusted = false }, { $0.secure = true }, { $0.front = false }, { $0.ended = true },
      { $0.frontBundle = "new" }, { $0.button.batchFailure = true },
    ]
    for (i, mutate) in invalid.enumerated() {
      let before = fixture()
      let context = Desktop.scan(before.scene)
      mutate(before)
      let numbers = Desktop.numberedScene(context)
      check(
        numbers.unnamedButtons.isEmpty && numbers.targets.allSatisfy { !$0.name.isEmpty }
          && before.events.isEmpty, "ineligible at discovery \(i)")
      let f = fixture()
      let old = displayed(f)
      mutate(f)
      try blocked("unsafe after approval \(i)") {
        try Desktop.execute(.click(2), old, point: .zero)
      }
    }
    for i in 0..<10 {
      let f = fixture()
      var scene = displayed(f)
      switch i {
      case 0: scene.numberedSelection = 1
      case 1: scene.unnamedButtons = [:]
      case 2: scene.captured -= 10_000
      case 3: scene.captured = .nan
      case 4: f.button["AXParent"] = f.a
      case 5: f.button["AXPosition"] = NSValue(point: CGPoint(x: 11, y: 20))
      case 6: f.inspectHit = { f.button.actions = [] }
      case 7: f.inspectActions = { f.button["AXTitle"] = "Now named" as NSString }
      case 8: f.b["AXChildren"] = [f.fieldB] as NSArray
      default:
        let replacement = AXUIElement("", role: "AXButton")
        replacement["AXWindow"] = f.b
        f.b["AXChildren"] = [replacement, f.fieldB] as NSArray
        scene.refs[2] = replacement
        f.hit = replacement
      }
      try blocked("identity, expiry or action changed \(i)") {
        try Desktop.execute(.click(2), scene, point: .zero)
      }
    }
    let failed = fixture()
    let attempt = displayed(failed)
    failed.pressResult = .cannotComplete
    try blocked("no blind click after uncertain native press", ["AXPress:Next"]) {
      try Desktop.execute(.click(2), attempt, point: .zero)
    }
    for i in 0...3 {
      let f = fixture()
      let icon = AXUIElement("", role: "AXImage")
      icon.actions = []
      let parent = AXUIElement("", role: "AXGroup")
      f.button["AXChildren"] = [icon] as NSArray
      parent["AXChildren"] = [f.button] as NSArray
      f.b["AXChildren"] = [parent, f.fieldB] as NSArray
      f.hit = icon
      let view = displayed(f)
      switch i {
      case 0:
        _ = try Desktop.execute(.click(2), view, point: .zero)
        check(f.events == ["AXPress:Next"], "noninteractive icon inside an attached button")
        continue
      case 1: parent["AXHidden"] = kCFBooleanTrue
      case 2: icon["AXVisible"] = kCFBooleanFalse
      default: icon.actions = ["AXPress"]
      }
      try blocked("changed visibility or actionable child \(i)") {
        try Desktop.execute(.click(2), view, point: .zero)
      }
    }
    let unpinned = fixture()
    for change: (inout Scene) -> Void in [
      { $0.window = nil }, { $0.window = unpinned.a }, { $0.requiredTitle = nil },
      { $0.scannedTitle = "other" }, { $0.blockingSheet = true }, { $0.numberedSelection = 2 },
    ] {
      var prior = unpinned.scene
      change(&prior)
      check(Desktop.numberedScene(prior).targets.isEmpty, "do not widen an untrusted scope")
    }
  }

  func activationNumbers() async throws {
    func fixture(_ first: AXError = .noValue) -> Fixture {
      let f = Fixture.reset()
      f.b["AXChildren"] = [f.button] as NSArray
      f.root["AXFocusedUIElement"] = f.b
      f.button["AXTitle"] = "" as NSString
      f.inspectHit = {
        f.hitStatus = f.hitPoints.count == 1 ? first : .success
        f.hit = f.hitPoints.count == 1 ? nil : f.button
      }
      return f
    }
    let ready = fixture()
    ready.inspectHit = nil
    let ordinary = await Desktop.numbersAfterActivation(ready.scene)
    check(ordinary.isUnnamedNumber(1) && ready.hitPoints.count == 1, "success has no second probe")
    let foreground = fixture()
    let normal = Desktop.numberedScene(foreground.scene)
    check(normal.targets.isEmpty && foreground.hitPoints.count == 1, "no retry when already active")
    for transient in [AXError.noValue, .cannotComplete] {
      let f = fixture(transient)
      let result = await Desktop.numbersAfterActivation(f.scene)
      check(result.isUnnamedNumber(1) && result.refs[1] === f.button, "recover original binding")
      check(result.numberedSelection == nil && f.events.isEmpty, "display cannot issue input")
      check(f.hitPoints.count == 2 && f.hitPoints[0] == f.hitPoints[1], "same location only")
      try blocked("no implicit click") { try Desktop.execute(.click(1), result, point: .zero) }
    }
    for status in [
      AXError.success, .failure, .illegalArgument, .invalidUIElement,
      .apiDisabled, .attributeUnsupported, .notImplemented,
    ] {
      let f = fixture(status)
      let result = await Desktop.numbersAfterActivation(f.scene)
      check(
        result.targets.isEmpty && f.hitPoints.count == 1 && f.events.isEmpty,
        "no retry for nil reply with status \(status)")
    }
    for status in [AXError.success, .noValue, .cannotComplete] {
      let f = fixture(status)
      f.inspectHit = {
        f.hitStatus = status
        f.hit = f.fieldB
      }
      let result = await Desktop.numbersAfterActivation(f.scene)
      check(result.targets.isEmpty && f.hitPoints.count == 1, "another element is not a miss")
    }
    let named = fixture()
    named.b["AXChildren"] = [named.button, named.fieldB] as NSArray
    let partial = await Desktop.numbersAfterActivation(named.scene)
    check(
      partial.targets.map(\.name) == ["Editor B"] && named.hitPoints.count == 1,
      "existing badge suppresses retry")
    let incomplete = fixture()
    let bad = AXUIElement("Truncated", role: "AXGroup")
    bad["AXChildren"] = incomplete.errorField
    incomplete.b["AXChildren"] = [incomplete.button, bad] as NSArray
    let gap = await Desktop.numbersAfterActivation(incomplete.scene)
    check(gap.targets.isEmpty && incomplete.hitPoints.count == 1, "incomplete tree fails closed")
    let withChrome = fixture()
    let titleControl = AXUIElement("", role: "AXButton")
    titleControl["AXSubrole"] = "AXMinimizeButton" as NSString
    withChrome.b["AXChildren"] = [titleControl, withChrome.button] as NSArray
    let eligible = await Desktop.numbersAfterActivation(withChrome.scene)
    check(
      eligible.isUnnamedNumber(1) && eligible.refs[1] === withChrome.button,
      "window title controls never count as unnamed buttons")
    for duplicate in [true, false] {
      let f = fixture()
      let second = duplicate ? f.button : AXUIElement("", role: "AXButton")
      second["AXWindow"] = f.b
      f.b["AXChildren"] = [f.button, second] as NSArray
      f.inspectHit = {
        f.hitStatus = .noValue
        f.hit = nil
      }
      let failed = await Desktop.numbersAfterActivation(f.scene)
      check(
        failed.targets.isEmpty && f.hitPoints.count == (duplicate ? 1 : 2),
        "ambiguous parent or multiple misses cannot authorize a retry")
    }
    for i in 0...3 {
      let f = fixture()
      let parent = AXUIElement("Container", role: "AXGroup")
      parent["AXChildren"] = [f.button] as NSArray
      f.b["AXChildren"] = [parent] as NSArray
      let base = f.inspectHit!
      f.inspectHit = {
        base()
        guard f.hitPoints.count == 1 else { return }
        switch i {
        case 1: parent["AXChildren"] = [] as NSArray
        case 2: f.b["AXChildren"] = [] as NSArray
        case 3: f.button["AXParent"] = AXUIElement("Another", role: "AXGroup")
        default: break
        }
      }
      let nested = await Desktop.numbersAfterActivation(f.scene)
      check(
        nested.isUnnamedNumber(1) == (i == 0) && f.hitPoints.count == (i == 0 ? 2 : 1),
        "only the original attached parent survives \(i)")
    }
    let twice = fixture()
    twice.inspectHit = {
      twice.hit = nil
      twice.hitStatus = .noValue
    }
    let missed = await Desktop.numbersAfterActivation(twice.scene)
    check(
      missed.targets.isEmpty && twice.hitPoints.count == 2, "stop after one additional hit test")
    let mutations: [(Fixture) -> Void] = [
      { $0.hit = $0.fieldB }, { $0.front = false }, { $0.instance += 1 }, { $0.ended = true },
      { $0.trusted = false }, { $0.secure = true }, { $0.frontBundle = "other" },
      { $0.root["AXFocusedWindow"] = $0.a }, { $0.b["AXTitle"] = "Different" as NSString },
      { $0.b["AXSheets"] = [$0.sheet] as NSArray }, { $0.button["AXModal"] = kCFBooleanTrue },
      { $0.button["AXHidden"] = kCFBooleanTrue }, { $0.button["AXEnabled"] = kCFBooleanFalse },
      { $0.button["AXProtectedContent"] = kCFBooleanTrue },
      { $0.button["AXTitle"] = "X" as NSString },
      { $0.button["AXParent"] = $0.a }, { $0.button.pid -= 1 }, { $0.button.actions = [] },
      { $0.button["AXSize"] = NSValue(size: CGSize(width: 90, height: 30)) },
      { $0.b["AXChildren"] = [AXUIElement("", role: "AXButton")] as NSArray },
    ]
    for (index, mutate) in mutations.enumerated() {
      for when in [1, 2] {
        let f = fixture()
        let ordinary = f.inspectHit!
        f.inspectHit = {
          ordinary()
          if f.hitPoints.count == when { mutate(f) }
        }
        let stopped = await Desktop.numbersAfterActivation(f.scene)
        check(
          stopped.targets.isEmpty && f.events.isEmpty && f.hitPoints.count == when,
          "scope changed at probe \(when), case \(index)")
      }
    }
    for when in [1, 2] {
      let slow = fixture()
      let first = slow.inspectHit!
      slow.inspectHit = {
        first()
        if slow.hitPoints.count == when { Thread.sleep(forTimeInterval: 0.245) }
      }
      let expired = await Desktop.numbersAfterActivation(slow.scene)
      check(expired.targets.isEmpty && slow.hitPoints.count == when, "discard late result \(when)")
    }
    await Task {
      let f = fixture()
      f.inspectActions = { withUnsafeCurrentTask { $0?.cancel() } }
      let cancelled = await Desktop.numbersAfterActivation(f.scene)
      self.check(
        cancelled.targets.isEmpty && f.hitPoints.count == 1 && f.events.isEmpty,
        "cancellation during validation")
    }.value
  }

  func partialKeypad() async throws {
    let bundle = "com.apple.calculator"
    let location = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    func sample() -> (Fixture, AXUIElement, [AXUIElement], AXUIElement, AXUIElement) {
      let f = Fixture.reset()
      f.frontBundle = bundle
      f.frontLocation = location
      f.root["AXFocusedUIElement"] = f.b
      let toolbar = AXUIElement("tools", role: "AXToolbar")
      let side = AXUIElement("Show Sidebar", role: "AXButton")
      let mode = AXUIElement("Mode", role: "AXButton")
      side["AXSubrole"] = f.errorField
      mode["AXSubrole"] = f.errorField
      toolbar["AXChildren"] = [side, mode] as NSArray
      let pad = AXUIElement("CalculatorKeypadView", role: "AXGroup")
      let input = AXUIElement("", role: "AXScrollArea")
      input["AXIdentifier"] = "StandardInputView" as NSString
      let keys = ((0...9).map(String.init) + ["Add", "Equals", "Delete", "Clear"]).map { name in
        let key = AXUIElement(name, role: "AXButton")
        key["AXWindow"] = f.b
        return key
      }
      pad["AXChildren"] = ([input] + keys) as NSArray
      f.b["AXChildren"] = [pad, toolbar] as NSArray
      f.hit = keys[11]
      return (f, pad, keys, side, mode)
    }
    func scan() -> Scene {
      var context = Fixture.current.scene
      context.bundle = bundle
      return Desktop.scan(context)
    }
    func select(_ scene: Scene, _ key: String = "Equals") throws -> Delivery {
      guard let id = scene.targets.first(where: { $0.name == key })?.id else {
        throw Problem("Missing key")
      }
      return try Desktop.execute(.click(id), scene, point: .zero)
    }
    // Start with the previous result visible, without ever reading its value.
    let phrase = "点击数字七，然后点击加号，再点击数字五，再点击等号"
    for duplicate in [false, true] {
      let (f, _, keys, _, _) = sample()
      var context = f.scene
      context.bundle = bundle
      var first = Desktop.scan(context, activatedCalculator: NSRunningApplication())
      guard let id = first.targets.first(where: { $0.name == "7" })?.id else {
        fatalError("missing first key")
      }
      if duplicate {
        first.calculatorRead?.groups[f.b] = [keys[7]]
      } else {
        first.calculatorRead?.groups.removeAll()
      }
      try blocked("ambiguous keypad binding", contains: "原键盘") {
        _ = try first.bindFirstKey(id)
        return Delivery("unexpected")
      }
    }
    // Even a complete second read must not drop the first key's binding.
    enum FirstPress: CaseIterable {
      case ready, restored, readyNoPress, noPress, noReceipt, replacedOwner, spoof, secure, revoked
      case hidden, invisible, disabled, covered, moved, otherPad, corruptPad, duplicateParent
    }
    for change in FirstPress.allCases {
      let (f, pad, keys, side, mode) = sample()
      let ready = change == .ready || change == .readyNoPress
      if ready {
        side["AXSubrole"] = nil
        mode["AXSubrole"] = nil
      } else {
        keys[3]["AXHelp"] = f.errorField
      }
      f.hit = keys[7]
      var context = f.scene
      context.bundle = bundle
      var first = Desktop.scan(context, activatedCalculator: NSRunningApplication())
      guard let plan = try ExplicitSequence.parse(phrase, bundle: bundle, in: first.targets),
        plan.boundKeypad, let action = try plan.action(at: 0, in: first.targets, checked: [:]),
        case .click(let id) = action
      else { fatalError("missing first key") }
      try plan.preflight(in: first.targets, checked: [:])
      try TargetCheck.verify(Step(action), text: plan.steps[0].command, targets: first.targets)
      let next = try first.bindFirstKey(id)
      check(
        first.scanComplete == ready && first.calculatorRead?.firstKey == keys[7]
          && next.calculatorLock?.pad == pad, "activate original keypad \(change)")
      keys[3]["AXHelp"] = nil
      side["AXSubrole"] = nil
      mode["AXSubrole"] = nil
      switch change {
      case .ready, .restored:
        let result = try Desktop.execute(action, first, point: .zero)
        check(result.route == "AXPress" && f.events == ["AXPress:7"], "one first key \(change)")
        check(
          f.controlScans == (ready ? 1 : 2) && f.hitPoints.count == 1, "no extra scan \(change)")
        continue
      case .readyNoPress, .noPress: keys[7].actions = []
      case .noReceipt: f.pressResult = .cannotComplete
      case .replacedOwner: f.instance += 1
      case .spoof: f.frontLocation = URL(fileURLWithPath: "/tmp/Calculator.app")
      case .secure: f.secure = true
      case .revoked: f.trusted = false
      case .hidden: keys[7]["AXHidden"] = kCFBooleanTrue
      case .invisible: keys[7]["AXVisible"] = kCFBooleanFalse
      case .disabled: keys[7]["AXEnabled"] = kCFBooleanFalse
      case .covered: f.hit = keys[1]
      case .moved: keys[7]["AXPosition"] = NSValue(point: CGPoint(x: 100, y: 100))
      case .otherPad:
        let other = AXUIElement("Replacement", role: "AXGroup")
        other["AXChildren"] = pad["AXChildren"]
      case .corruptPad: keys[2]["AXTitle"] = "Other" as NSString
      case .duplicateParent: first.calculatorRead?.groups[f.b] = [keys[7]]
      }
      try blocked("unsafe first key \(change)", change == .noReceipt ? ["AXPress:7"] : []) {
        try Desktop.execute(action, first, point: .zero)
      }
    }
    // The focus request was already sent and verified. This stage only
    // reads; never retry a switch, key or a timed-out dispatch.
    enum Loss: CaseIterable {
      case clean, focus, batch, role, title, lostMain, noFocus, noValue, deniedFocus, malformed
      case otherFocus, noActivation, noTitle, noFrame, invalid, denied, generic, roleAndTitle
      case titleConflict, changedName, wrongRole, subrole, rootChange, geometry, noList, newWindow
      case replaced, otherPID, terminated, lostFront, revoked, secure, sheet, minimized, wrongField
      case persistent, late, newOwnerAfter, otherWindowAfter, deniedAfter, boardChanged, noFullPad
    }
    for loss in Loss.allCases {
      let (f, pad, keys, _, _) = sample()
      let previous = AXUIElement("", role: "AXScrollArea")
      previous["AXIdentifier"] = "StandardResultView" as NSString
      pad["AXChildren"] = ([previous] + (pad["AXChildren"] as! [AXUIElement])) as NSArray
      f.root["AXWindows"] = [f.b] as NSArray
      var context = f.scene
      context.bundle = bundle
      context.rect = Desktop.frameOf(f.b)!
      if loss == .noTitle { context.requiredTitle = nil }
      if loss == .noFrame { context.rect = .zero }
      var focusReads = 0
      f.inspectFocus = {
        focusReads += 1
        switch loss {
        case .focus where focusReads == 1: return (.cannotComplete, nil)
        case .lostMain:
          f.root["AXMainWindow"] = f.a
          return (.cannotComplete, nil)
        case .noFocus:
          f.root["AXMainWindow"] = f.b
          f.root["AXFocusedWindow"] = nil
          return (.cannotComplete, nil)
        case .noValue: return (.noValue, nil)
        case .deniedFocus: return (.apiDisabled, nil)
        case .malformed: return (.cannotComplete, f.b)
        case .otherFocus: return (.success, f.a)
        default: return (.success, f.b)
        }
      }
      f.inspectRoot = { index, raw in
        var values = raw
        if index == 1 {
          switch loss {
          case .clean, .focus: return (.success, values)
          case .role: values[0] = f.errorField
          case .title, .rootChange: values[2] = f.errorField
          case .roleAndTitle:
            values[0] = f.errorField
            values[2] = f.errorField
          case .titleConflict:
            values[0] = f.errorField
            values[2] = "Other" as NSString
          case .wrongRole: values[0] = "AXDialog" as NSString
          case .subrole: values[1] = "AXDialog" as NSString
          case .invalid: return (.invalidUIElement, nil)
          case .denied: return (.apiDisabled, nil)
          case .generic: return (.failure, nil)
          default:
            switch loss {
            case .changedName: f.b["AXTitle"] = "Other" as NSString
            case .geometry: f.b["AXPosition"] = NSValue(point: CGPoint(x: 20, y: 40))
            case .noList: f.root["AXWindows"] = nil
            case .newWindow: f.root["AXWindows"] = [f.a, f.b] as NSArray
            case .replaced: f.instance += 1
            case .otherPID: f.b.pid = 42
            case .terminated: f.ended = true
            case .lostFront: f.front = false
            case .revoked: f.trusted = false
            case .secure: f.secure = true
            case .sheet: f.b["AXSheets"] = [f.sheet] as NSArray
            case .minimized: f.b["AXMinimized"] = kCFBooleanTrue
            case .wrongField: f.root["AXFocusedUIElement"] = f.fieldA
            default: break
            }
            return (.cannotComplete, nil)
          }
        } else if index == 2 {
          switch loss {
          case .persistent: return (.cannotComplete, nil)
          case .late: Thread.sleep(forTimeInterval: 0.075)
          case .newOwnerAfter: f.instance += 1
          case .otherWindowAfter: f.root["AXFocusedWindow"] = f.a
          case .deniedAfter: f.trusted = false
          case .rootChange: values[8] = [pad] as NSArray
          case .boardChanged: f.b["AXChildren"] = [f.button] as NSArray
          case .noFullPad: keys[3]["AXTitle"] = "X" as NSString
          default: break
          }
        }
        return (.success, values)
      }
      let scene = Desktop.scan(
        context, activatedCalculator: loss == .noActivation ? nil : NSRunningApplication())
      f.inspectRoot = nil
      f.inspectFocus = nil
      check(f.events.isEmpty && f.controlScans <= 2 && focusReads <= 2, "read-only \(loss)")
      switch loss {
      case .clean, .focus, .batch, .role, .title:
        check(f.controlScans == ([.clean, .focus].contains(loss) ? 1 : 2), "root reads \(loss)")
        check(focusReads == (loss == .clean ? 1 : 2), "focus reads \(loss)")
        check(scene.window == f.b && scene.scannedTitle == "B", "original identity \(loss)")
        if loss != .clean {
          check(scene.calculatorRead == nil && scene.calculatorLock != nil, "no chain \(loss)")
        }
        guard let plan = try ExplicitSequence.parse(phrase, bundle: bundle, in: scene.targets),
          plan.boundKeypad
        else { fatalError("no explicit keypad after \(loss)") }
        try plan.preflight(in: scene.targets, checked: scene.checkedStates)
        for (index, key) in [7, 10, 5, 11].enumerated() {
          let current = index == 0 ? scene : Desktop.scan(scene)
          try plan.validateTransition(
            at: index, initial: scene.targets, initialChecked: scene.checkedStates,
            current: current.targets, checked: current.checkedStates
          ) { scene.refs[$0] == current.refs[$1] }
          guard let action = try plan.action(at: index, in: current.targets, checked: [:])
          else { fatalError("missing action") }
          try TargetCheck.verify(
            Step(action), text: plan.steps[index].command, targets: current.targets)
          f.hit = keys[key]
          let sent = try Desktop.execute(action, current, point: .zero)
          check(sent.route == "AXPress", "semantic only \(loss)")
        }
        check(
          f.events == ["AXPress:7", "AXPress:Add", "AXPress:5", "AXPress:Equals"],
          "one press each \(loss)")
      default:
        check(scene.window == nil && scene.targets.isEmpty, "no untrusted recovery \(loss)")
      }
    }
    // Reproduce a post-activation first key that is already bound. Failure
    // happens during selection, before AXPress, not in sequence parsing.
    enum Change: CaseIterable {
      case normal, helpResolved, subroleResolved, noActivation, noBinding, persistent, changedGaps
      case critical, conflict, spoof, tooLate, disappear, otherOwner, revoked, secure, modal, title
      case thirdGap, thirdHelp, thirdAlias, moved, replaced, board, covered, noPress, noReceipt
      case hiddenLink, subtree, thirdHiddenLink, lateThird
    }
    for change in Change.allCases {
      let (f, pad, keys, side, mode) = sample()
      let previous = AXUIElement("", role: "AXScrollArea")
      previous["AXIdentifier"] = "StandardResultView" as NSString
      let children = [previous] + (pad["AXChildren"] as! [AXUIElement])
      pad["AXChildren"] = children as NSArray
      f.hit = keys[7]
      let toolbar = (f.b["AXChildren"] as! [AXUIElement])[1]
      let extra = AXUIElement("Auxiliary", role: "AXButton")
      toolbar["AXChildren"] = [side, mode, extra] as NSArray
      switch change {
      case .normal, .changedGaps: break
      case .subroleResolved, .disappear: extra["AXSubrole"] = f.errorField
      case .critical: keys[3]["AXEnabled"] = f.errorField
      default: keys[3]["AXHelp"] = f.errorField
      }
      if change == .conflict { side["AXTitle"] = "数字七" as NSString }
      if change == .hiddenLink {
        side["AXRole"] = "AXLink" as NSString
        side["AXTitle"] = "7" as NSString
      }
      if change == .subtree { side["AXChildren"] = [f.button] as NSArray }
      var context = f.scene
      context.bundle = bundle
      var first = Desktop.scan(
        context, activatedCalculator: change == .noActivation ? nil : NSRunningApplication())
      guard let plan = try ExplicitSequence.parse(phrase, bundle: bundle, in: first.targets),
        plan.boundKeypad, let action = try plan.action(at: 0, in: first.targets, checked: [:]),
        case .click(let id) = action
      else { fatalError("expected a fully bound first key") }
      try plan.preflight(in: first.targets, checked: [:])
      try TargetCheck.verify(Step(action), text: plan.steps[0].command, targets: first.targets)
      let followUp = change == .noBinding ? first : try first.bindFirstKey(id)
      if change != .persistent { keys[3]["AXHelp"] = nil }
      keys[3]["AXEnabled"] = kCFBooleanTrue
      extra["AXSubrole"] = nil
      side["AXTitle"] = "Show Sidebar" as NSString
      side["AXRole"] = "AXButton" as NSString
      side["AXChildren"] = nil
      if change == .changedGaps {
        mode["AXSubrole"] = nil
        extra["AXSubrole"] = f.errorField
      }
      if change == .spoof { f.frontLocation = URL(fileURLWithPath: "/tmp/Calculator.app") }
      if change == .tooLate { first.captured -= 250 }
      if change == .noReceipt { f.pressResult = .cannotComplete }
      f.inspectScan = { n in
        guard n == 3 else { return }
        switch change {
        case .disappear: toolbar["AXChildren"] = [side, mode] as NSArray
        case .otherOwner: f.instance += 1
        case .revoked: f.trusted = false
        case .secure: f.secure = true
        case .modal: f.b["AXSheets"] = [f.sheet] as NSArray
        case .title: f.b["AXTitle"] = "Other" as NSString
        case .thirdGap: mode["AXSubrole"] = nil
        case .thirdHelp: keys[3]["AXHelp"] = f.errorField
        case .thirdAlias: extra["AXTitle"] = "数字七" as NSString
        case .thirdHiddenLink:
          side["AXRole"] = "AXLink" as NSString
          side["AXTitle"] = "数字七" as NSString
        case .lateThird: Thread.sleep(forTimeInterval: 0.075)
        case .moved: keys[7]["AXPosition"] = NSValue(point: CGPoint(x: 11, y: 20))
        case .replaced:
          var copy = children
          copy[9] = AXUIElement("7", role: "AXButton")
          pad["AXChildren"] = copy as NSArray
        case .board: pad["AXChildren"] = Array(children.reversed()) as NSArray
        case .covered: f.hit = keys[1]
        case .noPress: keys[7].actions = []
        default: break
        }
      }
      defer { f.inspectScan = nil }
      switch change {
      case .normal, .helpResolved, .subroleResolved:
        check(
          followUp.calculatorLock?.pad == pad && followUp.calculatorRead == nil,
          "preserve the original keypad after the first action")
        let result = try Desktop.execute(action, first, point: .zero)
        check(result.route == "AXPress" && f.events == ["AXPress:7"], "exactly one \(change)")
        check(f.controlScans == (change == .normal ? 2 : 3), "one bounded read \(change)")
        check(f.hitPoints.count == 1, "live hit \(change)")
      default:
        try blocked("no unsafe press \(change)", change == .noReceipt ? ["AXPress:7"] : []) {
          try Desktop.execute(action, first, point: .zero)
        }
        let skip: [Change] = [
          .noActivation, .noBinding, .persistent, .changedGaps, .critical, .conflict, .spoof,
          .tooLate, .hiddenLink, .subtree,
        ]
        check(f.controlScans == (skip.contains(change) ? 2 : 3), "no further scans \(change)")
      }
    }
    // A control tree can stop being partial while the sequence is running.
    // The next key must still be in the same app instance and in the same
    // keypad. Never switch to a coordinate click because AXPress disappeared.
    enum NextPress: CaseIterable {
      case ready, relayout, replacedPad, otherOwner, noPress, hidden, invisible, disabled, corrupt
      case secure, moved, covered, replacedKey
    }
    for change in NextPress.allCases {
      let (f, pad, keys, side, mode) = sample()
      var context = f.scene
      context.bundle = bundle
      keys[3]["AXHelp"] = f.errorField
      var first = Desktop.scan(context, activatedCalculator: NSRunningApplication())
      keys[3]["AXHelp"] = nil
      guard let plan = try ExplicitSequence.parse(phrase, bundle: bundle, in: first.targets),
        plan.boundKeypad, let action = try plan.action(at: 0, in: first.targets, checked: [:]),
        case .click(let id) = action
      else { fatalError("missing bound sequence") }
      try plan.preflight(in: first.targets, checked: [:])
      let followUp = try first.bindFirstKey(id)
      f.hit = keys[7]
      _ = try Desktop.execute(action, first, point: .zero)
      check(f.events == ["AXPress:7"] && followUp.calculatorLock?.pad == pad, "bound first key")
      side["AXSubrole"] = nil
      mode["AXSubrole"] = nil
      f.hit = keys[10]
      switch change {
      case .ready, .moved: break
      case .relayout: keys[10]["AXPosition"] = NSValue(point: CGPoint(x: 100, y: 100))
      case .replacedPad:
        let other = AXUIElement("Replacement", role: "AXGroup")
        other["AXChildren"] = pad["AXChildren"]
        let toolbar = (f.b["AXChildren"] as! [AXUIElement])[1]
        f.b["AXChildren"] = [other, toolbar] as NSArray
      case .otherOwner: f.instance += 1
      case .noPress: keys[10].actions = []
      case .hidden: keys[10]["AXHidden"] = kCFBooleanTrue
      case .invisible: keys[10]["AXVisible"] = kCFBooleanFalse
      case .disabled: keys[10]["AXEnabled"] = kCFBooleanFalse
      case .corrupt: keys[2]["AXTitle"] = "Unexpected" as NSString
      case .secure: f.secure = true
      case .covered: f.hit = keys[2]
      case .replacedKey:
        let copy = AXUIElement("Add", role: "AXButton")
        copy["AXWindow"] = f.b
        pad["AXChildren"] =
          (pad["AXChildren"] as! [AXUIElement]).map { $0 == keys[10] ? copy : $0 } as NSArray
        f.hit = copy
      }
      let current = Desktop.scan(followUp)
      // A layout change observed in the new scan is legitimate. Movement
      // *after* that scan invalidates its hit point, even on the same node.
      if change == .moved { keys[10]["AXPosition"] = NSValue(point: CGPoint(x: 100, y: 100)) }
      func second() throws -> Delivery {
        try plan.validateTransition(
          at: 1, initial: first.targets, initialChecked: [:],
          current: current.targets, checked: [:]
        ) { first.refs[$0] == current.refs[$1] }
        return try select(current, "Add")
      }
      if change == .ready || change == .relayout {
        let receipt = try second()
        check(
          receipt.route == "AXPress" && f.events == ["AXPress:7", "AXPress:Add"],
          "second key on the same keypad")
        if change == .relayout {
          check(f.hitPoints.last == CGPoint(x: 150, y: 115), "hit-test the new position")
        }
      } else {
        try blocked("unsafe next press \(change)", ["AXPress:7"]) { try second() }
      }
    }
    func activate(
      gap: Int = 7, error: String? = nil, switched: Bool = true,
      before: ((Fixture, AXUIElement, [AXUIElement]) -> Void)? = nil
    ) -> (Fixture, AXUIElement, [AXUIElement], Scene) {
      let (f, pad, keys, _, _) = sample()
      f.hit = keys[7]
      let previous = AXUIElement("Last Expression", role: "AXScrollArea")
      previous["AXIdentifier"] = "StandardResultView" as NSString
      pad["AXChildren"] = ([previous] + (pad["AXChildren"] as! [AXUIElement])) as NSArray
      let field = error ?? "AXTitle"
      let old = keys[gap][field]
      keys[gap][field] = error == nil ? nil : f.errorField
      before?(f, pad, keys)
      var context = f.scene
      context.bundle = bundle
      let first = Desktop.scan(
        context, activatedCalculator: switched ? NSRunningApplication() : nil)
      keys[gap][field] = old
      return (f, pad, keys, first)
    }
    for (gap, field) in [(7, nil), (10, "AXTitle"), (5, "AXSubrole"), (11, "AXTitle")] {
      let (f, _, keys, first) = activate(gap: gap, error: field)
      do {
        _ = try ExplicitSequence.parse(phrase, bundle: bundle, in: first.targets)
        fatalError("expected the initial missing-key failure")
      } catch let reason as Problem {
        check(reason.localizedDescription.contains("请确认计算器中每个按键"), "original failure \(gap)")
      }
      guard let fresh = await Desktop.calculatorAfterActivation(phrase, in: first),
        let plan = try ExplicitSequence.parse(phrase, bundle: bundle, in: fresh.targets)
      else { fatalError("expected one successful read for gap \(gap)") }
      check(f.events.isEmpty && f.controlScans == 2, "one extra read, zero input \(gap)")
      check(fresh.calculatorRead == nil && fresh.missingSubroles.count == 2, "proof expires")
      let repeated = await Desktop.calculatorAfterActivation(phrase, in: fresh)
      check(repeated == nil && f.controlScans == 2, "no recursive recovery")
      try plan.preflight(in: fresh.targets, checked: fresh.checkedStates)
      for (index, expected) in [7, 10, 5, 11].enumerated() {
        f.hit = keys[expected]
        let current = index == 0 ? fresh : Desktop.scan(fresh)
        check(current.calculatorLock != nil, "preserve the board between presses")
        try plan.validateTransition(
          at: index, initial: fresh.targets, initialChecked: fresh.checkedStates,
          current: current.targets, checked: current.checkedStates
        ) { fresh.refs[$0] == current.refs[$1] }
        guard let action = try plan.action(at: index, in: current.targets, checked: [:]) else {
          fatalError("missing bound step")
        }
        try TargetCheck.verify(
          Step(action), text: plan.steps[index].command, targets: current.targets)
        let result = try Desktop.execute(action, current, point: .zero)
        check(result.route == "AXPress", "press only")
      }
      check(
        f.events == ["AXPress:7", "AXPress:Add", "AXPress:5", "AXPress:Equals"],
        "each mock press exactly once after recovery \(gap)")
    }
    for words in [
      "点击数字七", "点击七，然后点击加号", "点击数字七，然后点击保存", "点击数字七，然后点击提交",
      "点击数字七，然后点击数字7", "点击「数字七」，再点击加号", "点击数字七，然后勾选加号",
      "点击数字七，然后点击加号链接", "不要点击数字七，然后点击加号", "点击数字七，或者点击加号",
      "点击数字七，然后点击等号，再点击等于号", "点击数字七，然后点击不认识的键",
    ] {
      let (f, _, _, first) = activate()
      let result = await Desktop.calculatorAfterActivation(words, in: first)
      check(result == nil && f.controlScans == 1 && f.events.isEmpty, "no read \(words)")
    }
    for mode in 0...12 {
      let (f, _, keys, first) = activate(gap: mode == 1 ? 3 : 7, switched: mode != 0) {
        f, pad, keys in
        switch mode {
        case 2: keys[7]["AXEnabled"] = kCFBooleanFalse
        case 3: keys[7]["AXProtectedContent"] = kCFBooleanTrue
        case 4: keys[7]["AXRole"] = "AXLink" as NSString
        case 5: keys[12]["AXTitle"] = "等号" as NSString
        case 6: keys[12]["AXTitle"] = "数字七" as NSString
        case 7: f.fieldError = .apiDisabled
        case 8: pad["AXChildren"] = (keys + [keys[7]]) as NSArray
        case 9:
          keys[12]["AXTitle"] = "等号" as NSString
          keys[12]["AXSubrole"] = f.errorField
        case 10: keys[7]["AXTitle"] = NSNumber(value: 7)
        case 11: f.frontLocation = URL(fileURLWithPath: "/tmp/Calculator.app")
        case 12: f.secure = true
        default: break
        }
      }
      keys[7]["AXEnabled"] = kCFBooleanTrue
      keys[7]["AXProtectedContent"] = nil
      keys[7]["AXRole"] = "AXButton" as NSString
      keys[12]["AXTitle"] = "Delete" as NSString
      keys[12]["AXSubrole"] = nil
      f.frontLocation = location
      f.secure = false
      f.fieldError = .cannotComplete
      let result = await Desktop.calculatorAfterActivation(phrase, in: first)
      check(result == nil && f.controlScans == 1 && f.events.isEmpty, "initial veto \(mode)")
    }
    for mode in 0...31 {
      let (f, pad, keys, first) = activate()
      var scene = first
      var layout = pad["AXChildren"] as! [AXUIElement]
      switch mode {
      case 0: f.front = false
      case 1: f.trusted = false
      case 2: f.secure = true
      case 3: f.ended = true
      case 4: f.instance += 1
      case 5: f.frontBundle = "site"
      case 6: f.frontLocation = URL(fileURLWithPath: "/tmp/Calculator.app")
      case 7: f.root["AXFocusedWindow"] = f.a
      case 8: f.b["AXTitle"] = "changed" as NSString
      case 9: f.b["AXSheets"] = [f.sheet] as NSArray
      case 10: scene.captured -= 250
      case 11: scene.cost = 230
      case 12: layout.swapAt(5, 6)
      case 13: layout[9] = AXUIElement("7", role: "AXButton")
      case 14: keys[7]["AXTitle"] = nil
      case 15: keys[7]["AXEnabled"] = kCFBooleanFalse
      case 16: keys[7]["AXHidden"] = kCFBooleanTrue
      case 17: keys[7]["AXPosition"] = NSValue(point: CGPoint(x: 20, y: 30))
      case 18: keys[10]["AXTitle"] = "加" as NSString
      case 19: keys[12]["AXTitle"] = "等号" as NSString
      case 20: keys[1]["AXTitle"] = "X" as NSString
      case 21: layout[1]["AXIdentifier"] = "Other" as NSString
      case 22: keys[11].actions = []
      case 23: f.hit = keys[6]
      case 24: f.inspectHit = { f.instance += 1 }
      case 25: f.inspectActions = { f.trusted = false }
      case 26: keys[11]["AXWindow"] = f.a
      case 27: keys[11].pid = 1
      case 28: keys[11]["AXTopLevelUIElement"] = f.a
      case 29: f.inspectHit = { keys[10]["AXTitle"] = "加" as NSString }
      case 30: f.inspectHit = { keys[7]["AXEnabled"] = kCFBooleanFalse }
      case 31: f.inspectHit = { pad["AXRole"] = "AXToolbar" as NSString }
      default: fatalError("unknown test")
      }
      pad["AXChildren"] = layout as NSArray
      let result = await Desktop.calculatorAfterActivation(phrase, in: scene)
      check(result == nil && f.events.isEmpty, "recovery rejected \(mode)")
      check(f.controlScans == (mode < 14 ? 1 : 2), "bounded reads \(mode)")
    }
    for mode in 0...4 {
      let (f, pad, keys, first) = activate()
      let toolbar = (f.b["AXChildren"] as! [AXUIElement])[1]
      for tool in toolbar["AXChildren"] as! [AXUIElement] { tool["AXSubrole"] = nil }
      guard let fresh = await Desktop.calculatorAfterActivation(phrase, in: first),
        fresh.scanComplete, let key = fresh.targets.first(where: { $0.name == "7" })
      else { fatalError("expected a complete tree after recovery") }
      switch mode {
      case 0: keys[7].actions = []
      case 1: f.inspectActions = { f.instance += 1 }
      case 2:
        let other = AXUIElement("CalculatorKeypadView", role: "AXGroup")
        other["AXChildren"] = pad["AXChildren"]
        f.b["AXChildren"] = [other, toolbar] as NSArray
      case 3: f.hit = keys[10]
      case 4: f.pressResult = .cannotComplete
      default: fatalError("unknown test")
      }
      let current = Desktop.scan(fresh)
      try blocked("strict dispatch after recovery \(mode)", mode == 4 ? ["AXPress:7"] : []) {
        try Desktop.execute(.click(key.id), current, point: .zero)
      }
    }
    await Task {
      let (f, _, _, first) = activate()
      f.inspectActions = { withUnsafeCurrentTask { $0?.cancel() } }
      let cancelled = await Desktop.calculatorAfterActivation(phrase, in: first)
      self.check(cancelled == nil && f.events.isEmpty && f.controlScans == 2, "cancel before press")
    }.value
    // Replay the hardware trace shape. The two failed subroles are
    // deliberately outside the keypad in this simulation.
    for status in [AXError.cannotComplete, .failure] {
      let (f, _, keys, _, _) = sample()
      f.fieldError = status
      let form = "点击数字八，然后点击加号，再点击数字六，再点击等号"
      let initial = scan()
      guard let plan = try ExplicitSequence.parse(form, bundle: bundle, in: initial.targets)
      else { fatalError("keypad plan expected") }
      for (step, index) in [8, 10, 6, 11].enumerated() {
        f.hit = keys[index]
        let s = scan()
        check(!s.scanComplete && s.missingSubroles.count == 2, "external gaps retained")
        guard let action = try plan.action(at: step, in: s.targets, checked: [:])
        else { fatalError("expected a keypad action") }
        let sent = try Desktop.execute(action, s, point: .zero)
        check(sent.route == "AXPress", "press only")
      }
      check(
        f.events == ["AXPress:8", "AXPress:Add", "AXPress:6", "AXPress:Equals"],
        "four actual mock events")
      check(f.hitPoints.count == 4, "every partial keypad step is hit tested")
    }
    // After Equals, Calculator displays the last expression alongside the
    // input. Simulate both layouts without reading any expression contents.
    for index in 0..<9 {
      let (f, pad, keys, _, _) = sample()
      let children = pad["AXChildren"] as! [AXUIElement]
      let previous = AXUIElement("Last Expression", role: "AXScrollArea")
      previous["AXIdentifier"] = "StandardResultView" as NSString
      var layout = [previous] + children
      switch index {
      case 1: layout = children + [previous]
      case 2: previous["AXIdentifier"] = "OtherView" as NSString
      case 3: previous["AXIdentifier"] = "StandardInputView" as NSString
      case 4: layout = [previous] + keys
      case 5: previous["AXRole"] = "AXGroup" as NSString
      case 6: previous["AXProtectedContent"] = kCFBooleanTrue
      case 7: previous["AXModal"] = kCFBooleanTrue
      case 8:
        let duplicate = AXUIElement("", role: "AXScrollArea")
        duplicate["AXIdentifier"] = "StandardResultView" as NSString
        layout.append(duplicate)
      default: break
      }
      pad["AXChildren"] = layout as NSArray
      f.hit = keys[8]
      let initial = scan()
      if index < 2 {
        let sent = try select(initial, "8")
        check(sent.route == "AXPress" && f.events == ["AXPress:8"], "next expression starts")
        check(f.hitPoints.count == 1, "next expression still requires a live hit test")
      } else {
        try blocked("invalid calculator display \(index)") { try select(initial, "8") }
      }
    }
    for index in 0..<22 {
      let (f, pad, keys, side, _) = sample()
      if index == 0 { f.frontLocation = URL(fileURLWithPath: "/Applications/Calculator.app") }
      if index == 1 { f.frontBundle = "other" }
      if index == 2 { f.ended = true }
      if index == 3 { keys[3]["AXSubrole"] = f.errorField }
      if index == 4 { keys[3]["AXTitle"] = "9" as NSString }
      if index == 5 { keys[11].actions = [] }
      if index == 6 { f.hit = keys[4] }
      if index == 7 { f.hit = nil }
      if index == 8 { f.fieldError = .apiDisabled }
      if index == 9 { f.fieldError = .invalidUIElement }
      if index == 10 { f.fieldError = .illegalArgument }
      if index == 11 { keys[3]["AXHelp"] = f.errorField }
      if index == 12 { side["AXTitle"] = f.errorField }
      if index == 13 { f.secure = true }
      if index == 14 { pad["AXChildren"] = Array(keys.dropFirst()) as NSArray }
      if index == 15 { f.hit = keys[13] }
      let s = scan()
      switch index {
      case 16: f.inspectActions = { keys[9]["AXTitle"] = "等于号" as NSString }
      case 17: f.inspectActions = { keys[9]["AXProtectedContent"] = kCFBooleanTrue }
      case 18: f.inspectActions = { keys[9]["AXModal"] = kCFBooleanTrue }
      case 19: f.inspectActions = { pad["AXChildren"] = Array(keys.dropFirst()) as NSArray }
      case 20: f.inspectActions = { f.hit = keys[9] }
      case 21: f.inspectHit = { f.front = false }
      default: break
      }
      try blocked("partial keypad rejected \(index)") {
        try select(s, index == 15 ? "Clear" : "Equals")
      }
      f.inspectActions = nil
      f.inspectHit = nil
    }
    for status in [AXError.noValue, .attributeUnsupported, .notImplemented, .success] {
      let f = sample().0
      f.fieldError = .failure
      f.subroleRead = { _ in (status, status == .success ? "AXToolbarButton" as NSString : nil) }
      let s = scan()
      check(s.scanComplete && s.missingSubroles.isEmpty, "individual subrole read succeeded")
    }
    let fail = sample().0
    fail.fieldError = .failure
    fail.subroleRead = { _ in (.success, "AXDialog" as NSString) }
    check(scan().blockingSheet, "the second read cannot discard a dialog")
  }

  func calculatorMetadata() throws {
    let bundle = "com.apple.calculator"
    func keypad() -> (host: Fixture, group: AXUIElement, display: AXUIElement, equals: AXUIElement)
    {
      let f = Fixture.reset()
      let group = AXUIElement("Keypad", role: "AXGroup")
      let display = AXUIElement("7+5", role: "AXStaticText")
      let equals = AXUIElement("Equals", role: "AXButton")
      equals["AXWindow"] = f.b
      f.button["AXTitle"] = "Add" as NSString
      group["AXChildren"] = [display, f.button, equals] as NSArray
      f.b["AXChildren"] = [group] as NSArray
      f.root["AXFocusedUIElement"] = f.b
      return (f, group, display, equals)
    }
    let audit = keypad()
    audit.display["AXHelp"] = audit.host.errorField
    var context = audit.host.scene
    context.bundle = bundle
    let counters = try Desktop.keypadReadout(context)
    check(counters["AXHelp"] == 2 && counters["initial_attributes"] == 1, "diagnostic field count")
    check(counters["matches"] == 1 && counters["same"] == 1, "diagnostic second pass")
    check(
      counters["recheck_attributes"] == nil && audit.host.events.isEmpty, "read-only resolution")
    let keys: Set<String> = [
      "controls", "complete", "scan_us", "initial_attributes", "AXHelp", "matches", "verify_us",
      "same",
    ]
    check(Set(counters.keys) == keys, "no UI values in diagnostic output")
    func press(_ expected: ScanIssue?, afterScan: () -> Void = {}) throws -> Delivery {
      var context = Fixture.current.scene
      context.bundle = bundle
      let scene = Desktop.scan(context)
      check(scene.scanIssue == expected, "cause of the initial incomplete scan")
      guard let action = try LocalizedButton.resolve("点击等号", bundle: bundle, targets: scene.targets)
      else { fatalError("the calculator's Equals button should be visible") }
      afterScan()
      return try Desktop.execute(action, scene, point: .zero)
    }
    for status in [AXError.cannotComplete, .failure] {
      for i in 0..<7 {
        let sample = keypad()
        let f = sample.host
        f.fieldError = status
        switch i {
        case 0: sample.group["AXDescription"] = f.errorField
        case 1: sample.display["AXHelp"] = f.errorField
        case 2: sample.display["AXTitle"] = f.errorField
        case 3: sample.equals["AXPlaceholderValue"] = f.errorField
        case 4:
          sample.equals["AXTitle"] = "   " as NSString
          sample.equals["AXDescription"] = "Equals" as NSString
          sample.equals["AXHelp"] = f.errorField
        case 5: f.button["AXPosition"] = f.errorField
        default: f.b["AXHelp"] = f.errorField
        }
        let receipt = try press(.attributes)
        check(
          receipt.route == "AXPress" && f.events == ["AXPress:Equals"],
          "an unused field cannot hide an otherwise unique calculator button \(i)")
      }
    }

    for field in ["AXChildren", "AXRole", "AXSubrole", "AXProtectedContent", "AXModal", "AXTitle"] {
      let f = keypad().host
      f.button[field] = f.errorField
      // Never take this description if the higher-priority title could hide a duplicate.
      f.button["AXDescription"] = "Add" as NSString
      let issue: ScanIssue = ["AXChildren", "AXRole"].contains(field) ? .structure : .attributes
      try blocked("essential field \(field)", contains: issue.rawValue) { try press(issue) }
    }
    for status in [AXError.apiDisabled, .invalidUIElement, .illegalArgument] {
      let sample = keypad()
      sample.host.fieldError = status
      sample.display["AXHelp"] = sample.host.errorField
      try blocked("global errors must not be ignored", contains: "属性") { try press(.attributes) }
    }
    for malformed in ["bad child list" as NSString, ["not an AX element"] as NSArray] as [AnyObject]
    {
      let sample = keypad()
      sample.display["AXChildren"] = malformed
      try blocked("invalid AXChildren is not an empty leaf", contains: "控件树") {
        try press(.structure)
      }
    }
    let duplicate = keypad()
    duplicate.display["AXDescription"] = duplicate.host.errorField
    try blocked("a literal alias still conflicts during the second pass", contains: "同名") {
      try press(.attributes) { duplicate.host.button["AXTitle"] = "等号" as NSString }
    }
    for field in ["AXTitle", "AXEnabled", "AXWindow", "AXProtectedContent", "AXPosition"] {
      let sample = keypad()
      sample.host.inspectActions = {
        sample.equals["AXDescription"] = "Equals" as NSString
        sample.equals[field] = sample.host.errorField
      }
      try blocked("live verification cannot skip a required \(field)") { try press(nil) }
    }
  }

  func cancellation() async throws {
    for mode in 0..<5 {
      try await Task {
        let f = Fixture.reset()
        var scene = Desktop.scan(f.scene)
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
        case 3:
          f.button.actions = []
          f.inspectHit = cancel
        default:
          scene.numberedSelection = 1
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
    try cases.resolvedWindows()
    try cases.afterSelection()
    try await cases.selecting()
    try cases.writing()
    try cases.clicks()
    try cases.windowAuthority()
    try cases.truncation()
    try cases.numberedHitTesting()
    try cases.unnamedNumbers()
    try await cases.activationNumbers()
    try cases.calculatorMetadata()
    try await cases.partialKeypad()
    try await cases.cancellation()
    print("PASS \(cases.count) desktop guard checks using simulated macOS interfaces only")
  }
}
