import Foundation
import VoiceCore

/// The policy gets no task ID, DOM handles, generation state or previous reward.
struct Observation: Decodable {
  struct Control: Codable, Equatable {
    let role, name: String
    let x, y, w, h: Double
    let checked: Bool?
    func target(_ id: Int) -> Target {
      Target(id, name, role, CGRect(x: x, y: y, width: w, height: h))
    }
  }
  let instruction: String
  let controls: [Control]
  private let identities: [Int]

  func sameElement(_ id: Int, as other: Observation, _ otherID: Int) -> Bool {
    identities.indices.contains(id - 1) && other.identities.indices.contains(otherID - 1)
      && identities[id - 1] == other.identities[otherID - 1]
  }

  var targets: [Target] { controls.enumerated().map { $1.target($0 + 1) } }
  var checked: [Int: Bool] {
    var states = [Int: Bool]()
    for (index, control) in controls.enumerated() { states[index + 1] = control.checked }
    return states
  }

  struct Decision {
    let target: Target
    let review: Bool
  }

  func decision(
    _ text: String, input: Input, sequence: ExplicitSequence?, at index: Int,
    from first: Observation
  ) throws -> Decision? {
    let targets = self.targets
    let action: Action
    if let sequence {
      try sequence.validateTransition(
        at: index, initial: first.targets, initialChecked: first.checked, current: targets,
        checked: checked, sameElement: { first.sameElement($0, as: self, $1) })
      guard let selected = try sequence.action(at: index, in: targets, checked: checked)
      else { return nil }
      action = selected
    } else {
      var routed = try Router.route(text, in: targets)
      if (input == .single || input == .production) && routed == nil {
        routed = try EnglishCommand.route(text, in: targets)
      }
      guard let chosen = routed else { throw Problem("no-click") }
      action = chosen
    }
    guard case .click(let id) = action, let target = targets.first(where: { $0.id == id })
    else { throw Problem("no-click") }
    try TargetCheck.verify(Step(action), text: text, targets: targets)
    if input == .literal && Router.query(text)?.label != target.token {
      throw Problem("nonliteral")
    }
    let review =
      sequence?.steps[index].requiresApproval == true
      || ViewIntent.needsClickReview(
        action, targets: targets, inferred: false, navigationAllowed: false)
    return Decision(target: target, review: review)
  }
}

enum Input: String, CaseIterable, Codable {
  case original, single, production, literal

  /// Normalize explicit English click/selection clauses only. No access to the UI.
  func commands(for instruction: String) -> [String] {
    guard self == .literal else { return [instruction] }
    let sentence = instruction.hasSuffix(".") ? String(instruction.dropLast()) : instruction
    if let match = sentence.wholeMatch(
      of: #/Select ([a-zA-Z0-9]+(?:, [a-zA-Z0-9]+)*) and click (.+)/#)
    {
      let names = match.1 == "nothing" ? [] : String(match.1).components(separatedBy: ", ")
      return (names + [String(match.2)]).map { "Click " + $0 }
    }
    return sentence.components(separatedBy: ", then ").map { clause in
      if let quoted = clause.wholeMatch(
        of:
          #/[Cc]lick (?:on )?(?:the )?(?:(?:link|button(?: in the dialog box)? labeled) )?"([^"]+)"(?: button)?/#
      ) {
        return "Click " + quoted.1
      }
      if let plain = clause.wholeMatch(of: #/[Cc]lick (?:on |button )(.+)/#) {
        return "Click " + plain.1
      }
      return clause
    }
  }
}
