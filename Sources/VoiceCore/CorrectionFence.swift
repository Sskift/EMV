import Foundation

/// Automatic endpointing can split a correction into a second utterance.
/// Keep only acoustic event times, never buffered audio or recognized words.
/// The model still begins immediately. A world-changing action must also pass
/// this local check on the continuous stream. There is no wait in push-to-talk.
public final class CorrectionFence: @unchecked Sendable {
  public struct Ticket: Sendable {
    let generation: Int
    public let acousticEnd: Double
  }
  public enum State: Equatable, Sendable {
    case wait, resumed, ready, unavailable
  }
  // 550 ms inserted pause plus acoustic silence in the two fixtures and
  // at least two more 10 ms frames to register resumption. Not an unlimited
  // guarantee: speech beginning after the deadline is a new command.
  public static let graceMS = 680.0
  private let lock = NSLock()
  private var generation = 0
  private var detector = VoiceTail()
  private var rise = QuietReturn()
  // PCM from the tap must win over the network queue. The same fence can
  // still be driven by transport-only synthetic streams in NativeReplay.
  private var capturedLocally = false
  private var sampleCount = 0
  private var partialCount = 0
  private var partialEnergy = 0.0
  private var times = [Double]()
  private var boundary: Double?
  private var elapsed: Double { Double(sampleCount) / 16 }
  public init() {}
  public func begin() {
    lock.withLock {
      generation &+= 1
      boundary = nil
    }
  }
  public func speechEnded(_ ms: Double?) {
    lock.withLock {
      if let ms, ms.isFinite, ms >= 0, ms <= elapsed + 80 { boundary = ms } else { boundary = nil }
    }
  }
  /// Called synchronously before the microphone producer yields any of
  /// this buffer. Capture cannot lag a queued network packet from this turn.
  public func observeCaptured(_ buffer: UnsafeBufferPointer<Int16>) {
    guard !buffer.isEmpty else { return }
    lock.withLock {
      capturedLocally = true
      record(buffer)
    }
  }

  /// Transport fallback for PCM streams without a local audio tap. The first
  /// tap callback always precedes the first yield in the real microphone path.
  public func observe(_ data: Data) {
    lock.withLock {
      guard !capturedLocally else { return }
      data.withUnsafeBytes { record($0.bindMemory(to: Int16.self)) }
    }
  }

  private func record(_ buffer: UnsafeBufferPointer<Int16>) {
    // Device and transport buffers need not end at a 10 ms boundary.
    // Carry only the sample count and squared energy across packet edges.
    // A pair means two complete acoustic frames, never two short fragments.
    var i = 0
    while i < buffer.count {
      let n = min(160 - partialCount, buffer.count - i)
      for j in i..<(i + n) {
        let value = Double(buffer[j])
        partialEnergy += value * value
      }
      i += n
      partialCount += n
      if partialCount < 160 { break }
      sampleCount += 160
      let rms = (partialEnergy / 160).squareRoot()
      partialEnergy = 0
      partialCount = 0
      let blockEnd = elapsed
      detector.observeFrame(rms, blockEnd: blockEnd)
      if detector.end == blockEnd { times.append(blockEnd) }
      rise.observe(rms, at: blockEnd)
    }
    if times.count > 1200 { times.removeFirst(times.count - 800) }
  }
  public func ticket() -> Ticket? {
    lock.withLock {
      guard let boundary, let end = times.last(where: { $0 <= boundary + 10 }),
        boundary - end <= 5500, elapsed - end <= 7000
      else { return nil }
      return Ticket(generation: generation, acousticEnd: end)
    }
  }
  public func state(_ ticket: Ticket?) -> State {
    lock.withLock {
      guard let ticket, generation == ticket.generation else { return .unavailable }
      // Two later voiced frames are sufficient. Do not delay for a second
      // server-side speech_started event, which may arrive after the click.
      let end = ticket.acousticEnd
      if times.count >= 2 && times[times.count - 2] > end + 40 { return .resumed }
      if rise.latestPair > end + 40 { return .resumed }
      if elapsed - end > 7000 { return .unavailable }
      return elapsed >= end + Self.graceMS ? .ready : .wait
    }
  }
  public func permits(_ ticket: Ticket?) async throws -> Bool {
    let limit = Latency.now() + 1050
    while Latency.now() < limit {
      try Task.checkCancellation()
      switch state(ticket) {
      case .ready: return true
      case .resumed, .unavailable: return false
      case .wait: try await Task.sleep(for: .milliseconds(10))
      }
    }
    return false
  }
}

/// Secondary veto only. The ordinary voice detector remains the sole source
/// of the acoustic boundary. The user may correct a loud first phrase much
/// more quietly. Look for two adjacent 10 ms frames above a recent 80 ms
/// reference. A rise cannot create a ticket, grant a click or shorten a wait.
/// Only energy and timestamps are retained, never samples or speech.
private struct QuietReturn {
  private var ring = [Double](repeating: 0, count: 8)
  private var index = 0
  private var used = 0
  private var sum = 0.0
  private var pending: (end: Double, threshold: Double)?
  private(set) var latestPair = -Double.infinity
  mutating func observe(_ rms: Double, at time: Double) {
    if let first = pending, time - first.end <= 10.1, rms > first.threshold {
      latestPair = first.end
    }
    let threshold = max(26, 1.27 * sum / 8)
    pending = used == 8 && rms > threshold ? (time, threshold) : nil
    sum += rms - ring[index]
    ring[index] = rms
    index = (index + 1) % 8
    used = min(8, used + 1)
  }
}
