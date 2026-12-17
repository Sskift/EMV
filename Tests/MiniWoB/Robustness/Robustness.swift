import AppKit
import VoiceCore
import WebKit

private struct Trial: Codable {
  let task: String
  let seed: Int
  let variant, mode, text, instruction: String
  let refusal: Bool
  let initial: [Observation.Control]
  var after: [Observation.Control]?
  var sent: [String] = []
  var approvals = 0
  var replaced = false
  var error: String?
  var score: Surface.Score?

  @MainActor static func run(
    _ ui: Surface, task: String, seed: Int, prompt: Probe, translated: Bool = false
  ) async throws -> Trial {
    try await ui.begin(seed)
    if translated {
      let source = try await ui.observe()
      try await ui.localize(source, translatedLabels(source))
    }
    let first = try await ui.observe()
    let mode = translated ? "translated" : prompt.mode
    var trial = Trial(
      task: task, seed: seed, variant: prompt.name, mode: mode, text: prompt.text,
      instruction: first.instruction, refusal: prompt.refusal, initial: first.controls)
    do {
      guard case .desktop(let phrase, nil, nil) = RequestRouter.classify(prompt.text) else {
        throw Problem("not-desktop")
      }
      guard try RequestRouter.screenText(phrase) == nil, try Router.route(phrase) == nil
      else { throw Problem("non-pointer") }
      if let q = Router.query(phrase), Router.number(q.label) != nil {
        throw Problem("ordinal-without-overlay")
      }
      let sequence = try ExplicitSequence.parse(phrase)
      try sequence?.preflight(in: first.targets, checked: first.checked)
      let commands = sequence?.steps.map(\.command) ?? [phrase]
      for (index, command) in commands.enumerated() {
        let view = index == 0 ? first : try await ui.observe()
        guard
          let step = try view.decision(
            command, input: .production, sequence: sequence, at: index, from: first)
        else { continue }
        if step.review {
          trial.approvals += 1
          if let sequence {
            if mode.hasPrefix("review-") {
              let change = String(mode.dropFirst(7))
              var target: Target? = step.target
              if change == "undo" || change == "indeterminate" {
                target = view.targets.first { view.checked[$0.id] == true }
              } else if change == "extra" {
                target = view.targets.first { view.checked[$0.id] == false }
              }
              guard let target else { throw FixtureError.missing }
              try await ui.change(change, target)
            }
            let fresh = try await ui.observe()
            if mode.hasPrefix("review-") { trial.after = fresh.controls }
            guard
              let next = try fresh.decision(
                command, input: .production, sequence: sequence, at: index, from: first),
              view.sameElement(step.target.id, as: fresh, next.target.id)
            else { throw Problem("changed-during-review") }
          }
        }
        try await ui.click(step.target)
        trial.sent.append(step.target.role + "|" + step.target.name)
        if let sequence, sequence.steps[index].selection {
          let fresh = try await ui.observe()
          guard
            try fresh.decision(
              command, input: .production, sequence: sequence, at: index, from: first) == nil
          else { throw Problem("selection-not-applied") }
        }
        if index + 2 == commands.count && mode == "early-extra" {
          let latest = try await ui.observe()
          guard let extra = latest.targets.first(where: { latest.checked[$0.id] == false })
          else { throw FixtureError.missing }
          try await ui.change("extra", extra)
          trial.after = try await ui.observe().controls
        }
        if index == 0, mode.hasPrefix("next-"), let sequence {
          guard commands.count == 2,
            let next = try view.decision(
              commands[1], input: .production, sequence: sequence, at: 1, from: first)
          else { throw FixtureError.missing }
          try await ui.change(String(mode.dropFirst(5)), next.target)
          trial.after = try await ui.observe().controls
        }
      }
    } catch let problem as Problem {
      trial.error = problem.localizedDescription
    }
    trial.replaced = try await ui.changedHit()
    trial.score = try await ui.finish()
    return trial
  }
}

private enum FixtureError: Error { case missing }

@main enum Robustness {
  @MainActor static func main() {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await run()
        exit(0)
      } catch {
        fputs("Robustness failed: \(error)\n", stderr)
        exit(1)
      }
    }
    application.run()
  }

  @MainActor private static func run() async throws {
    let args = CommandLine.arguments
    guard args.count == 3 else { throw Problem("Expected fixture directory and output path") }
    let surface = try await Surface.offline(URL(fileURLWithPath: args[1], isDirectory: true))
    let tasks = [
      "click-button", "click-link", "click-tab", "click-dialog-2",
      "click-button-sequence", "click-option", "click-checkboxes",
    ]
    var rows = [Trial]()
    for task in tasks {
      for seed in 2100...2131 {
        try await surface.load(task)
        try await surface.begin(seed)
        let original = try await surface.observe()
        _ = try await surface.finish()
        let requests = try prompts(original.instruction)
        for prompt in requests {
          let trial = try await Trial.run(surface, task: task, seed: seed, prompt: prompt)
          guard trial.initial == original.controls, trial.instruction == original.instruction
          else { throw FixtureError.missing }
          rows.append(trial)
        }
        if task != "click-link" && task != "click-dialog-2" {
          var translatedControls: [Observation.Control]?
          for prompt in try nativePrompts(original) {
            try await surface.load(task)
            let trial = try await Trial.run(
              surface, task: task, seed: seed, prompt: prompt, translated: true)
            guard translatedControls == nil || translatedControls == trial.initial,
              original.instruction == trial.instruction
            else { throw FixtureError.missing }
            translatedControls = trial.initial
            rows.append(trial)
          }
        }
        guard ["click-button-sequence", "click-checkboxes"].contains(task) else { continue }
        for prompt in requests where ["typed", "untyped"].contains(prompt.name) {
          // Inject only when the initial UI really contains a usable pair
          // or a requested checkbox plus an unrequested checkbox.
          let modes: [String]
          if task == "click-button-sequence" {
            guard original.targets.count == 2 else { continue }
            modes = [
              "move", "remove", "duplicate", "disable", "punctuation", "replace-button",
              "replace-link",
            ].map { "next-" + $0 }
          } else {
            // Determine the cohort from the visible prompt, never from policy success.
            let required = original.instruction.components(separatedBy: ", ").count
            guard required <= 4, required < original.checked.count else { continue }
            modes =
              ["undo", "indeterminate", "extra", "duplicate", "replace-button"].map {
                "review-" + $0
              } + ["early-extra"]
          }
          for mode in modes {
            try await surface.load(task)
            let trial = try await Trial.run(
              surface, task: task, seed: seed,
              prompt: Probe(prompt.name, prompt.text, mode))
            guard trial.initial == original.controls, trial.after != nil else {
              throw Problem("Missing fault \(task), seed \(seed), \(mode)")
            }
            rows.append(trial)
          }
        }
      }
      print(task, rows.count)
      fflush(stdout)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var data = Data()
    for row in rows {
      data.append(try encoder.encode(row))
      data.append(10)
    }
    try data.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
  }
}
