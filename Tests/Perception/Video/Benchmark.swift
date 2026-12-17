import Foundation
import Vision

func matches(_ state: Scene.State, in lines: [Line]) -> Bool {
  guard let (word, box) = state.goal else { return false }
  let candidates = lines.filter { $0.key.contains(word) }
  guard candidates.count == 1, let line = candidates.first,
    line.key == word, line.confidence >= 0.5
  else { return false }
  return box.contains(CGPoint(x: line.box.midX, y: line.box.midY))
}

@main enum Benchmark {
  static func main() throws {
    guard CommandLine.arguments.count == 2 else { throw Failure("Expected new CSV file") }
    let file = URL(fileURLWithPath: CommandLine.arguments[1])
    let frames = Scene.sequence()
    let goals = Scene.State.allCases.filter { $0.goal != nil }
    let rasters = Dictionary(
      uniqueKeysWithValues: Scene.State.allCases.map { ($0, Scene.Raster($0)) })
    // Identical content is represented by separate buffers to avoid
    // a pointer-equality shortcut in memcmp. Drawing is excluded.
    let twins = Dictionary(
      uniqueKeysWithValues: Scene.State.allCases.map { ($0, Scene.Raster($0)) })
    for state in Scene.State.allCases {
      guard let a = rasters[state], let b = twins[state], a.pixels != b.pixels,
        changedTiles(a, b, sampled: false).isNull
      else { throw Failure("Non-deterministic raster") }
    }
    let start = now()
    let initial = try ocr(rasters[.idle]!.image, region: Scene.bounds)
    let cold = now() - start
    guard initial.count >= 10 else { throw Failure("Empty OCR baseline") }
    print("Frames \(frames.count); first OCR \(Double(cold)/1e6) ms; \(initial.count) lines")
    var output =
      "policy,frame,event,state,changed,detect_ns,area_px,ocr_ns,total_ns,hit,stale,first_ocr_ns\n"
    var workers = Policy.allCases.map { Worker($0) }
    for (index, input) in frames.enumerated() {
      let raster = (index.isMultiple(of: 2) ? rasters : twins)[input.state]!
      let changed = index > 0 && frames[index - 1].state != input.state
      // Rotate to avoid repeatedly measuring one policy first.
      for offset in workers.indices {
        try autoreleasepool {
          let p = (index + offset) % workers.count
          let result = try workers[p].update(raster, index: index)
          let worker = workers[p]
          let recognized = goals.filter { matches($0, in: worker.lines) }
          let hit = recognized.contains(input.state)
          let stale = recognized.filter { $0 != input.state }.count
          let area = result.region.isNull ? 0 : Int(result.region.width * result.region.height)
          let fields = [
            worker.policy.rawValue, String(index), String(input.event), input.state.rawValue,
            changed ? "1" : "0", String(result.detectNS), String(area), String(result.ocrNS),
            String(result.totalNS), hit ? "1" : "0", String(stale),
            index == 0 && p == 0 ? String(cold) : "",
          ]
          output += fields.joined(separator: ",") + "\n"
        }
      }
      if index % 100 == 0 {
        print("Processed frame \(index)")
        fflush(stdout)
      }
    }
    try Data(output.utf8).write(to: file, options: .withoutOverwriting)
  }
}
