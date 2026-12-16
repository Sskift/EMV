import AppKit
import VoiceCore

// This isolated surface never orders a window, launches EMV, opens a device,
// requests AX trust, posts system events or accepts an external PID.
// The host sees only a list of visible labels followed by a transcript.
// A second process acknowledges real NSButton handlers on disposable state.
struct Label: Codable {
  let name: String
  let role: String
}
struct Input: Codable {
  var labels: [Label]? = nil
  var detail: Bool? = nil
  var text: String? = nil
  var press: Int? = nil
  var legacy: Bool? = nil
  var suggestion: Int? = nil
}
struct Output: Codable {
  var status: String
  var start = Latency.now()
  var first: Double? = nil
  var received: Double? = nil
  var completed: Double? = nil
  var second: Double? = nil
  var action: String? = nil
  var next: String? = nil
  var review: Bool? = nil
  var labels: [Label]? = nil
}
let details = Label(name: "查看详情", role: "AXButton")

func emit(_ value: Output) throws {
  var bytes = try JSONEncoder().encode(value)
  bytes.append(10)
  FileHandle.standardOutput.write(bytes)
}
func controls(_ labels: [Label]) -> [Target] {
  labels.enumerated().map {
    Target(
      $0.offset + 1, $0.element.name, $0.element.role,
      CGRect(x: 20 + $0.offset * 110, y: 50, width: 95, height: 28))
  }
}

@MainActor final class Lab: NSObject {
  var buttons = [NSButton]()
  var labels = [Label]()
  var enabled = false
  var selected: String?
  var arrival: Double?
  var handlerCount = 0
  var opened = false
  let heading = NSTextField(labelWithString: "")
  func configure(_ input: Input) {
    labels = input.labels!
    enabled = input.detail == true
    buttons = []
    arrival = nil
    handlerCount = 0
    opened = false
    selected = nil
    heading.stringValue = ""
    for (index, spec) in (labels + (enabled ? [details] : [])).enumerated() {
      let button = NSButton(title: spec.name, target: self, action: #selector(hit))
      button.tag = index + 1
      button.isEnabled =
        index < labels.count && ["AXButton", "AXTab", "AXRadioButton"].contains(spec.role)
      buttons.append(button)
    }
  }
  @objc func hit(_ button: NSButton) {
    arrival = Latency.now()
    handlerCount += 1
    if enabled && button === buttons.last {
      guard let selected else { return }
      opened = true
      heading.stringValue = selected + " · 详情"
    } else {
      selected = button.title
      heading.stringValue = button.title
      if enabled { buttons.last?.isEnabled = true }
    }
  }
  func handle(_ input: Input) throws -> Output {
    if input.labels != nil {
      configure(input)
      return Output(status: "ready")
    }
    guard let id = input.press, (1...buttons.count).contains(id), buttons[id - 1].isEnabled else {
      throw Problem("invalid control in fixture")
    }
    let previous = handlerCount
    let button = buttons[id - 1]
    arrival = nil
    guard button.sendAction(button.action, to: button.target), handlerCount == previous + 1,
      let arrival, let selected, heading.stringValue == selected + (opened ? " · 详情" : "")
    else { throw Problem("missing target receipt") }
    return Output(
      status: opened ? "detail" : "pressed", received: arrival, completed: Latency.now(),
      action: selected,
      labels: enabled && !opened ? labels + [details] : nil)
  }
}

final class Child {
  let process = Process()
  let output = Pipe()
  let input = Pipe()
  init() throws {
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = ["--surface"]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
  }
  func close() {
    try? input.fileHandleForWriting.close()
    process.waitUntilExit()
  }
  func call(_ info: Input) throws -> Output {
    var data = try JSONEncoder().encode(info)
    data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
    var line = Data()
    repeat {
      let chunk = output.fileHandleForReading.availableData
      guard !chunk.isEmpty, line.count + chunk.count < 65536 else {
        throw Problem("fixture IPC failed")
      }
      line.append(chunk)
    } while line.last != 10
    return try JSONDecoder().decode(Output.self, from: line)
  }
}

#if !CLOUD_TRIAL
  @main
#endif
@MainActor enum Bench {
  static func main() throws {
    if CommandLine.arguments.dropFirst().first == "--surface" {
      NSApplication.shared.setActivationPolicy(.prohibited)
      let target = Lab()
      while let line = readLine() {
        try autoreleasepool {
          let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
          try emit(target.handle(input))
        }
      }
      return
    }
    let child = try Child()
    defer { child.close() }
    var scene = [Target]()
    while let line = readLine() {
      let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
      if let labels = input.labels {
        guard (1...100).contains(labels.count),
          !labels.contains(where: { $0.name.count > 120 || $0.name == details.name })
        else { throw Problem("bad scene") }
        scene = controls(labels)
        try emit(child.call(Input(labels: labels, detail: input.detail)))
      } else if let text = input.text {
        guard !scene.isEmpty else { throw Problem("no context") }
        if let choice = input.suggestion {
          try emit(syntheticSelection(text, choice: choice, scene: scene, child: child))
        } else {
          try emit(decide(text, scene: scene, legacy: input.legacy == true, child: child))
        }
        scene = []
      } else {
        try emit(Output(status: "pong"))
      }
    }
  }
  /// Optional offline model comparison, confined to this child process.
  /// An abstention cannot fall back to a system action or a different route.
  static func syntheticSelection(_ text: String, choice: Int, scene: [Target], child: Child) throws
    -> Output
  {
    let reject = Output(status: "reject")
    guard choice > 0, choice <= scene.count, Spoken.eligible(text), isAllowed(scene[choice - 1]),
      scene.filter({ $0.token == scene[choice - 1].token }).count == 1
    else { return reject }
    do {
      if let action = try Router.route(text, in: scene), action != .click(choice) { return reject }
      try TargetCheck.verify(Step(.click(choice)), text: text, targets: scene)
    } catch { return reject }
    return try perform(
      id: choice, initial: Output(status: "candidate", review: true), scene: scene, pair: nil,
      child: child)
  }
  static func decide(_ text: String, scene: [Target], legacy: Bool, child: Child) throws -> Output {
    var record = Output(status: "fallback")
    let pair = NavigationPair.parse(text)
    let id: Int
    do {
      let direct = try Router.route(text, in: scene)
      if direct == .stop {
        record.status = "veto"
        return record
      }
      var local = direct
      if !legacy && direct == nil {
        local = try ViewIntent.resolve(pair?.first ?? text, in: scene)
      }
      guard case .click(let button) = local, let target = scene.first(where: { $0.id == button }),
        isAllowed(target)
      else { return record }
      if let pair { try pair.validateFirst(Step(.click(button)), in: scene) }
      record.review = ViewIntent.needsClickReview(
        .click(button), targets: scene,
        inferred: direct == nil, navigationAllowed: false)
      record.status = direct == nil ? "view" : "literal"
      id = button
    } catch is Problem {
      record.status = "reject"
      return record
    }
    return try perform(id: id, initial: record, scene: scene, pair: pair, child: child)
  }
  static func perform(
    id: Int, initial: Output, scene: [Target], pair: NavigationPair?, child: Child
  ) throws -> Output {
    guard scene.indices.contains(id - 1), scene[id - 1].id == id, isAllowed(scene[id - 1]) else {
      throw Problem("missing test control")
    }
    var record = initial
    record.first = Latency.now()
    let hit = try child.call(Input(press: id))
    guard hit.status == "pressed", hit.action == scene[id - 1].name,
      let received = hit.received, received >= record.first!
    else { throw Problem("bad first receipt") }
    record.received = received
    record.completed = hit.completed
    record.action = hit.action
    if let pair {
      guard let refreshed = hit.labels else {
        record.status = "partial"
        return record
      }
      let secondScene = controls(refreshed)
      guard case .click(let next) = try pair.next(in: secondScene) else {
        record.status = "partial"
        return record
      }
      record.second = Latency.now()
      let second = try child.call(Input(press: next))
      guard second.action == record.action, second.status == "detail",
        let receipt = second.received, receipt >= record.second!
      else { throw Problem("bad followup receipt") }
      record.next = secondScene[next - 1].name
      record.completed = second.completed
    }
    return record
  }
  static func isAllowed(_ t: Target) -> Bool {
    ["AXButton", "AXRadioButton", "AXTab"].contains(t.role) && !Router.requiresApproval(t.name)
  }
}
