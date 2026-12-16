import Foundation
import VoiceCore

// Feed the captured PCM and final-arrival offsets back into the same Swift
// gate, without device access. The original build did not log the server's
// audio_end_ms, so sweep several boundaries instead of inventing an exact one.
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count % 4 == 0 else { fatalError("groups of path, firstEnd, ready, expected") }
print("case_no,assumed_boundary_ms,decision_ms,last_speech_ms,outcome")
for offset in stride(from: 0, to: arguments.count, by: 4) {
  let file = URL(fileURLWithPath: arguments[offset])
  let raw = try Data(contentsOf: file) + Data(count: 32000)
  let first = Double(arguments[offset + 1])!
  let ready = Double(arguments[offset + 2])!
  for delta in [0.0, 100, 200] {
    let monitor = CorrectionFence()
    monitor.begin()
    var ticket: CorrectionFence.Ticket?
    var decision = "none"
    var when = 0
    for i in stride(from: 0, to: raw.count, by: 640) {
      let end = min(raw.count, i + 640)
      monitor.observe(raw[i..<end])
      when = end / 32
      if Double(when) < ready { continue }
      if ticket == nil {
        monitor.speechEnded(first + delta)
        ticket = monitor.ticket()
      }
      let state = monitor.state(ticket)
      if state == .wait { continue }
      decision = String(describing: state)
      break
    }
    print(
      offset / 4 + 1, Int(first + delta), when, Int(ticket?.acousticEnd ?? 0), decision,
      separator: ",")
    if decision != arguments[offset + 3] { exit(3) }
  }
}
