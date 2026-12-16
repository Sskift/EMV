import Foundation
import VoiceCore

// Audio-only stress test. No hypothesis, key, device, network or OS event.
// "pause" is inserted silence *after* a complete fixture incl. its natural tail.
// Variants sweep unknown ASR boundaries independently of prospective dispatch.
@main enum TurnSweep {
  static func end(_ bytes: Data) -> Double {
    var voice = VoiceTail()
    bytes.withUnsafeBytes {
      voice.observe($0.bindMemory(to: Int16.self), blockEnd: Double(bytes.count) / 32)
    }
    return voice.end!
  }
  static func evaluate(_ data: Data, boundary: Double, proposed: Double, frame: Int) -> (
    String, Double, Double
  ) {
    let gate = CorrectionFence()
    gate.begin()
    var ticket: CorrectionFence.Ticket?
    for i in stride(from: 0, to: data.count, by: frame * 32) {
      let stop = min(i + frame * 32, data.count)
      if CommandLine.arguments.contains("--capture") {
        data[i..<stop].withUnsafeBytes {
          gate.observeCaptured($0.bindMemory(to: Int16.self))
        }
      }
      gate.observe(data[i..<stop])
      let time = Double(stop) / 32
      if time < proposed { continue }
      if ticket == nil {
        gate.speechEnded(boundary)
        ticket = gate.ticket()
      }
      let s = gate.state(ticket)
      if s != .wait {
        return (String(describing: s), time, ticket?.acousticEnd ?? -1)
      }
    }
    return ("timeout", 0, -1)
  }
  static func main() throws {
    let samples = URL(fileURLWithPath: CommandLine.arguments[1])
    func value(_ key: String) throws -> Data {
      let d = try Data(contentsOf: samples.appendingPathComponent(key + ".pcm"))
      guard d.count > 3200, d.count <= 320000, d.count % 2 == 0 else { throw Problem("bad input") }
      return d
    }
    print(
      "clip,next,gap_ms,boundary_offset_ms,arrival_ms,frame_ms,outcome,decision_from_last_ms,ticket_error_ms"
    )
    for voice in ["Ti", "Me", "Ed"] {
      let suffixes = try [29, 35, 43].map { (voice + String($0), try value(voice + String($0))) }
      for j in 1...28 {
        let key = voice + String(format: "%02d", j)
        let data = try value(key)
        let last = end(data)
        let next = suffixes[(j - 1) % suffixes.count]
        for pause in [-1, 180, 220, 300, 400, 500, 550, 650, 800] {
          let p =
            pause < 0
            ? data + Data(count: 32000 * 2)
            : data + Data(count: pause * 32) + next.1 + Data(count: 32000)
          for delta in [0, 100, 200] {
            for start in [320, 560, 820] {
              for frame in [10, 20] {
                let outcome = evaluate(
                  p, boundary: last + Double(delta), proposed: last + Double(start), frame: frame)
                print(
                  key, pause < 0 ? "" : next.0, pause, delta, start, frame, outcome.0,
                  String(format: "%.3f", outcome.1 - last),
                  String(format: "%.3f", outcome.2 - last), separator: ",")
              }
            }
          }
        }
      }
    }
  }
}
