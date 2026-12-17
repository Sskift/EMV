import CoreGraphics
import Foundation

// A successful reading of one goal says little about other text that
// disappeared from the cache. Compare each directed transition against a
// fresh full-window OCR result. Full-window OCR is itself imperfect.
func agrees(_ item: Line, _ other: Line) -> Bool {
  item.key == other.key && abs(item.box.midX - other.box.midX) <= 6
    && abs(item.box.midY - other.box.midY) <= 6
}

func strong(_ lines: [Line]) -> [Line] {
  lines.filter { $0.confidence >= 0.5 && !$0.key.isEmpty }
}

func score(reference: [Line], lines: [Line]) -> (Int, Int) {
  var remaining = strong(lines)
  var matched = 0
  for r in strong(reference) {
    if let i = remaining.firstIndex(where: { agrees(r, $0) }) {
      matched += 1
      remaining.remove(at: i)
    }
  }
  return (matched, remaining.count)
}

// This is an offline audit only. Carry forward a lost line if the expanded
// rectangle is byte-identical in the two images and was not already matched.
// Text continuity alone never establishes the identity of a clickable control.
func recover(_ original: [Line], _ candidate: [Line], _ old: Scene.Raster, _ new: Scene.Raster)
  -> [Line]
{
  let a = old.pixels
  let b = new.pixels
  var revised = candidate
  for line in strong(original) {
    let area = line.box.insetBy(dx: -6, dy: -6).integral.intersection(Scene.bounds)
    if area.isEmpty || revised.contains(where: { $0.box.intersects(line.box) }) { continue }
    let equal = (Int(area.minY)..<Int(area.maxY)).allSatisfy { y in
      let offset = y * Scene.width + Int(area.minX)
      return memcmp(a + offset, b + offset, Int(area.width) * 4) == 0
    }
    if equal { revised.append(line) }
  }
  return revised
}

func feed(
  _ image: Scene.Raster, index: Int, dirty: CGRect, reader: inout Reader,
  mode: Approach
) throws -> Outcome {
  let source = Mailbox(fifo: false)
  source.put(index: index, version: index + 1, image: image, dirty: dirty, arrived: now())
  source.end()
  return try reader.update(source.take()!, mode: mode, source: source)
}

@main enum Context {
  static func main() throws {
    guard CommandLine.arguments.count == 2 else { throw Failure("Expected new CSV file") }
    let states = Scene.State.allCases
    let images = Dictionary(uniqueKeysWithValues: states.map { ($0, Scene.Raster($0)) })
    var baseline = [Scene.State: Reader]()
    var references = [Scene.State: [Line]]()
    for state in states {
      var reader = Reader()
      let outcome = try feed(
        images[state]!, index: 0, dirty: Scene.bounds, reader: &reader, mode: .latest)
      references[state] = outcome.lines
      baseline[state] = reader
    }
    var output = "from,to,mode,reference,matched,extra,recovered_matched,recovered_extra\n"
    #if CONTROL_PROBE
      let modes = [Approach.focus]
    #else
      let modes = [Approach.latest, Approach.edges]
    #endif
    for previous in states {
      for next in states where previous != next {
        let a = images[previous]!
        let b = images[next]!
        let delta = changedTiles(a, b, sampled: false)
        for mode in modes {
          try autoreleasepool {
            var reader = baseline[previous]!
            let result = try feed(b, index: 1, dirty: delta, reader: &reader, mode: mode)
            let full = references[next]!
            let raw = score(reference: full, lines: result.lines)
            let restored = recover(references[previous]!, result.lines, a, b)
            let after = score(reference: full, lines: restored)
            let fields = [
              previous.rawValue, next.rawValue, mode.rawValue,
              String(strong(full).count), String(raw.0), String(raw.1),
              String(after.0), String(after.1),
            ]
            output += fields.joined(separator: ",") + "\n"
          }
        }
      }
    }
    try Data(output.utf8).write(
      to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .withoutOverwriting)
  }
}
