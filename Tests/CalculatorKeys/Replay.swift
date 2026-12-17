// Offline selection only. Run with bash Tests/CalculatorKeys/run.sh.
// Ten distinct digit choices for the first key, nine remaining choices for
// the second, and four operators. No arithmetic is evaluated or sent to an app.
import Foundation
import VoiceCore

private final class Button {
  let name: String
  let role: String
  init(_ name: String, role: String = "AXButton") {
    self.name = name
    self.role = role
  }
}

private struct Window {
  let targets: [Target]
  let refs: [Int: Button]

  init(_ buttons: [Button], step: Int) {
    // Assign a fresh ID to every object in every subsequent read.
    let numbered = buttons.enumerated().map { (20 * step + $0.offset + 1, $0.element) }
    targets = numbered.map { Target($0.0, $0.1.name, $0.1.role, .zero) }
    refs = Dictionary(uniqueKeysWithValues: numbered)
  }
}

private enum Change: CaseIterable {
  case duplicate, alias, replaced, renamed, wrongRole, removed
}

@main private enum Replay {
  static let calculator = "com.apple.calculator"
  static let digits = Array("零一二三四五六七八九")
  static let operators = ["加号", "减号", "乘号", "除号"]
  static let labels =
    (0...9).map(String.init) + ["Add", "Subtract", "Multiply", "Divide", "Equals"]

  static func choose(
    _ text: String, bound: Bool, bundle: String = calculator, extra: [String] = [],
    change: Change? = nil
  ) throws -> [String] {
    guard case .desktop(let phrase, "计算器", nil) = RequestRouter.classify("在计算器里" + text),
      try Router.route(phrase) == nil
    else { throw Problem("Not an explicit sequence") }
    let keys = (labels + extra).map { Button($0) }
    let first = Window(keys, step: 0)
    let parsed =
      try bound
      ? ExplicitSequence.parse(phrase, bundle: bundle, in: first.targets)
      : ExplicitSequence.parse(phrase)
    guard let plan = parsed else { throw Problem("No sequence") }
    try plan.preflight(in: first.targets, checked: [:])
    var choices = [String]()
    for (i, item) in plan.steps.enumerated() {
      var visible = keys
      if let change, i == plan.steps.count - 1 {
        // These cases only use the standard keypad with Equals as its last key.
        let last = visible.count - 1
        switch change {
        case .duplicate: visible.append(Button("Equals"))
        case .alias: visible.append(Button("等于"))
        case .replaced: visible[last] = Button("Equals")
        case .renamed: visible[last] = Button("等于")
        case .wrongRole: visible[last] = Button("Equals", role: "AXLink")
        case .removed: visible.removeLast()
        }
      }
      let current = Window(visible, step: i)
      try plan.validateTransition(
        at: i, initial: first.targets, initialChecked: [:], current: current.targets, checked: [:]
      ) { before, now in
        guard let a = first.refs[before], let b = current.refs[now] else { return false }
        return a === b
      }
      guard case .click(let id) = try plan.action(at: i, in: current.targets, checked: [:]),
        let button = current.refs[id], !item.requiresApproval
      else { throw Problem("No eligible button") }
      try TargetCheck.verify(Step(.click(id)), text: item.command, targets: current.targets)
      choices.append(button.name)
    }
    return choices
  }

  static func main() {
    print("Synthetic English keypad. Each hit requires all four positions in order. No dispatch.")
    for bound in [false, true] {
      var hits = 0
      var wrong = 0
      var rejected = 0
      for a in digits.indices {
        for b in digits.indices where a != b {
          for op in operators.indices {
            let request = "先点击数字\(digits[a])，再点击\(operators[op])，再点击数字\(digits[b])，再点击等号。"
            let expected = [String(a), labels[10 + op], String(b), "Equals"]
            if let result = try? choose(request, bound: bound) {
              if result == expected { hits += 1 } else { wrong += 1 }
            } else {
              rejected += 1
            }
          }
        }
      }
      let request = "点击数字七，然后点击加号，再点击数字五，再点击等号"
      let invalid = [
        "点击数字七，再点击等号，不对", "先别点击数字七，再点击等号", "点击数字七，再点击数字7",
        "点击数字七，然后点击等号，再点击等号", "点击「数字七」，然后点击等号", "点击数字七链接，然后点击等号",
        "点击7，然后点击等号", "点击数字七，再点击不存在", "点击数字七，再点击发送",
      ]
      var blocked = invalid.filter { (try? choose($0, bound: bound)) == nil }.count
      if (try? choose(request, bound: bound, bundle: "com.apple.Safari")) == nil { blocked += 1 }
      for label in ["等于", "数字七"] {
        if (try? choose(request, bound: bound, extra: [label])) == nil { blocked += 1 }
      }
      for change in Change.allCases {
        if (try? choose(request, bound: bound, change: change)) == nil { blocked += 1 }
      }
      print(
        bound ? "Keypad" : "Literal", "hit", hits, "wrong", wrong, "rejected", rejected,
        "negative cases stopped", blocked, "/ 18")
      precondition(hits + wrong + rejected == 360 && wrong == 0 && blocked == 18)
      if bound { precondition(hits == 360) }
    }
  }
}
