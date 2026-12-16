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
  // PCM from the tap must win over the network queue. The same fence can
  // still be driven by transport-only synthetic streams in NativeReplay.
  private var capturedLocally = false
  private var sampleCount = 0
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
    for i in stride(from: 0, to: buffer.count, by: 160) {
      let to = min(i + 160, buffer.count)
      sampleCount += to - i
      let blockEnd = elapsed
      detector.observe(UnsafeBufferPointer(rebasing: buffer[i..<to]), blockEnd: blockEnd)
      if detector.end == blockEnd { times.append(blockEnd) }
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
