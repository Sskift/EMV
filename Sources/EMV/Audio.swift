import AVFoundation
import VoiceCore

typealias PCMStream = AsyncThrowingStream<Data, Error>

final class Microphone {
  private lazy var engine = AVAudioEngine()
  private var output: PCMStream.Continuation?
  private var active = false
  var isActive: Bool { active }
  func open(fence: CorrectionFence? = nil, meter: @escaping @Sendable (Float, Double?) -> Void)
    throws -> PCMStream
  {
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      throw Problem("麦克风未授权。请在 EMV 面板点麦克风按钮")
    }
    let node = engine.inputNode
    let source = node.outputFormat(forBus: 0)
    guard source.sampleRate > 0, source.channelCount > 0,
      let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: source, to: target)
    else { throw Problem("没有可用的麦克风") }
    let (stream, continuation) = PCMStream.makeStream(bufferingPolicy: .bufferingOldest(300))
    output = continuation
    let split = Packetizer(converter, target, continuation, fence, meter)
    node.installTap(
      onBus: 0, bufferSize: AVAudioFrameCount(source.sampleRate * 0.02), format: source
    ) { input, when in
      split.write(input, when: when)
    }
    active = true
    engine.prepare()
    do { try engine.start() } catch {
      stop()
      throw error
    }
    return stream
  }
  func stop() {
    if active {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      active = false
    }
    output?.finish()
    output = nil
  }
  deinit { stop() }
}

/// Downmix/resample off the main thread. AVAudioEngine may deliver larger blocks
/// than the requested size; keep every sample, including the final short block.
private final class Packetizer: @unchecked Sendable {
  let converter: AVAudioConverter
  let format: AVAudioFormat
  let stream: PCMStream.Continuation
  let meter: @Sendable (Float, Double?) -> Void
  private let fence: CorrectionFence?
  private var tail = VoiceTail()
  init(
    _ converter: AVAudioConverter, _ format: AVAudioFormat, _ stream: PCMStream.Continuation,
    _ fence: CorrectionFence?, _ meter: @escaping @Sendable (Float, Double?) -> Void
  ) {
    self.converter = converter
    self.format = format
    self.stream = stream
    self.fence = fence
    self.meter = meter
  }
  func write(_ input: AVAudioPCMBuffer, when: AVAudioTime) {
    let now = Latency.now()
    let hardwareEnd =
      when.isHostTimeValid
      ? AVAudioTime.seconds(forHostTime: when.hostTime) * 1000 + Double(input.frameLength) * 1000
        / input.format.sampleRate : now
    let blockEnd =
      (hardwareEnd <= now + 10 && hardwareEnd > now - 500) ? min(hardwareEnd, now) : now
    let capacity =
      AVAudioFrameCount(ceil(Double(input.frameLength) * 16000 / input.format.sampleRate)) + 128
    guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
    var supplied = false
    var error: NSError?
    let status = converter.convert(to: out, error: &error) { _, state in
      if supplied {
        state.pointee = .noDataNow
        return nil
      }
      supplied = true
      state.pointee = .haveData
      return input
    }
    if status == .error {
      stream.finish(throwing: Problem("音频转换失败"))
      return
    }
    guard let data = out.int16ChannelData?[0], out.frameLength > 0 else { return }
    let n = Int(out.frameLength)
    var peak: Float = 0
    for i in stride(from: 0, to: n, by: 8) { peak = max(peak, abs(Float(data[i])) / 32768) }
    let pcm = UnsafeBufferPointer(start: data, count: n)
    // Observe before yielding. A slow WebSocket writer cannot conceal a
    // correction that is already in the microphone buffer.
    fence?.observeCaptured(pcm)
    tail.observe(pcm, blockEnd: blockEnd)
    meter(peak, tail.end)
    for start in stride(from: 0, to: n, by: SpeechWire.packetBytes / 2) {
      let d = Data(
        bytes: data.advanced(by: start), count: 2 * min(SpeechWire.packetBytes / 2, n - start))
      if case .dropped = stream.yield(d) {
        stream.finish(throwing: Problem("网络未跟上录音，本次操作已取消"))
        return
      }
    }
  }
}
