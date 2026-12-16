import Foundation

/// Evaluate ONLY draft text compatibility. No network or executor. The mock
/// returns a distinct placeholder per branch so the production overlap state
/// machine can reveal which request would survive under ideal model output.
struct Revision: Decodable {
  let at: Double
  let words: String
  let hint: Bool?
}
struct Recording: Decodable {
  let partials: [Revision]
  let final: Revision
}
struct Coverage: Encodable {
  let mode: String
  let source: String
  let launches: Int
  let lead: Double
  let start: Double
}

@main @MainActor enum TraceLead {
  static let labels = ["增加", "减少", "重置", "全部", "今天", "已加星标", "未完成", "已完成"]
    .enumerated().map { Target($0.offset + 1, $0.element, "AXButton", .zero) }
  static func placeholder(_ ms: Double) -> Overlap.Operation {
    { p in
      PlanTimes(
        Step(.click(1)), start: ms, first: nil, end: ms,
        choices: p.groups.indices.map { Step(.click($0 + 1)) })
    }
  }
  static func measure(_ sample: Recording, mode: OverlapMode) async throws -> Coverage {
    #if EMV_041
      let window = Overlap(mode)
    #else
      let views = CommandLine.arguments.contains("--views")
      let window = Overlap(mode, policy: views ? .selective : .classic)
    #endif
    let final = sample.final
    var latest = ""
    for event in sample.partials {
      precondition(event.at <= final.at)
      if event.hint == true {
        // Offline counterfactual only. A second recognizer may suggest the
        // first bounded vocabulary. It cannot revise or finalize a command.
        guard mode == .predict, window.launches == 0,
          event.words.hasPrefix(latest),
          !Branches.forecast(event.words, targets: labels).isEmpty
        else { continue }
      } else {
        latest = event.words
      }
      do {
        #if EMV_041
          let instant = try Router.route(event.words, in: labels)
        #else
          let instant = try Router.preview(event.words, in: labels)
        #endif
        if instant != nil {
          window.discard()
          continue
        }
      } catch {
        window.discard()
        continue
      }
      let candidate = (mode == .predict ? NavigationPair.leading(event.words) : nil) ?? event.words
      guard Spoken.eligible(candidate) else {
        window.discard()
        continue
      }
      window.offer(candidate, targets: labels, predicted: nil, operation: placeholder(event.at))
    }
    let first = NavigationPair.parse(final.words)?.first ?? final.words
    #if !EMV_041
      if views, (try? ViewIntent.resolve(first, in: labels)) != nil {
        window.discard()
        return Coverage(
          mode: mode.rawValue, source: "view", launches: window.launches, lead: 0, start: final.at)
      }
    #endif
    let ready = try await window.resolve(
      first, sameContext: true, operation: placeholder(final.at))
    return Coverage(
      mode: mode.rawValue, source: window.source.rawValue, launches: window.launches,
      lead: final.at - ready.start, start: ready.start)
  }
  static func main() async throws {
    let reader = JSONDecoder()
    let writer = JSONEncoder()
    while let line = readLine() {
      let sample = try reader.decode(Recording.self, from: Data(line.utf8))
      var results = [Coverage]()
      for mode in [OverlapMode.exact, .predict] {
        results.append(try await measure(sample, mode: mode))
      }
      print(String(decoding: try writer.encode(results), as: UTF8.self))
    }
  }
}
