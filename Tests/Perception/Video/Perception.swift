import CoreGraphics
import Foundation
import Vision

enum Policy: String, CaseIterable {
  case full, change, tight, padded, stride8, thumbnail, adaptive
}

struct Line {
  let key: String
  let box: CGRect
  let confidence: Float
}

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

func ocr(_ image: CGImage, region: CGRect) throws -> [Line] {
  guard let crop = region == Scene.bounds ? image : image.cropping(to: region) else {
    throw Failure("Invalid crop")
  }
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
  request.usesLanguageCorrection = false
  request.minimumTextHeight = max(0.001, 8 / Float(crop.height))
  try VNImageRequestHandler(cgImage: crop, orientation: .up, options: [:]).perform([request])
  return (request.results ?? []).compactMap { observation -> Line? in
    guard let best = observation.topCandidates(1).first else { return nil }
    let b = observation.boundingBox
    let box = CGRect(
      x: region.minX + b.minX * region.width,
      y: region.minY + (1 - b.maxY) * region.height,
      width: b.width * region.width, height: b.height * region.height)
    return Line(key: best.string.filter { !$0.isWhitespace }, box: box, confidence: best.confidence)
  }
}

// Raw BGRA pixels. Exact comparison uses memcmp on each 32x32 tile.
// The alternative reads every eighth pixel on every eighth row.
func changedTiles(_ old: Scene.Raster, _ new: Scene.Raster, sampled: Bool) -> CGRect {
  let a = old.pixels
  let b = new.pixels
  let edge = 32
  precondition(Scene.height % edge == 0 && Scene.width % edge == 0)
  var rect = CGRect.null
  for y in stride(from: 0, to: Scene.height, by: edge) {
    for x in stride(from: 0, to: Scene.width, by: edge) {
      var different = false
      if sampled {
        scan: for row in stride(from: y, to: y + edge, by: 8) {
          let offset = row * Scene.width
          for k in stride(from: offset + x, to: offset + x + edge, by: 8)
          where a[k] != b[k] {
            different = true
            break scan
          }
        }
      } else {
        for row in y..<(y + edge) {
          let offset = row * Scene.width + x
          if memcmp(a + offset, b + offset, edge * 4) != 0 {
            different = true
            break
          }
        }
      }
      if different { rect = rect.union(CGRect(x: x, y: y, width: edge, height: edge)) }
    }
  }
  return rect
}

struct Measurement {
  let detectNS, ocrNS, totalNS: UInt64
  let region: CGRect
}

// Approximation for comparison only. Use Core Graphics resampling, not
// Pillow. The nominal heartbeat runs on the input clock, not CPU time.
struct ThumbnailGate {
  private var last = [UInt8]()
  private var lastKept = 0
  mutating func changed(_ image: CGImage, index: Int) -> Bool {
    let w = 96
    let h = 60
    let ctx = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let values = ctx.data!.assumingMemoryBound(to: UInt8.self)
    let thumb = Array(UnsafeBufferPointer(start: values, count: w * h))
    let score = zip(last, thumb).reduce(0) { sum, pixels in
      sum + abs(Int(pixels.0) - Int(pixels.1))
    }
    if last.isEmpty || Double(score) / Double(w * h) >= 1.5 || index - lastKept >= 2 * Scene.fps {
      lastKept = index
      last = thumb
      return true
    }
    return false
  }
}

// No fixture text or event boundaries are visible to the detector.
struct Worker {
  let policy: Policy
  private(set) var lines = [Line]()
  private var previous: Scene.Raster?
  private var gate = ThumbnailGate()
  init(_ policy: Policy) { self.policy = policy }

  mutating func update(_ frame: Scene.Raster, index: Int) throws -> Measurement {
    let start = now()
    let delta: CGRect
    if policy == .thumbnail {
      delta = gate.changed(frame.image, index: index) ? Scene.bounds : .null
    } else if policy != .full, let previous {
      if policy == .adaptive,
        memcmp(previous.pixels, frame.pixels, Scene.width * Scene.height * 4) == 0
      {
        delta = .null
      } else {
        delta = changedTiles(previous, frame, sampled: policy == .stride8)
      }
    } else {
      delta = Scene.bounds
    }
    let afterDiff = now()
    previous = frame
    if delta.isNull {
      return Measurement(
        detectNS: afterDiff - start, ocrNS: 0, totalNS: now() - start, region: .null)
    }
    let region: CGRect
    switch policy {
    case .full, .change, .thumbnail: region = Scene.bounds
    case .tight: region = delta
    case .adaptive:
      // Keep complete words from the prior observation even when a
      // single glyph changes. This still cannot predict a new word.
      let context = lines.filter { $0.box.intersects(delta) }.reduce(delta) { $0.union($1.box) }
      region = context.insetBy(dx: -12, dy: -12).integral.intersection(Scene.bounds)
    case .padded, .stride8:
      region = delta.insetBy(dx: -112, dy: -24).intersection(Scene.bounds)
    }
    let beforeOCR = now()
    let fresh = try ocr(frame.image, region: region)
    let afterOCR = now()
    // Invalidate every prior line touching a dirty tile. Context outside
    // the dirty region only helps read words crossing the tile boundary.
    lines.removeAll { $0.box.intersects(delta) }
    lines += fresh.filter { $0.box.intersects(delta) }
    return Measurement(
      detectNS: afterDiff - start, ocrNS: afterOCR - beforeOCR,
      totalNS: now() - start, region: region)
  }
}
