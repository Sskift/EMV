import CoreGraphics
import Darwin

// A preview-only heuristic for filled controls in a light UI.
// A new flat dark run at least 48 pixels wide must occur across multiple
// rows. No text, screen position or fixture palette is supplied.
func filledRegion(_ old: Scene.Raster, _ new: Scene.Raster, _ delta: CGRect) -> CGRect? {
  let a = old.pixels
  let b = new.pixels
  let w = Scene.width
  var box = CGRect.null
  for y in stride(from: Int(delta.minY), to: Int(delta.maxY), by: 2) {
    var x = Int(delta.minX)
    while x < Int(delta.maxX) {
      let i = y * w + x
      let pixel = b[i]
      let brightness = (pixel & 255) + ((pixel >> 8) & 255) + ((pixel >> 16) & 255)
      if brightness >= 3 * 135 || pixel == a[i] {
        x += 1
        continue
      }
      let left = x
      while x < Int(delta.maxX), b[y * w + x] == pixel { x += 1 }
      if x - left >= 48 {
        box = box.union(CGRect(x: left, y: y, width: x - left, height: 2))
      }
    }
  }
  guard !box.isNull, box.height >= 16 else { return nil }
  return box.insetBy(dx: -10, dy: -10).intersection(Scene.bounds)
}

// DispatchTime's uptime clock and mach_absolute_time use the same origin.
// Convert nanoseconds to hardware ticks without truncating whole seconds.
func waitForInput(_ ns: UInt64) {
  var scale = mach_timebase_info_data_t()
  mach_timebase_info(&scale)
  let n = UInt64(scale.numer)
  let d = UInt64(scale.denom)
  let deadline = ns / n * d + (ns % n) * d / n
  while mach_wait_until(deadline) == KERN_ABORTED {}
}
