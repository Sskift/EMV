import Foundation
import VoiceCore

// Stress a known 320 ms idle prefix, stationary synthetic room noise and
// quieter second speakers. No recording or interaction. The filter below
// is an experimental comparison only. It cannot be selected by EMV.
@main enum NoiseTurns {
  struct Mixer {
    private var seed: UInt64 = 0x245af3
    mutating func noise(_ n: Int, rms: Int) -> [Int16] {
      if rms == 0 { return .init(repeating: 0, count: n) }
      return (0..<n).map { _ in
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let x = Int(seed >> 48) - 32768
        return Int16(clamping: (x * 1732 * rms) / 32_768_000)
      }
    }
  }
  static func compose(_ noise: [Int16], _ signal: [Int16], gain: Int = 100) -> [Int16] {
    precondition(signal.count <= noise.count)
    var mix = Array(noise.prefix(signal.count))
    for i in mix.indices { mix[i] = Int16(clamping: Int(mix[i]) + Int(signal[i]) * gain / 100) }
    return mix
  }
  static func rms(_ block: ArraySlice<Int16>) -> Double {
    let power = block.reduce(0.0) { $0 + Double($1) * Double($1) }
    return (power / Double(block.count)).squareRoot()
  }
  static func inspect(_ input: [Int16], _ end: Double, filter: Bool) -> String {
    let gate = CorrectionFence()
    gate.begin()
    let base = filter ? rms(input.prefix(320 * 16)) * 1.35 : 0
    var ticket: CorrectionFence.Ticket?
    let silent = [Int16](repeating: 0, count: 160)
    for i in stride(from: 0, to: input.count - 159, by: 160) {
      let frame = input[i..<i + 160]
      if filter && rms(frame) <= base {
        silent.withUnsafeBufferPointer { gate.observeCaptured($0) }
      } else {
        frame.withUnsafeBufferPointer { gate.observeCaptured($0) }
      }
      let t = Double(i + 160) / 16
      if t < end + 420 { continue }
      if ticket == nil {
        gate.speechEnded(end + 100)
        ticket = gate.ticket()
      }
      switch gate.state(ticket) {
      case .ready: return "ready"
      case .resumed: return "resumed"
      case .unavailable: return "unavailable"
      case .wait: if t > end + 1470 { return "timeout" }
      }
    }
    return "timeout"
  }
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    func pcm(_ id: String) throws -> [Int16] {
      let data = try Data(contentsOf: root.appendingPathComponent(id + ".pcm"))
      guard data.count % 2 == 0 && data.count > 3200 else { throw Problem("clip") }
      return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }
    print("rms,gap_ms,correction_pct,method,total,ready,resumed,unavailable,timeout")
    for level in [0, 55, 130, 210, 320] {
      var generator = Mixer()
      let noise = generator.noise(16000 * 14, rms: level)
      for gap in [-1, 220, 400, 550] {
        for gain in gap < 0 ? [0] : [100, 25, 10, 4] {
          var counts = [[String: Int](), [String: Int]()]
          for (v, name) in ["Ti", "Ed", "Me"].enumerated() {
            let next = try [29, 35, 43].map { try pcm(name + String($0)) }
            for j in 1...28 {
              let data = try pcm(name + String(format: "%02d", j))
              var detector = VoiceTail()
              data.withUnsafeBufferPointer {
                detector.observe($0, blockEnd: Double(data.count) / 16)
              }
              let last = 320 + detector.end!
              let part = next[(j - 1) % 3]
              let background = Array(noise.dropFirst((j + 28 * v) * 317))
              var signal = [Int16](repeating: 0, count: 320 * 16) + data
              if gap >= 0 {
                signal += [Int16](repeating: 0, count: gap * 16)
                signal += part.prefix(16000).map { Int16(clamping: Int($0) * gain / 100) }
              }
              signal += [Int16](repeating: 0, count: 16000 * 2)
              let mixed = compose(background, signal)
              for which in 0...1 {
                let result = inspect(mixed, last, filter: which == 1)
                counts[which][result, default: 0] += 1
              }
            }
          }
          for (i, totals) in counts.enumerated() {
            print(
              level, gap, gain, i == 0 ? "baseline" : "calibrated", 84,
              totals["ready", default: 0], totals["resumed", default: 0],
              totals["unavailable", default: 0], totals["timeout", default: 0], separator: ",")
          }
        }
      }
    }
  }
}
