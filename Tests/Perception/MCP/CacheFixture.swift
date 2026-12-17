import Dispatch
import Foundation

/// No GUI, timing sleeps, AX, MCP, HTTP or user data. Use a cheap array as
/// the source to expose the bookkeeping cost alongside avoided load counts.
@main
private enum CacheFixture {
  typealias Cache = StateReadCache<Int, Int>
  enum Mode: String, CaseIterable {
    case direct, stable, oneChanged, allChanged
  }

  private static let looks = 120
  private static let samples = 121

  static func main() {
    checkExpiry()
    print("PASS lifetime, unannounced mutation, targeted/full invalidation and capacity")
    print("nodes,mode,looks,loads,hits,p50_us_per_look,p95_us_per_look")
    for count in [160, 750] {
      let rows = Array(1...count)
      var readings = [Mode: [Double]]()
      var counts = [Mode: Int]()
      let modes = Mode.allCases
      for sample in 0..<(samples + 8) {
        // Rotate order. Discard the first eight rounds of all paths.
        for offset in modes.indices {
          let mode = modes[(sample + offset) % modes.count]
          let start = DispatchTime.now().uptimeNanoseconds
          let (loads, total) = run(mode, rows)
          let elapsed = DispatchTime.now().uptimeNanoseconds - start
          precondition(total == count * (count + 1) / 2 * looks)
          counts[mode] = loads
          if sample >= 8 {
            readings[mode, default: []].append(Double(elapsed) / 1000 / Double(looks))
          }
        }
      }
      for mode in modes {
        let values = readings[mode]!.sorted()
        let loads = counts[mode]!
        let p50 = values[samples / 2]
        let p95 = values[Int(ceil(0.95 * Double(samples))) - 1]
        let timing = String(
          format: "%.3f,%.3f", locale: Locale(identifier: "en_US_POSIX"), p50, p95)
        print("\(count),\(mode.rawValue),\(looks),\(loads),\(count * looks - loads),\(timing)")
      }
    }
  }

  @inline(never)
  private static func load(_ source: [Int], _ key: Int) -> Int {
    source[key]
  }

  @inline(never)
  private static func run(_ mode: Mode, _ rows: [Int]) -> (loads: Int, total: Int) {
    var total = 0
    if mode == .direct {
      for _ in 0..<looks {
        for key in rows.indices { total += load(rows, key) }
      }
      return (looks * rows.count, total)
    }
    let cache = Cache()
    var loads = 0
    for i in 0..<looks {
      if mode == .oneChanged { cache.invalidate(i % rows.count) }
      if mode == .allChanged { cache.invalidate() }
      cache.begin(reuse: i > 0, now: Double(i) / 10)
      for key in rows.indices { total += cache.read(key) { load(rows, key) } }
      let cold = i % 4 == 0 || mode == .allChanged
      let expected = cold ? rows.count : (mode == .oneChanged ? 1 : 0)
      precondition(cache.misses == expected && cache.hits == rows.count - expected)
      loads += cache.misses
    }
    return (loads, total)
  }

  private static func checkExpiry() {
    let cache = Cache()
    cache.begin(reuse: false, now: 0)
    precondition(cache.read(0) { 1 } == 1)
    cache.begin(reuse: true, now: 1.999)
    precondition(cache.read(0) { 2 } == 1)  // An unannounced change stays hidden.
    cache.begin(reuse: true, now: 2)
    precondition(cache.read(0) { 2 } == 2 && cache.hits == 0)
    cache.invalidate(0)
    precondition(cache.read(0) { 3 } == 3)
    cache.invalidate()
    precondition(cache.read(0) { 4 } == 4)
    cache.begin(reuse: false, now: 2.1)
    for key in 0...5000 { _ = cache.read(key) { key } }
    precondition(cache.read(4999) { -1 } == 4999)
    precondition(cache.read(5000) { -1 } == -1)
  }
}
