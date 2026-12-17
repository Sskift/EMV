import CoreGraphics
import Foundation

enum Feed: String, CaseIterable {
  case original, dense

  var frames: [Scene.Frame] {
    if self == .original { return Scene.sequence() }
    var sequence = [Scene.Frame]()
    for f in Scene.sequence() {
      if f.event > 0 {
        sequence.append(f)
      } else if sequence.count < 5
        || (sequence.last?.event ?? 0) > 0 && sequence.last!.event.isMultiple(of: 4)
      {
        sequence.append(f)
      }
    }
    return sequence
  }
}

func instant(_ i: Int) -> UInt64 { UInt64(i) * 1_000_000_000 / UInt64(Scene.fps) }

struct Images: @unchecked Sendable {
  // Keep producer and consumer off each other's CGContext, with immutable
  // identical content verified before the real-time experiment begins.
  private let copies = (0..<4).map { _ in
    Dictionary(uniqueKeysWithValues: Scene.State.allCases.map { ($0, Scene.Raster($0)) })
  }
  init() throws {
    for state in Scene.State.allCases {
      let first = copies[0][state]!
      for group in copies.dropFirst() {
        guard changedTiles(first, group[state]!, sampled: false).isNull else {
          throw Failure("Raster mismatch")
        }
      }
    }
  }
  func read(_ state: Scene.State, at index: Int, producer: Bool) -> Scene.Raster {
    copies[(producer ? 2 : 0) + index % 2][state]!
  }
}

func produce(_ source: Mailbox, frames: [Scene.Frame], images: Images, origin: UInt64) {
  #if !CONTROL_PROBE
    let timer = DispatchSemaphore(value: 0)
  #endif
  var previous: Scene.Raster?
  var version = 0
  for (i, frame) in frames.enumerated() {
    #if CONTROL_PROBE
      waitForInput(origin + instant(i))
    #else
      _ = timer.wait(timeout: DispatchTime(uptimeNanoseconds: origin + instant(i)))
    #endif
    let arrived = now()
    let image = images.read(frame.state, at: i, producer: true)
    let dirty = previous.map { changedTiles($0, image, sampled: false) } ?? Scene.bounds
    if !dirty.isNull { version += 1 }
    source.put(
      index: i, version: version, image: images.read(frame.state, at: i, producer: false),
      dirty: dirty, arrived: arrived)
    previous = image
  }
  source.end()
}

func hit(_ state: Scene.State, _ lines: [Line]) -> Bool {
  guard let (word, box) = state.goal else { return false }
  let candidates = lines.filter { $0.key.contains(word) }
  guard candidates.count == 1, let line = candidates.first,
    line.key == word, line.confidence >= 0.5
  else { return false }
  return box.contains(CGPoint(x: line.box.midX, y: line.box.midY))
}

func area(_ r: CGRect) -> String {
  String(r.isNull ? 0 : Int(r.width * r.height))
}

func trial(_ mode: Approach, feed: Feed, round: Int, images: Images) throws -> String {
  let frames = feed.frames
  var reader = Reader()
  let source = Mailbox(fifo: mode == .fifo)
  var output = [Int: Outcome]()
  let origin = now() + 30_000_000
  DispatchQueue.global(qos: .userInitiated).async {
    produce(source, frames: frames, images: images, origin: origin)
  }
  while let sample = source.take() {
    let result = try autoreleasepool { try reader.update(sample, mode: mode, source: source) }
    output[sample.index] = result
  }
  // Score only after the run. No expected input or visibility deadline is
  // passed to the consumer. Every replaced input still gets a trace row.
  var records = ""
  let logs = source.entries()
  var timely = Set<Int>()
  for (i, frame) in frames.enumerated() {
    let input = logs[i]
    var fields = [
      String(round), feed.rawValue, mode.rawValue, String(i), frame.state.rawValue,
      String(frame.event), String(input.version), String(input.arrived - origin),
      String(input.enqueued - origin),
    ]
    if let outcome = output[i] {
      let end =
        frames.indices.dropFirst(i + 1).first { frames[$0].state != frame.state } ?? frames.count
      let expired =
        outcome.latestVersion != input.version || outcome.finished >= origin + instant(end)
      let recognized = hit(frame.state, outcome.lines)
      let stale = Scene.State.allCases.filter { $0 != frame.state && hit($0, outcome.lines) }.count
      if recognized && !expired { timely.insert(frame.event) }
      fields += [
        String(outcome.baseline), area(outcome.sample.dirty), area(outcome.delta),
        area(outcome.region), String(outcome.started - origin), String(outcome.ocrNS),
        String(outcome.finished - origin), String(outcome.latestVersion),
        recognized ? "1" : "0", String(stale), expired ? "expired" : "current",
      ]
    } else {
      fields += Array(repeating: "", count: 10) + ["replaced"]
    }
    records += fields.joined(separator: ",") + "\n"
  }
  print(
    "Round \(round), \(feed.rawValue) \(mode.rawValue): \(timely.count)/24 timely, \(frames.count-output.count) replaced"
  )
  fflush(stdout)
  return records
}

@main enum Stream {
  static func main() throws {
    guard CommandLine.arguments.count == 2 else { throw Failure("Expected new output file") }
    let images = try Images()
    let initial = try ocr(images.read(.idle, at: 0, producer: false).image, region: Scene.bounds)
    guard initial.count >= 10 else { throw Failure("Empty initial OCR") }
    var output =
      "round,feed,mode,frame,state,event,version,arrived_ns,enqueued_ns,baseline,merged_px,delta_px,crop_px,start_ns,ocr_ns,end_ns,return_version,match,stale,status\n"
    #if CONTROL_PROBE
      let modes: [Approach] = [.edges, .focus]
    #else
      let modes = Approach.allCases
    #endif
    for round in 0..<3 {
      for offset in modes.indices {
        let method = modes[(round + offset) % modes.count]
        for feed in Feed.allCases {
          output += try trial(method, feed: feed, round: round + 1, images: images)
        }
      }
    }
    try Data(output.utf8).write(
      to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .withoutOverwriting)
  }
}
