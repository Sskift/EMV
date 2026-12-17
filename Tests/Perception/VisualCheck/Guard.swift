import CoreMedia
import CoreVideo
import Foundation

enum Policy: String, CaseIterable {
  case ax, timing, whole, latest, box, padded
}

struct Arrival {
  let sample: CMSampleBuffer
  let dropped: Bool
}

/// Inputs available to the check. There are no event names, expected outcomes,
/// rendered labels or substitute click coordinates. Samples are immutable.
struct Candidate {
  let initial: CMSampleBuffer
  let window: CGRect
  let control: CGRect
  let stream: [Arrival]
  var deadline: UInt64
  let sameAXObject: Bool
  let modal: Bool

  var authorized: Bool { sameAXObject && !modal }
}

/// Compare the active BGRA bytes only, with each buffer's own row stride.
func equalPixels(_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ box: CGRect) -> Bool {
  guard !box.isEmpty, !box.isNull, box == box.integral, box.minX >= 0, box.minY >= 0,
    CVPixelBufferGetPixelFormatType(a) == kCVPixelFormatType_32BGRA,
    CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_32BGRA,
    Int(box.maxX) <= CVPixelBufferGetWidth(a), Int(box.maxY) <= CVPixelBufferGetHeight(a),
    Int(box.maxX) <= CVPixelBufferGetWidth(b), Int(box.maxY) <= CVPixelBufferGetHeight(b),
    CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess
  else { return false }
  defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
  guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
  defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
  guard let x = CVPixelBufferGetBaseAddress(a), let y = CVPixelBufferGetBaseAddress(b)
  else { return false }
  let strideA = CVPixelBufferGetBytesPerRow(a)
  let strideB = CVPixelBufferGetBytesPerRow(b)
  let offset = Int(box.minX) * 4
  let length = Int(box.width) * 4
  for row in Int(box.minY)..<Int(box.maxY) {
    if memcmp(x + row * strideA + offset, y + row * strideB + offset, length) != 0 {
      return false
    }
  }
  return true
}

private struct Watch {
  var damage = DisplayDamage()
  var reference: CVPixelBuffer?
  var latest: CVPixelBuffer?
  var lastFrame: UInt64 = 0
  var region = CGRect.null
  var veto = false

  mutating func start(_ c: Candidate, mode: Policy) {
    guard let first = DisplayUpdate.metadata(of: c.initial), first.status == .frame,
      damage.receive(first) == .fullRefresh, let job = damage.begin(padding: .zero),
      damage.finish(job, recognized: true),
      let image = CMSampleBufferGetImageBuffer(c.initial),
      !c.control.isEmpty, c.window.contains(c.control)
    else {
      veto = true
      return
    }
    let scale = first.pixelSize.width / c.window.width
    guard scale == 1 || scale == 2, first.pixelSize.height == scale * c.window.height else {
      veto = true
      return
    }
    let bounds = CGRect(origin: .zero, size: first.pixelSize)
    let local = c.control.offsetBy(dx: -c.window.minX, dy: -c.window.minY)
    let pad = mode == .box ? 0.0 : 4.0
    let pixels = local.insetBy(dx: -pad, dy: -pad)
      .applying(CGAffineTransform(scaleX: scale, y: scale)).integral
    region = mode == .whole ? bounds : pixels.intersection(bounds)
    reference = image
    lastFrame = first.tick
  }

  mutating func receive(_ event: Arrival, mode: Policy) {
    guard !veto else { return }
    guard let change = DisplayUpdate.metadata(of: event.sample) else {
      veto = true
      return
    }
    switch damage.receive(change, dropped: event.dropped) {
    case .fullRefresh, .stop:
      veto = true
      return
    case .unchanged, .refresh: break
    }
    // Idle metadata cannot make old pixels fresh. Recompare even when a
    // complete frame claims no dirty rectangles: notifications can be wrong.
    guard change.status == .frame else { return }
    lastFrame = change.tick
    if mode == .timing { return }
    guard let current = CMSampleBufferGetImageBuffer(event.sample), let reference else {
      veto = true
      return
    }
    if mode == .latest {
      latest = current
    } else {
      veto = !equalPixels(reference, current, region)
    }
  }

  func permit(_ c: Candidate, mode: Policy) -> Bool {
    guard c.authorized else { return false }
    // The fixture supplies display timestamps normalized to nanoseconds.
    guard !veto, c.deadline >= lastFrame, c.deadline - lastFrame <= 50_000_000 else { return false }
    if mode == .latest {
      guard let reference, let latest else { return false }
      return equalPixels(reference, latest, region)
    }
    return true
  }
}

struct Timing {
  let permit: Bool
  let total: UInt64
  let final: UInt64
}

/// The two intervals share one boundary. A veto is permanent for this old
/// candidate. A replacement observation would need a separate AX decision.
@inline(never) func measure(_ c: Candidate, _ mode: Policy) -> Timing {
  let t0 = DispatchTime.now().uptimeNanoseconds
  var watch: Watch?
  if mode != .ax {
    var w = Watch()
    w.start(c, mode: mode)
    for event in c.stream { w.receive(event, mode: mode) }
    watch = w
  }
  let t1 = DispatchTime.now().uptimeNanoseconds
  let allowed = watch?.permit(c, mode: mode) ?? c.authorized
  let t2 = DispatchTime.now().uptimeNanoseconds
  return Timing(permit: allowed, total: t2 - t0, final: t2 - t1)
}
