import Foundation

/// Estimates the acoustic end for the latency readout. It never cuts audio,
/// triggers a command, opens the mic or substitutes for a server transcript.
public struct VoiceTail {
  private var noise = 55.0
  public private(set) var end: Double?
  public init() {}
  /// PCM16 at 16 kHz. blockEnd uses the same monotonic milliseconds as Latency.
  public mutating func observe(_ pcm: UnsafeBufferPointer<Int16>, blockEnd: Double) {
    guard blockEnd.isFinite, !pcm.isEmpty else { return }
    for offset in stride(from: 0, to: pcm.count, by: 160) {
      let stop = min(pcm.count, offset + 160)
      var energy = 0.0
      for i in offset..<stop {
        let value = Double(pcm[i])
        energy += value * value
      }
      let rms = (energy / Double(stop - offset)).squareRoot()
      observeFrame(rms, blockEnd: blockEnd - Double(pcm.count - stop) / 16)
    }
  }
  mutating func observeFrame(_ rms: Double, blockEnd: Double) {
    if rms > max(165, noise * 2.7) {
      end = blockEnd
    } else {
      noise = noise * 0.95 + min(850, rms) * 0.05
    }
  }
}
