import CoreGraphics
import Foundation

enum Approach: String, CaseIterable {
  case fifo, latest, edges
  #if CONTROL_PROBE
    case focus
  #endif
}

struct Sample {
  let index: Int
  let version: Int
  let image: Scene.Raster
  let dirty: CGRect
  let arrived, enqueued: UInt64
}

// Feed every arrival, but a busy latest-only consumer has at most one
// waiting sample. Dirty regions are accumulated across replaced samples.
final class Mailbox: @unchecked Sendable {
  private let lock = NSCondition()
  private var pending = [Sample]()
  struct Entry {
    let arrived, enqueued: UInt64
    let version: Int
  }
  private var history = [Entry]()
  private var closed = false
  private var newestVersion = 0
  private let fifo: Bool
  init(fifo: Bool) { self.fifo = fifo }

  func put(index: Int, version: Int, image: Scene.Raster, dirty: CGRect, arrived: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    newestVersion = version
    let combined: CGRect
    if !fifo, let old = pending.popLast() {
      combined = old.dirty.union(dirty)
    } else {
      combined = dirty
    }
    pending.append(
      Sample(
        index: index, version: version, image: image, dirty: combined,
        arrived: arrived, enqueued: now()))
    history.append(Entry(arrived: arrived, enqueued: pending.last!.enqueued, version: version))
    lock.signal()
  }

  func entries() -> [Entry] {
    lock.lock()
    defer { lock.unlock() }
    precondition(closed)
    return history
  }

  func take() -> Sample? {
    lock.lock()
    defer { lock.unlock() }
    while pending.isEmpty && !closed { lock.wait() }
    return pending.isEmpty ? nil : pending.removeFirst()
  }

  func observeVersion() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return newestVersion
  }

  func end() {
    lock.lock()
    defer { lock.unlock() }
    closed = true
    lock.signal()
  }
}

// Find edges that exist in the NEW picture and touch changed pixels.
// A removed button can leave a large blank area. That area must invalidate
// cached text, but it need not enlarge the new crop. Fall back when uncertain.
func currentEdges(_ old: Scene.Raster, _ new: Scene.Raster, _ delta: CGRect) -> CGRect {
  let a = old.pixels
  let b = new.pixels
  let w = Scene.width
  var left = w
  var right = -1
  var top = Scene.height
  var bottom = -1
  for y in Int(delta.minY)..<Int(delta.maxY) {
    for x in Int(delta.minX)..<Int(delta.maxX) {
      let k = y * w + x
      let c = b[k]
      if a[k] == c { continue }
      if (x > 0 && c != b[k - 1]) || (y > 0 && c != b[k - w])
        || (x + 1 < w && c != b[k + 1]) || (y + 1 < Scene.height && c != b[k + w])
      {
        left = min(left, x)
        right = max(right, x)
        top = min(top, y)
        bottom = max(bottom, y)
      }
    }
  }
  if right < left || bottom < top { return delta }
  return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
}

struct Outcome {
  let sample: Sample
  let baseline: Int
  let delta, region: CGRect
  let started, ocrNS, finished: UInt64
  let latestVersion: Int
  let lines: [Line]
}

struct Reader {
  private var previous: Sample?
  private var lines = [Line]()

  // No fixture labels, event schedules or target coordinates enter the reader.
  mutating func update(_ sample: Sample, mode: Approach, source: Mailbox) throws -> Outcome {
    let started = now()
    let reference = previous
    // Recompare to the last frame actually processed, not the last arrival.
    let delta =
      reference.map { changedTiles($0.image, sample.image, sampled: false) } ?? Scene.bounds
    guard delta.isNull || sample.dirty.contains(delta) else { throw Failure("Lost dirty region") }
    var region = CGRect.null
    var ocrNS: UInt64 = 0
    if !delta.isNull {
      if mode != .fifo && mode != .latest, let reference {
        let edges = currentEdges(reference.image, sample.image, delta)
        let context = lines.filter { $0.box.intersects(edges) }.reduce(edges) { $0.union($1.box) }
        region = context.insetBy(dx: -12, dy: -12).integral.intersection(Scene.bounds)
        #if CONTROL_PROBE
          if mode == .focus, let box = filledRegion(reference.image, sample.image, delta) {
            region = box
          }
        #endif
      } else {
        region = delta.insetBy(dx: -112, dy: -24).intersection(Scene.bounds)
      }
      let start = now()
      let fresh = try ocr(sample.image.image, region: region)
      ocrNS = now() - start
      lines.removeAll { $0.box.intersects(delta) }
      lines += fresh.filter { $0.box.intersects(delta) }
    }
    // Private context only. Older observations are never offered as fresh.
    previous = sample
    let version = source.observeVersion()
    return Outcome(
      sample: sample, baseline: reference?.index ?? -1, delta: delta, region: region,
      started: started, ocrNS: ocrNS, finished: now(), latestVersion: version, lines: lines)
  }
}
