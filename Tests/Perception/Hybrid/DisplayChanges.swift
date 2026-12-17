import CoreMedia
import Foundation
import ScreenCaptureKit

/// Metadata-only adapter. Does not enumerate windows, create a stream, request
/// access, start capture, keep image buffers or access audio. An experimental
/// producer must bind a different instance to each permitted window and epoch.
struct DisplayUpdate {
  enum Status { case frame, idle, interrupted, unavailable }
  let status: Status
  let tick: UInt64
  let pixelSize: CGSize
  let dirty: [CGRect]?

  static func metadata(of buffer: CMSampleBuffer) -> Self? {
    guard CMSampleBufferIsValid(buffer), CMSampleBufferDataIsReady(buffer),
      let image = CMSampleBufferGetImageBuffer(buffer),
      let array = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]], let dictionary = array.first
    else { return nil }
    return decode(
      dictionary,
      pixelSize: .init(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image)))
  }

  static func decode(_ data: [SCStreamFrameInfo: Any], pixelSize: CGSize) -> Self? {
    guard let raw = data[.status] as? Int, let frame = SCFrameStatus(rawValue: raw),
      let tick = data[.displayTime] as? UInt64, tick > 0
    else { return nil }
    let status: Status
    switch frame {
    case .complete: status = .frame
    case .idle: status = .idle
    case .started: status = .interrupted
    default: status = .unavailable
    }
    // SCStreamFrameInfo.dirtyRects is expressed in surface pixels, not AX
    // points. Only accept real CGRect values, never decode unrelated NSValues.
    var rects: [CGRect]?
    if let values = data[.dirtyRects] as? [NSValue], values.count <= 512 {
      let type = String(cString: NSValue(rect: .zero).objCType)
      if values.allSatisfy({ String(cString: $0.objCType) == type }) {
        rects = values.map(\.rectValue)
      }
    }
    return Self(status: status, tick: tick, pixelSize: pixelSize, dirty: rects)
  }
}

/// Keep only the latest frame index but union ALL damage since the last
/// accepted result. Results crossing a generation change are never applied.
/// A missing frame or cancelled recognition invalidates the full baseline.
struct DisplayDamage {
  enum Decision: Equatable { case unchanged, refresh, fullRefresh, stop }
  struct Job {
    fileprivate let stream: UUID
    fileprivate let number: UInt64
    let tick: UInt64
    let region: CGRect
  }
  private let stream = UUID()
  private var size = CGSize.zero
  private var damage = CGRect.null
  private var latest: UInt64 = 0
  private var lastSeen: UInt64 = 0
  private var serial: UInt64 = 0
  private var running: Job?
  private var baseline = false
  private(set) var stopped = false
  private var full: CGRect { CGRect(origin: .zero, size: size) }

  mutating func receive(_ update: DisplayUpdate?, dropped: Bool = false) -> Decision {
    guard !stopped, let update, update.status != .unavailable,
      update.pixelSize.width.isFinite, update.pixelSize.height.isFinite,
      update.pixelSize.width > 0, update.pixelSize.height > 0,
      update.pixelSize.width <= 16384, update.pixelSize.height <= 16384
    else {
      stopped = true
      running = nil
      damage = .null
      return .stop
    }
    if update.status == .interrupted || update.tick <= lastSeen {
      lastSeen = max(lastSeen, update.tick)
      baseline = false
      running = nil
      damage = .null
      return .fullRefresh
    }
    lastSeen = update.tick
    let resized = update.pixelSize != size
    size = update.pixelSize
    if dropped || resized {
      baseline = false
      running = nil
      damage = .null
    }
    if update.status == .idle {
      if !baseline { return .fullRefresh }
      return .unchanged
    }
    guard baseline, let dirty = update.dirty, dirty.count <= 512,
      dirty.allSatisfy({ !$0.isEmpty && !$0.isInfinite && full.contains($0) })
    else {
      latest = update.tick
      damage = full
      return .fullRefresh
    }
    guard !dirty.isEmpty else { return .unchanged }
    latest = update.tick
    for rect in dirty { damage = damage.union(rect) }
    return .refresh
  }

  mutating func begin(padding: CGSize = CGSize(width: 112, height: 24)) -> Job? {
    guard !stopped, running == nil, !damage.isNull, latest > 0,
      padding.width.isFinite, padding.height.isFinite, padding.width >= 0, padding.height >= 0,
      padding.width <= 16384, padding.height <= 16384
    else { return nil }
    serial &+= 1
    let region = damage.insetBy(dx: -padding.width, dy: -padding.height).intersection(full).integral
    let job = Job(stream: stream, number: serial, tick: latest, region: region)
    running = job
    return job
  }
  mutating func finish(_ job: Job, recognized: Bool) -> Bool {
    guard !stopped, let current = running, job.stream == stream, job.number == current.number
    else { return false }
    running = nil
    guard recognized, current.tick == latest else {
      if !recognized {
        baseline = false
        damage = full
      }
      return false
    }
    baseline = true
    damage = .null
    return true
  }
}
