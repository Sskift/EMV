import CoreGraphics
import Foundation
import VoiceCore

final class ProtocolTests {
  func testSpeech() throws {
    let s = try SpeechWire.create(silence: nil)
    no(s.contains("turn_detection"))
    yes(s.contains("seed-asr-realtime-2.0"))
    yes(s.contains("low"))
    yes(try SpeechWire.create(silence: 260).contains("260"))
    let pcm = Data([11, 12, 19])
    yes(SpeechWire.chunk(pcm).contains(pcm.base64EncodedString()))
    equal(
      try SpeechWire.read(
        Data(
          #"{"type":"conversation.item.input_audio_transcription.partial","partial_transcript":"下"}"#
            .utf8)), .partial("下"))
    equal(
      try SpeechWire.read(
        Data(
          #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"下滑"}"#
            .utf8)), .final("下滑"))
    expectError(try SpeechWire.read(Data(#"{"type":"error","error":{"code":"invalid"}}"#.utf8)))
  }
  func testSSE() throws {
    var parser = FirstLine()
    isNil(try parser.read("event: message"))
    isNil(try parser.read(#"data: {"choices":[{"delta":{"reasoning_content":"S 100"}}]}"#))
    isNil(try parser.read(#"data: {"choices":[{"delta":{"content":"C 1"}}]}"#))
    equal(try parser.read(#"data: {"choices":[{"delta":{"content":"2+\nC 3"}}]}"#), "C 12+")
  }
  func testNoTruncation() throws {
    var parser = FirstLine()
    expectError(
      try parser.read(#"data: {"choices":[{"delta":{"content":"C 1"},"finish_reason":"length"}]}"#))
  }
  func testDecoder() throws {
    let targets = [Target(12, "测试", "AXButton", .zero)]
    equal(try PlannerWire.decode("C 12+", targets: targets), Step(.click(12), true))
    equal(try PlannerWire.decode("D", targets: targets), Step(nil))
    equal(try PlannerWire.decode("12", targets: targets), Step(.click(12)))
    equal(try PlannerWire.decode("12+", targets: targets), Step(.click(12), true))
    for s in ["012", "-1", "+12", "1", "12 3", "12.0", "12++", "0", "12abc"] {
      expectError(try PlannerWire.decode(s, targets: targets))
    }
    var digits = FirstLine()
    isNil(try digits.read(#"data: {"choices":[{"delta":{"content":"1"}}]}"#))
    yes(digits.hasContent)
    equal(
      try digits.read(#"data: {"choices":[{"delta":{"content":"2"},"finish_reason":"stop"}]}"#),
      "12")
    for x in [
      "C 1", "C 12 C 2", "click 200 300", "K send", "S -9999", "S -9223372036854775808",
      "open /etc", "T text", "D+",
    ] {
      expectError(try PlannerWire.decode(x, targets: targets))
    }
  }
  func testEndpoint() throws {
    let c = try PlannerConfig(base: "https://example.com/v1/", model: "m", key: "demo")
    equal(c.endpoint.absoluteString, "https://example.com/v1/chat/completions")
    let req = try PlannerWire.request(c, text: "hello", app: "Fixture", targets: [])
    equal(req.value(forHTTPHeaderField: "Authorization"), "Bearer demo")
    for url in [
      "http://example.com", "https://user:key@example.com", "https://example.com?key=1", "foo",
    ] {
      expectError(try PlannerConfig(base: url, model: "m", key: "demo"))
    }
  }
}
