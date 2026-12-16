import Foundation
import VoiceCore

// Only calculate when a proposal could be REUSED. There is no model output,
// focus/target validation, input event, credential, network access or clock.
struct Input: Decodable {
  struct Revision: Decodable {
    var ms: Double
    var text: String
    var predicted: String?
    var finishing: Bool?
  }
  struct Label: Decodable {
    var name: String
    var role: String
  }
  var labels: [Label]
  var partials: [Revision]
  var text: String
  var final: Double
}
struct Result: Encodable {
  var route: String
  var speculative: Int
  var final: Int
  var lead: Double
}
@main @MainActor enum Trigger {
  static func assess(_ r: Input) async throws -> Result {
    let scene = r.labels.enumerated().map {
      Target($0.offset + 1, $0.element.name, $0.element.role, .zero)
    }
    let gate = Overlap(
      .predict, policy: CommandLine.arguments.contains("--previous") ? .views : .selective)
    func model(_ ms: Double) -> Overlap.Operation {
      return { p in
        return PlanTimes(
          Step(.click(1)), start: ms, first: nil, end: ms,
          choices: p.groups.indices.map { Step(.click($0 + 1)) })
      }
    }
    // Only --repeat preloads the known transcript. This is explicitly an
    // upper bound for an identical previously successful utterance in the
    // same still-visible window, never an estimate for first-time commands.
    var memory = RecentPhrases()
    if CommandLine.arguments.contains("--repeat") { memory.record(r.text, now: 0) }
    var latest = ""
    for a in r.partials {
      guard a.ms <= r.final else { throw Problem("out of order") }
      if let guess = a.predicted {
        guard a.text == latest, guess.hasPrefix(Spoken.key(a.text)), guess != Spoken.key(a.text)
        else { continue }
      } else {
        latest = a.text
      }
      do {
        if try Router.preview(a.text, in: scene) != nil {
          gate.discard()
          continue
        }
      } catch {
        gate.discard()
        continue
      }
      let text = NavigationPair.leading(a.text) ?? a.text
      guard Spoken.eligible(text) else {
        gate.discard()
        continue
      }
      let prediction = a.predicted ?? memory.continuation(text, now: a.ms)
      gate.offer(
        text, targets: scene, predicted: prediction, finishing: a.finishing == true,
        operation: model(a.ms))
      await Task.yield()
    }
    defer { gate.cancel() }
    func local(_ label: String) -> Result {
      Result(route: label, speculative: gate.launches, final: 0, lead: 0)
    }
    let leading = NavigationPair.parse(r.text)?.first ?? r.text
    do {
      if let action = try Router.route(r.text, in: scene) {
        return local(action == .stop ? "veto" : "literal")
      }
      if try ViewIntent.resolve(leading, in: scene) != nil { return local("view") }
    } catch { return local("reject") }
    if Router.requiresApproval(r.text) { return local("reject") }
    let result = try await gate.resolve(leading, sameContext: true, operation: model(r.final))
    return Result(
      route: gate.source.rawValue, speculative: gate.launches, final: gate.source == .final ? 1 : 0,
      lead: r.final - result.start)
  }
  static func main() async throws {
    while let line = readLine() {
      let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
      let value = try await assess(input)
      print(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }
  }
}
