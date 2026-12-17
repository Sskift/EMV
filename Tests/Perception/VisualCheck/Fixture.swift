import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Ground truth belongs to the fixture only. Several pairs deliberately have
/// identical evidence at decision time, despite different underlying outcomes.
enum Episode: String, CaseIterable {
  case steady, progress, toast, outsideScroll, nearProgress, hover, insideProgress
  case briefCover, broadHint, droppedOK, oldOK, reorderedOK, remoteDot
  case axSwap, axModal, moved, newFace, cover, unreportedPixel, briefRebind
  case hiddenSwap, afterLastFrame, otherDestination, droppedChange, oldChange, edgeWarning

  var valid: Bool {
    switch self {
    case .steady, .progress, .toast, .outsideScroll, .nearProgress, .hover, .insideProgress,
      .briefCover, .broadHint, .droppedOK, .oldOK, .reorderedOK, .remoteDot:
      return true
    default: return false
    }
  }
}

struct Fixture {
  static let origin: UInt64 = 1_000_000_000
  let scale: Int
  let window: CGRect
  let local: CGRect

  init(_ seed: Int) {
    scale = 1 + seed % 2
    window = CGRect(x: seed.isMultiple(of: 3) ? -910 : 190, y: 45, width: 513, height: 287)
    local = CGRect(
      x: 80 + seed * 29 % 140, y: 94 + seed * 17 % 75,
      width: 95 + seed * 7 % 28, height: 32 + seed * 3 % 15)
  }

  private func draw(_ image: CVPixelBuffer, _ event: Episode, _ step: Int) {
    precondition(CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(image, []) }
    let base = CVPixelBufferGetBaseAddress(image)!
    let stride = CVPixelBufferGetBytesPerRow(image)
    let s = CGFloat(scale)
    let bounds = CGRect(x: 0, y: 0, width: window.width, height: window.height)
    func fill(_ points: CGRect, _ color: UInt32) {
      precondition(bounds.contains(points))
      let r = points.applying(CGAffineTransform(scaleX: s, y: s)).integral
      for row in Int(r.minY)..<Int(r.maxY) {
        let start = base + row * stride + Int(r.minX) * 4
        start.initializeMemory(as: UInt32.self, repeating: color, count: Int(r.width))
      }
    }
    func dot(_ x: CGFloat, _ y: CGFloat) {
      (base + Int(y * s) * stride + Int(x * s) * 4).storeBytes(
        of: 0xff01_bb23 as UInt32, as: UInt32.self)
    }
    func button(_ box: CGRect) {
      fill(box, 0xff12_6751)
      for delta in [-4.0, 2.0] {
        fill(CGRect(x: box.midX - 9, y: box.midY + delta, width: 18, height: 2), 0xffff_ffff)
      }
    }
    fill(bounds, 0xfff5_f6fa)
    fill(CGRect(x: 0, y: 0, width: 513, height: 26), 0xffda_dce4)
    fill(CGRect(x: 28, y: 43, width: 145, height: 8), 0xff4c_5363)
    button(local)
    guard step > 0 else { return }
    let x = CGFloat(16 * step)
    switch event {
    case .progress:
      fill(CGRect(x: 30 + x, y: 263, width: 37, height: 4), 0xff00_7e89)
    case .toast, .otherDestination:
      fill(CGRect(x: 348, y: 40, width: 136, height: 28), 0xff67_5442)
    case .outsideScroll:
      for row in 0..<6 {
        fill(CGRect(x: 390, y: CGFloat(row * 27) + x + 33, width: 99, height: 12), 0xff77_8899)
      }
    case .nearProgress:
      fill(CGRect(x: local.minX + x, y: local.maxY + 1, width: 28, height: 2), 0xff00_7e89)
    case .insideProgress:
      fill(CGRect(x: local.minX + x, y: local.maxY - 4, width: 28, height: 2), 0xff83_d8f2)
    case .hover:
      fill(CGRect(x: local.minX, y: local.minY, width: local.width, height: 2), 0xff45_847b)
    case .briefCover, .briefRebind, .cover:
      if step == 2 || (step == 3 && event == .cover) {
        fill(local.insetBy(dx: -7, dy: -5), 0xff71_5eb8)
      }
    case .remoteDot: dot(480, 15)
    case .moved:
      fill(local, 0xfff5_f6fa)
      button(CGRect(x: 368, y: 124, width: local.width, height: local.height))
    case .newFace: fill(local.insetBy(dx: 2, dy: 2), 0xffad_433c)
    case .unreportedPixel: dot(local.midX, local.midY)
    case .edgeWarning:
      fill(CGRect(x: local.minX + 2, y: local.minY - 3, width: 28, height: 2), 0xffad_433c)
    default: break
    }
  }

  /// Same public attachment bridge as Hybrid/BufferFixture. No stream is created.
  private func sample(_ event: Episode, _ step: Int) -> CMSampleBuffer {
    var image: CVPixelBuffer?
    precondition(
      CVPixelBufferCreate(
        nil, Int(window.width) * scale, Int(window.height) * scale,
        kCVPixelFormatType_32BGRA, nil, &image) == kCVReturnSuccess)
    let pixels = image!
    draw(pixels, event, step)
    var format: CMVideoFormatDescription?
    precondition(
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format) == noErr)
    let time = UInt64(step) * 33_000_000
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 33, timescale: 1000),
      presentationTimeStamp: CMTime(value: Int64(time), timescale: 1_000_000_000),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    precondition(
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: pixels, formatDescription: format!, sampleTiming: &timing,
        sampleBufferOut: &sample) == noErr)
    let buffer = sample!
    let array = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)!
    let dict = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
    func put(_ key: SCStreamFrameInfo, _ value: AnyObject) {
      let name = key.rawValue as NSString
      withExtendedLifetime((name, value)) {
        CFDictionarySetValue(
          dict, Unmanaged.passUnretained(name).toOpaque(),
          Unmanaged.passUnretained(value).toOpaque())
      }
    }
    let idle = (event == .oldOK || event == .oldChange) && step >= 2
    put(.status, NSNumber(value: (idle ? SCFrameStatus.idle : .complete).rawValue))
    put(.displayTime, NSNumber(value: Self.origin + time))
    let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
    let empty = [.steady, .hiddenSwap, .afterLastFrame, .unreportedPixel].contains(event)
    let rects = empty ? [] : [NSValue(rect: CGRect(origin: .zero, size: size))]
    put(.dirtyRects, rects as NSArray)
    return buffer
  }

  func make(_ event: Episode) -> Candidate {
    let dropped = event == .droppedOK || event == .droppedChange
    let order = dropped ? [1, 3] : (event == .reorderedOK ? [1, 3, 2] : [1, 2, 3])
    let arrivals = order.map {
      Arrival(sample: sample(event, $0), dropped: dropped && $0 == 3)
    }
    return Candidate(
      initial: sample(.steady, 0), window: window,
      control: local.offsetBy(dx: window.minX, dy: window.minY),
      stream: arrivals, deadline: Self.origin + 112_000_000,
      sameAXObject: event != .axSwap, modal: event == .axModal)
  }
}
