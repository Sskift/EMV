import Foundation

extension CGPoint {
  func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

// CursorView draws in AppKit's unflipped coordinates. Its tip is (0, 0), so
// this representative tail must point back to the tip with negative x and
// positive y. Rotation by (heading - naturalPointerAngle) aligns that vector
// with the direction of travel.
let pointerTailOffset = CGPoint(x: 20, y: -23)
let naturalPointerAngle: CGFloat = atan2(-pointerTailOffset.y, -pointerTailOffset.x)
let pointerClickDuration = 320.0
private let pointerHeadingSettleDuration = 320.0
private let pointerMaximumTurnSpeed = CGFloat(900) * .pi / 180

/// All positions are AppKit global coordinates and all times are milliseconds.
/// These value types deliberately have no dependency on a window, run loop or clock.
struct PointerSample {
  var position: CGPoint
  var velocity: CGPoint
  var progress: Double
}

struct PointerFrame {
  var position: CGPoint
  var heading: CGFloat
  var progress: Double
  var clickProgress: Double
}

struct PointerFlight {
  var start: CGPoint
  var end: CGPoint
  var began: Double
  var duration: Double
  var startVelocity: CGPoint
  var arc: CGFloat

  var distance: CGFloat { start.distance(to: end) }
  var ends: Double { began + duration }

  func sample(at time: Double) -> PointerSample {
    guard duration > 0, time > began, time < ends else {
      if time >= ends || duration <= 0 {
        return PointerSample(position: end, velocity: CGPoint(x: 0, y: 0), progress: 1)
      }
      return PointerSample(position: start, velocity: startVelocity, progress: 0)
    }
    let seconds = CGFloat(duration / 1000)
    let u = CGFloat((time - began) / duration)
    let u2 = u * u
    let u3 = u2 * u
    let h00 = 2 * u3 - 3 * u2 + 1
    let h10 = u3 - 2 * u2 + u
    let h01 = -2 * u3 + 3 * u2
    let momentum = CGPoint(x: startVelocity.x * seconds, y: startVelocity.y * seconds)
    let dx = end.x - start.x
    let dy = end.y - start.y
    var x = h00 * start.x + h10 * momentum.x + h01 * end.x
    var y = h00 * start.y + h10 * momentum.y + h01 * end.y

    // A small perpendicular bow softens an otherwise mechanical straight line.
    // sin² and its derivative are both zero at the endpoints, so retargeting
    // never changes the current position or velocity discontinuously.
    let length = max(0.0001, hypot(dx, dy))
    let nx = -dy / length
    let ny = dx / length
    let wave = sin(.pi * u)
    let bow = arc * wave * wave
    x += nx * bow
    y += ny * bow

    let du = 1 / seconds
    let d00 = (6 * u2 - 6 * u) * du
    let d10 = (3 * u2 - 4 * u + 1) * du
    let d01 = (-6 * u2 + 6 * u) * du
    let dBow = arc * .pi * sin(2 * .pi * u) * du
    let velocity = CGPoint(
      x: d00 * start.x + d10 * momentum.x + d01 * end.x + nx * dBow,
      y: d00 * start.y + d10 * momentum.y + d01 * end.y + ny * dBow)
    return PointerSample(position: CGPoint(x: x, y: y), velocity: velocity, progress: Double(u))
  }
}

enum PointerMotion {
  static func duration(from start: CGPoint, to end: CGPoint, reduceMotion: Bool) -> Double {
    if reduceMotion || start.distance(to: end) < 0.25 { return 0 }
    let duration = min(320, max(110, 95 + sqrt(start.distance(to: end)) * 7.5))
    return Double(duration)
  }

  static func makeFlight(
    start: CGPoint, end: CGPoint, began: Double, reduceMotion: Bool,
    previous: PointerFlight? = nil, previousTime: Double = 0
  ) -> PointerFlight {
    let duration = duration(from: start, to: end, reduceMotion: reduceMotion)
    let distance = start.distance(to: end)
    var velocity = previous?.sample(at: previousTime).velocity ?? CGPoint(x: 0, y: 0)
    if !velocity.x.isFinite || !velocity.y.isFinite || distance < 0.25 || duration <= 0 {
      velocity = CGPoint(x: 0, y: 0)
    }
    // Position stays continuous on a sharp reversal. Bound inherited momentum
    // so it cannot fling the pointer far beyond a newly requested nearby target.
    let seconds = CGFloat(duration / 1000)
    let momentum = hypot(velocity.x * seconds, velocity.y * seconds)
    let limit = distance * 0.55
    if momentum > limit, momentum > 0 {
      let scale = limit / momentum
      velocity.x *= scale
      velocity.y *= scale
    }
    let dx = end.x - start.x
    let dy = end.y - start.y
    let cross = velocity.x * dy - velocity.y * dx
    let side: CGFloat = cross < 0 ? -1 : 1
    let arc = distance > 0.25 ? side * min(14, distance * 0.025) : 0
    return PointerFlight(
      start: start, end: end, began: began, duration: duration,
      startVelocity: velocity, arc: arc)
  }

  static func heading(current: CGFloat, target: CGFloat, elapsed: Double) -> CGFloat {
    guard elapsed > 0, current.isFinite, target.isFinite else { return current }
    let delta = atan2(sin(target - current), cos(target - current))
    // Exponential response uses elapsed time, not a per-frame constant, so its
    // result is consistent at 60 Hz, 120 Hz and after an irregular frame.
    let response = CGFloat(1 - exp(-elapsed / 62))
    let proposed = delta * response
    let limit = CGFloat(elapsed / 1000) * pointerMaximumTurnSpeed
    return current + min(limit, max(-limit, proposed))
  }

  static func clickProgress(at time: Double, began: Double?, reduceMotion: Bool) -> Double {
    guard let began else { return 1 }
    if reduceMotion { return 0.35 }  // A static click mark, with no animation.
    return min(1, max(0, (time - began) / pointerClickDuration))
  }

  private static func headingEnd(flight: PointerFlight, reduceMotion: Bool) -> Double {
    guard !reduceMotion, flight.duration > 0 else { return flight.ends }
    return flight.ends + pointerHeadingSettleDuration
  }

  static func animationEnd(
    flight: PointerFlight, clickBegan: Double?, reduceMotion: Bool
  ) -> Double {
    let headingEnd = headingEnd(flight: flight, reduceMotion: reduceMotion)
    guard !reduceMotion, let clickBegan else { return headingEnd }
    return max(headingEnd, clickBegan + pointerClickDuration)
  }

  static func frame(
    flight: PointerFlight, at time: Double, previousHeading: CGFloat,
    previousTime: Double, clickBegan: Double?, reduceMotion: Bool
  ) -> PointerFrame {
    let sample = flight.sample(at: time)
    let direction = sample.progress >= 1
      ? CGPoint(x: flight.end.x - flight.start.x, y: flight.end.y - flight.start.y)
      : sample.velocity
    let target = hypot(direction.x, direction.y) > 0.001
      ? atan2(direction.y, direction.x) : previousHeading
    let turned = heading(
      current: previousHeading, target: target, elapsed: max(0, time - previousTime))
    // Arrival has zero sampled velocity, so its chord supplies the final tangent.
    // Keep turning at the same bounded rate instead of snapping on the last
    // motion frame. A short, bounded settle makes the resting heading exact;
    // even an irregular final tick may not exceed the per-frame turning limit.
    let remaining = atan2(sin(target - previousHeading), cos(target - previousHeading))
    let finalLimit = CGFloat(max(0, time - previousTime) / 1000) * pointerMaximumTurnSpeed
    let settled = time >= headingEnd(flight: flight, reduceMotion: reduceMotion)
      && abs(remaining) <= finalLimit
    return PointerFrame(
      position: sample.position,
      heading: reduceMotion || settled ? target : turned,
      progress: sample.progress,
      clickProgress: clickProgress(at: time, began: clickBegan, reduceMotion: reduceMotion))
  }
}
