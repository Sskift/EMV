import AppKit
import VoiceCore
import WebKit

private struct Episode: Codable {
  let task: String
  let seed: Int
  let input: Input
  let instruction: String
  let controls: [Observation.Control]
  let commands: [String]
  let clicks, simulatedReviews, skipped: [Int]
  let desktop: Bool
  let error: String?
  let score: Surface.Score
  var passed: Bool { !score.forced && score.raw == 1 && error == nil }

  @MainActor static func run(_ surface: Surface, task: String, seed: Int, input: Input) async throws
    -> Episode
  {
    try await surface.begin(seed)
    let first = try await surface.observe()
    var commands = input.commands(for: first.instruction)
    var clicks = [Int]()
    var reviews = [Int]()
    var skipped = [Int]()
    var desktop = false
    var sequence: ExplicitSequence?
    var failure: String?
    if input == .production {
      do {
        guard case .desktop(let phrase, nil, nil) = RequestRouter.classify(first.instruction)
        else { throw Problem("not-desktop") }
        desktop = true
        commands = [phrase]
        if try Router.route(phrase) == nil, let plan = try ExplicitSequence.parse(phrase) {
          sequence = plan
          commands = plan.steps.map(\.command)
          try plan.preflight(in: first.targets, checked: first.checked)
        }
      } catch { failure = error.localizedDescription }
    }
    for (index, command) in commands.enumerated() {
      if failure != nil { break }
      let ui = index == 0 ? first : try await surface.observe()
      guard ui.instruction == first.instruction else {
        failure = "changed-ui"
        break
      }
      let decision: Observation.Decision
      do {
        guard
          let step = try ui.decision(
            command, input: input, sequence: sequence, at: index, from: first)
        else {
          skipped.append(index + 1)
          continue
        }
        decision = step
      } catch {
        failure = error.localizedDescription
        break
      }
      // Simulated authorization applies only to the isolated synthetic page.
      if decision.review, let sequence {
        let reviewed = try await surface.observe()
        do {
          guard
            let next = try reviewed.decision(
              command, input: input, sequence: sequence, at: index, from: first),
            ui.sameElement(decision.target.id, as: reviewed, next.target.id)
          else { throw Problem("changed-during-review") }
        } catch {
          failure = error.localizedDescription
          break
        }
      }
      if decision.review { reviews.append(index + 1) }
      try await surface.click(decision.target)
      clicks.append(decision.target.id)
      if let sequence, sequence.steps[index].selection {
        let fresh = try await surface.observe()
        do {
          guard
            try fresh.decision(
              command, input: input, sequence: sequence, at: index, from: first) == nil
          else { throw Problem("selection-not-applied") }
        } catch { failure = error.localizedDescription }
      }
    }
    let score = try await surface.finish()
    return Episode(
      task: task, seed: seed, input: input, instruction: first.instruction,
      controls: first.controls, commands: commands, clicks: clicks, simulatedReviews: reviews,
      skipped: skipped, desktop: desktop, error: failure, score: score)
  }
}

@main enum MiniWoB {
  @MainActor static func main() {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await run()
        exit(0)
      } catch {
        fputs("MiniWoB failed: \(error)\n", stderr)
        exit(1)
      }
    }
    application.run()
  }

  @MainActor private static func run() async throws {
    let args = CommandLine.arguments
    guard args.count == 5, let count = Int(args[3]), (1...1000).contains(count),
      let firstSeed = Int(args[4]), (0...999999).contains(firstSeed)
    else { throw Problem("Expected directory, output path, seed count and first seed") }
    let folder = URL(fileURLWithPath: args[1], isDirectory: true)
    let surface = try await Surface.offline(folder)
    let tasks = [
      "click-button", "click-link", "click-tab", "click-option", "click-checkboxes",
      "click-button-sequence", "click-dialog-2", "click-checkboxes-soft", "click-tab-2",
    ]
    var episodes = [Episode]()
    for task in tasks {
      try await surface.load(task)
      for seed in firstSeed..<(firstSeed + count) {
        let original = try await Episode.run(surface, task: task, seed: seed, input: .original)
        episodes.append(original)
        for input in Input.allCases.dropFirst() {
          let episode = try await Episode.run(surface, task: task, seed: seed, input: input)
          guard original.instruction == episode.instruction, original.controls == episode.controls
          else { throw Problem("Different inputs at \(task) seed \(seed)") }
          episodes.append(episode)
        }
      }
      let rows = episodes.filter { $0.task == task }
      let scores = Input.allCases.map { input in
        "\(input.rawValue) \(rows.filter { $0.input == input && $0.passed }.count)/\(count)"
      }
      print(task, scores.joined(separator: ", "))
      fflush(stdout)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var data = Data()
    for episode in episodes {
      data.append(try encoder.encode(episode))
      data.append(10)
    }
    try data.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
  }
}
