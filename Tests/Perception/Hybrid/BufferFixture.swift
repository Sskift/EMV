import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Build a real CoreMedia container with blank private pixels. No OS screen
/// APIs or window IDs are needed to exercise the Swift/CF attachment bridge.
enum BufferFixture {
  static func check() {
    var image: CVPixelBuffer?
    precondition(
      CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, nil, &image) == kCVReturnSuccess
    )
    var description: CMVideoFormatDescription?
    precondition(
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: image!, formatDescriptionOut: &description) == noErr)
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: .zero,
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    precondition(
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: image!, formatDescription: description!, sampleTiming: &timing,
        sampleBufferOut: &sample) == noErr)
    let buffer = sample!
    precondition(DisplayUpdate.metadata(of: buffer) == nil)
    let entries = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)!
    precondition(CFArrayGetCount(entries) == 1)
    let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(entries, 0), to: CFMutableDictionary.self)
    func put(_ key: SCStreamFrameInfo, _ value: AnyObject) {
      let k = key.rawValue as NSString
      withExtendedLifetime((k, value)) {
        CFDictionarySetValue(
          dictionary, Unmanaged.passUnretained(k).toOpaque(),
          Unmanaged.passUnretained(value).toOpaque())
      }
    }
    let a = CGRect(x: 48, y: 22, width: 10, height: 30)
    put(.status, NSNumber(value: SCFrameStatus.complete.rawValue))
    put(.displayTime, NSNumber(value: UInt64(456)))
    put(.dirtyRects, [NSValue(rect: a)] as NSArray)
    let parsed = DisplayUpdate.metadata(of: buffer)
    precondition(parsed?.tick == 456 && parsed?.status == .frame && parsed?.dirty == [a])
    precondition(parsed?.pixelSize == CGSize(width: 320, height: 200))
    put(.dirtyRects, [NSValue(point: .zero)] as NSArray)
    precondition(DisplayUpdate.metadata(of: buffer)?.dirty == nil)
    put(.status, NSNumber(value: SCFrameStatus.blank.rawValue))
    precondition(DisplayUpdate.metadata(of: buffer)?.status == .unavailable)
    CMSampleBufferInvalidate(buffer)
    precondition(DisplayUpdate.metadata(of: buffer) == nil)
  }
}
