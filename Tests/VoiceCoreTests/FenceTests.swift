import Foundation
import VoiceCore

@MainActor func checkFence() async throws {
  func audio(_ value: Int16, ms: Int) -> Data {
    [Int16](repeating: value, count: ms * 16).withUnsafeBytes { Data($0) }
  }
  let stop = try SpeechWire.unpack(
    Data(#"{"type":"input_audio_buffer.speech_stopped","audio_end_ms":1020,"item_id":"t"}"#.utf8))
  equal(stop.event, .ended)
  equal(stop.audioEndMS, 1020)
  let live = CorrectionFence()
  live.begin()
  equal(live.state(live.ticket()), .unavailable)
  live.observe(audio(1300, ms: 950))
  live.observe(audio(0, ms: 100))
  live.speechEnded(nil)
  isNil(live.ticket())
  live.speechEnded(.infinity)
  isNil(live.ticket())
  live.speechEnded(stop.audioEndMS)
  let ticket = live.ticket()
  equal(ticket?.acousticEnd, 950)
  equal(live.state(ticket), .wait)
  live.observe(audio(0, ms: 570))
  equal(live.state(ticket), .wait)
  live.observe(audio(0, ms: 10))
  equal(live.state(ticket), .ready)
  yes(try await live.permits(ticket))
  live.observe(audio(1500, ms: 20))
  equal(live.state(ticket), .resumed)
  no(try await live.permits(ticket))
  live.begin()
  equal(live.state(ticket), .unavailable)
  for pause in [100, 220, 300, 550] {
    for end in [930.0, 1030.0, 1130.0] {
      let f = CorrectionFence()
      f.begin()
      f.observe(audio(2500, ms: 930))
      f.observe(audio(0, ms: 50 + pause))
      f.observe(audio(800, ms: 40))
      f.speechEnded(end)
      if pause < 220 && end > 1030 { continue }
      let t = f.ticket()
      yes(t != nil)
      equal(f.state(t), .resumed)
      no(try await f.permits(t))
    }
  }
  // If the second segment arrived after final but before the deadline, all
  // continuations must still veto the first dispatch.
  let late = CorrectionFence()
  late.begin()
  late.observe(audio(900, ms: 930))
  late.observe(audio(0, ms: 400))
  late.speechEnded(1120)
  let wait = Task { try await late.permits(late.ticket()) }
  await Task.yield()
  late.observe(audio(0, ms: 210))
  late.observe(audio(1900, ms: 70))
  no(try await wait.value)
  // The network writer still has a 160 ms queue. At the instant its clock
  // reaches 680 ms of silence, the user has already started correcting.
  // A microphone-fed fence must see that evidence and count neither copy
  // twice. The transport-only path remains reproducible for stored PCM.
  let fromTap = CorrectionFence()
  let queued = CorrectionFence()
  func capture(_ data: Data) {
    data.withUnsafeBytes { fromTap.observeCaptured($0.bindMemory(to: Int16.self)) }
  }
  fromTap.begin()
  queued.begin()
  let sentence = audio(1800, ms: 900)
  capture(sentence)
  fromTap.observe(sentence)
  queued.observe(sentence)
  fromTap.speechEnded(900)
  queued.speechEnded(900)
  let localTicket = fromTap.ticket()
  let delayedTicket = queued.ticket()
  equal(localTicket?.acousticEnd, 900)
  equal(fromTap.state(localTicket), .wait)
  let quiet = audio(0, ms: 520)
  capture(quiet)
  fromTap.observe(quiet)
  queued.observe(quiet)
  equal(fromTap.state(localTicket), .wait)
  equal(queued.state(delayedTicket), .wait)
  let held = audio(0, ms: 160)
  let correction = audio(1900, ms: 160)
  capture(held)
  capture(correction)
  fromTap.observe(held)
  queued.observe(held)
  equal(queued.state(delayedTicket), .ready)
  equal(fromTap.state(localTicket), .resumed)
  no(try await fromTap.permits(localTicket))
  queued.observe(correction)
  equal(queued.state(delayedTicket), .resumed)
  fromTap.begin()
  equal(fromTap.state(localTicket), .unavailable)
  let cancel = CorrectionFence()
  cancel.begin()
  cancel.observe(audio(900, ms: 1000))
  cancel.speechEnded(1000)
  let job = Task { try await cancel.permits(cancel.ticket()) }
  job.cancel()
  do {
    _ = try await job.value
    fatalError("must honor cancellation")
  } catch { yes(error is CancellationError) }
}
