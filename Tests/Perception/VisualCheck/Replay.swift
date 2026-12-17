import CoreMedia
import Foundation

@main enum Replay {
  // Independent of timing and decisions. A policy must not be able to tell
  // the two sides of a pair apart using any of the inputs provided here.
  static func check(_ fixture: Fixture) {
    for (a, b) in [
      (Episode.steady, Episode.hiddenSwap), (.steady, .afterLastFrame),
      (.toast, .otherDestination), (.briefCover, .briefRebind),
      (.droppedOK, .droppedChange), (.oldOK, .oldChange),
    ] {
      let x = fixture.make(a)
      let y = fixture.make(b)
      precondition(a.valid != b.valid && x.window == y.window && x.control == y.control)
      precondition(x.stream.count == y.stream.count && x.deadline == y.deadline)
      precondition(x.modal == y.modal && x.sameAXObject == y.sameAXObject)
      func identical(_ p: CMSampleBuffer, _ q: CMSampleBuffer) {
        let m = DisplayUpdate.metadata(of: p)!
        let n = DisplayUpdate.metadata(of: q)!
        precondition(m.tick == n.tick && m.pixelSize == n.pixelSize && m.status == n.status)
        precondition(m.dirty == n.dirty)
        precondition(
          equalPixels(
            CMSampleBufferGetImageBuffer(p)!, CMSampleBufferGetImageBuffer(q)!,
            CGRect(origin: .zero, size: m.pixelSize)))
      }
      identical(x.initial, y.initial)
      for (p, q) in zip(x.stream, y.stream) {
        precondition(p.dropped == q.dropped)
        identical(p.sample, q.sample)
      }
    }
    var sample = fixture.make(.steady)
    let tick = DisplayUpdate.metadata(of: sample.stream.last!.sample)!.tick
    for (deadline, allowed) in [
      (tick - 1, false), (tick + 50_000_000, true),
      (tick + 50_000_001, false),
    ] {
      sample.deadline = deadline
      precondition(measure(sample, .padded).permit == allowed)
    }
  }

  static func main() {
    for seed in 0..<12 { autoreleasepool { check(Fixture(seed)) } }
    print("seed,scale,case,policy,valid,permit,total_ns,final_ns")
    // Two warm-up layouts. Permute cases and rotate the order of the six
    // policies on each repetition. Do not count repeats as new cases.
    for index in -2..<12 {
      let seed = index < 0 ? 12 + index : index
      let fixture = Fixture(seed)
      let cases = Episode.allCases
      let policies = Policy.allCases
      for j in cases.indices {
        autoreleasepool {
          let event = cases[(j * 7 + seed * 5) % cases.count]
          let candidate = fixture.make(event)
          var results = [Policy: [Timing]]()
          for run in 0..<3 {
            for k in policies.indices {
              let mode = policies[(k + seed + j + run) % policies.count]
              results[mode, default: []].append(measure(candidate, mode))
            }
          }
          if index < 0 { return }
          for mode in policies {
            let triplet = results[mode]!
            let middle = triplet.sorted { $0.total < $1.total }[1]
            precondition(triplet.allSatisfy { $0.permit == middle.permit })
            print(
              seed, fixture.scale, event.rawValue, mode.rawValue, event.valid ? 1 : 0,
              middle.permit ? 1 : 0, middle.total, middle.final, separator: ",")
          }
        }
      }
    }
  }
}
