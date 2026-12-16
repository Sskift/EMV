// tmpdir="$(mktemp -d)" && swiftc -parse-as-library Sources/EMV/PointerMotion.swift Tests/PointerMotion/PointerMotionTests.swift -o "$tmpdir/motion" && "$tmpdir/motion"
import Foundation

@main
struct PointerMotionTests {
  static var failures = 0
  static var checks = 0

  static func check(_ condition: Bool, _ name: String, _ detail: String = "") {
    checks += 1
    if !condition { failures += 1 }
    print("\(condition ? "PASS" : "FAIL") | \(name) | \(detail)")
  }

  static func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 0.0001) -> Bool {
    a.distance(to: b) <= tolerance
  }

  static func finite(_ frame: PointerFrame) -> Bool {
    frame.position.x.isFinite && frame.position.y.isFinite && frame.heading.isFinite
      && frame.progress.isFinite && frame.clickProgress.isFinite
  }

  static func angle(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
    atan2(sin(to - from), cos(to - from))
  }

  static func integrate(
    _ flight: PointerFlight, hz: Int, initialHeading: CGFloat = naturalPointerAngle,
    clickBegan: Double? = nil
  ) -> [PointerFrame] {
    let end = PointerMotion.animationEnd(
      flight: flight, clickBegan: clickBegan, reduceMotion: false)
    let steps = Int(ceil((end - flight.began) * Double(hz) / 1000))
    var heading = initialHeading
    var previousTime = flight.began
    var frames: [PointerFrame] = []
    for index in 0...steps {
      let time = index == steps
        ? end : min(end, flight.began + Double(index) * 1000 / Double(hz))
      let frame = PointerMotion.frame(
        flight: flight, at: time, previousHeading: heading, previousTime: previousTime,
        clickBegan: clickBegan, reduceMotion: false)
      frames.append(frame)
      heading = frame.heading
      previousTime = time
    }
    return frames
  }

  static func main() {
    for hz in [60, 120] {
      let flight = PointerMotion.makeFlight(
        start: CGPoint(x: -240, y: -80), end: CGPoint(x: 860, y: 420),
        began: 100, reduceMotion: false)
      let frames = integrate(flight, hz: hz, clickBegan: flight.ends)
      check(flight.duration > 0 && frames.first!.progress == 0 && frames.last!.progress == 1
              && close(frames.first!.position, flight.start) && close(frames.last!.position, flight.end)
              && frames.allSatisfy(finite), "\(hz)Hz 时长、端点与有限数",
            "frames=\(frames.count), duration=\(String(format: "%.3f", flight.duration))ms")
    }

    let short = PointerMotion.makeFlight(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 2, y: 0), began: 0, reduceMotion: false)
    let long = PointerMotion.makeFlight(
      start: CGPoint(x: -1440, y: -500), end: CGPoint(x: 2560, y: 900), began: 50, reduceMotion: false)
    let longFrames = integrate(long, hz: 120)
    check(short.duration == 110 && long.duration == 320 && longFrames.allSatisfy(finite)
            && close(longFrames.last!.position, long.end), "短路径与跨屏长路径",
          "short=\(short.duration)ms, long=\(long.duration)ms")

    let repeated = PointerMotion.makeFlight(
      start: CGPoint(x: 333, y: 222), end: CGPoint(x: 333, y: 222), began: 20, reduceMotion: false)
    let repeatedFrames = [20, 36.7, 500, 5000].map {
      PointerMotion.frame(flight: repeated, at: $0, previousHeading: 0.4,
                          previousTime: 20, clickBegan: nil, reduceMotion: false)
    }
    check(repeated.duration == 0 && repeatedFrames.allSatisfy { close($0.position, repeated.start) && finite($0) }
            && PointerMotion.animationEnd(flight: repeated, clickBegan: nil, reduceMotion: false) == repeated.ends,
          "重复同点无漂移且不空转")

    var prior: PointerFlight?
    var now = 2000.0
    var position = CGPoint(x: 40, y: 60)
    var maximumJump: CGFloat = 0
    var chainFinite = true
    for index in 0..<10 {
      now += 37.5
      let target = CGPoint(x: CGFloat(index % 3) * 90 - 30, y: index % 2 == 0 ? 240 : 20)
      let next = PointerMotion.makeFlight(start: position, end: target, began: now,
                                          reduceMotion: false, previous: prior, previousTime: now)
      let resumed = next.sample(at: now)
      maximumJump = max(maximumJump, resumed.position.distance(to: position))
      chainFinite = chainFinite && resumed.position.x.isFinite && resumed.position.y.isFinite
        && resumed.velocity.x.isFinite && resumed.velocity.y.isFinite
      position = next.sample(at: now + 37.5).position
      prior = next
    }
    check(maximumJump < 0.0001 && chainFinite, "连续改向位置连续且有限",
          "maxJump=\(String(format: "%.9f", maximumJump))pt")

    for hz in [60, 120] {
      let original = PointerMotion.makeFlight(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 240, y: 0), began: 0, reduceMotion: false)
      let change = 83.333
      let old = original.sample(at: change)
      let reversal = PointerMotion.makeFlight(
        start: old.position, end: CGPoint(x: old.position.x - 35, y: old.position.y), began: change,
        reduceMotion: false, previous: original, previousTime: change)
      let frames = integrate(reversal, hz: hz, initialHeading: 0)
      let maximumTurn: Double = zip(frames, frames.dropFirst()).map {
        Double(abs(angle($0.0.heading, $0.1.heading)) * 180 / .pi)
      }.max() ?? 0
      check(maximumTurn <= 900 / Double(hz) + 0.001 && close(frames.last!.position, reversal.end),
            "\(hz)Hz 短路径反转无末帧大跳", "maxTurn=\(String(format: "%.3f", maximumTurn))deg")
    }

    let directions = [CGPoint(x: 200, y: 0), CGPoint(x: 0, y: 200),
                      CGPoint(x: -200, y: 0), CGPoint(x: 0, y: -200)]
    let geometryOK = directions.allSatisfy { target in
      let flight = PointerMotion.makeFlight(start: CGPoint(x: 0, y: 0), end: target, began: 0, reduceMotion: false)
      let frame = integrate(flight, hz: 120).last!
      let rotation = frame.heading - naturalPointerAngle
      let forward = CGPoint(x: -pointerTailOffset.x, y: -pointerTailOffset.y)
      let rotated = CGPoint(x: forward.x * cos(rotation) - forward.y * sin(rotation),
                            y: forward.x * sin(rotation) + forward.y * cos(rotation))
      return abs(angle(atan2(rotated.y, rotated.x), atan2(target.y, target.x))) < 0.0001
    }
    check(pointerTailOffset.x > 0 && pointerTailOffset.y < 0 && geometryOK,
          "四个方向的旋转后箭尖均朝目标")

    let reduced = PointerMotion.makeFlight(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 900, y: 700), began: 10, reduceMotion: true)
    let reducedFrame = PointerMotion.frame(flight: reduced, at: 500, previousHeading: 0.3,
                                           previousTime: 10, clickBegan: 10, reduceMotion: true)
    check(reduced.duration == 0 && close(reducedFrame.position, reduced.end)
            && reducedFrame.clickProgress == 0.35 && finite(reducedFrame)
            && PointerMotion.animationEnd(flight: reduced, clickBegan: 10, reduceMotion: true) == reduced.ends,
          "减少动态效果无运动且点击静态")

    let clickFlight = PointerMotion.makeFlight(start: CGPoint(x: 0, y: 0), end: CGPoint(x: 100, y: 0), began: 0, reduceMotion: false)
    check(PointerMotion.clickProgress(at: 500, began: 500, reduceMotion: false) == 0
            && PointerMotion.clickProgress(at: 660, began: 500, reduceMotion: false) == 0.5
            && PointerMotion.clickProgress(at: 900, began: 500, reduceMotion: false) == 1
            && PointerMotion.animationEnd(flight: clickFlight, clickBegan: 500, reduceMotion: false) == 820,
          "点击相位与有界停止时间")
    print("SUMMARY | \(checks - failures)/\(checks) assertions passed")
    if failures > 0 { exit(1) }
  }
}
