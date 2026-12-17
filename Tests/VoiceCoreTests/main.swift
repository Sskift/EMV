import CoreGraphics
// A small dependency-free runner. The Command Line Tools ship neither XCTest nor Testing.
import Foundation
import VoiceCore

var passed = 0
func yes(_ x: Bool, file: StaticString = #fileID, line: UInt = #line) {
  guard x else { fatalError("failed", file: file, line: line) }
  passed += 1
}
func no(_ x: Bool, file: StaticString = #fileID, line: UInt = #line) {
  yes(!x, file: file, line: line)
}
func equal<T: Equatable>(_ a: T, _ b: T, file: StaticString = #fileID, line: UInt = #line) {
  yes(a == b, file: file, line: line)
}
func isNil<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) {
  yes(value == nil, file: file, line: line)
}
func expectError<T>(
  _ fn: @autoclosure () throws -> T, file: StaticString = #fileID, line: UInt = #line
) {
  do {
    _ = try fn()
    fatalError("expected failure", file: file, line: line)
  } catch { passed += 1 }
}
var tail = VoiceTail()
func samples(_ frames: [Int16], _ at: Double) {
  frames.withUnsafeBufferPointer { tail.observe($0, blockEnd: at) }
}
let silence = [Int16](repeating: 0, count: 320)
let voiced = [Int16](repeating: 1200, count: 320)
samples(silence, 20)
isNil(tail.end)
samples(voiced + silence, 60)
equal(tail.end, 40)
samples(silence, 80)
equal(tail.end, 40)
samples(voiced, 100)
equal(tail.end, 100)
samples([Int16](repeating: 20, count: 320), 120)
equal(tail.end, 100)
samples(voiced, .nan)
equal(tail.end, 100)
let route = RouteTests()
let wire = ProtocolTests()
try route.testLocal()
try checkEnglishCommand()
try checkExplicitSequence()
try checkRequests()
try checkAnswer()
try route.testReject()
for verb in ["点击。", "点", "指向。", "输入", "移动到"] { expectError(try Router.route(verb)) }
equal(Router.number("第十二个"), 12)
equal(Router.number("十号"), 10)
equal(Router.number("一号"), 1)
isNil(Router.number("0号"))
isNil(Router.number("一二"))
equal(try Router.route("点击搜索按钮", in: route.list), .click(1))
try wire.testSpeech()
try wire.testSSE()
try wire.testNoTruncation()
try wire.testDecoder()
try wire.testEndpoint()

yes(PlannerWire.useSelection(text: "帮我找到星标", targets: route.list, history: []))
no(PlannerWire.useSelection(text: "先点击搜索再输入内容", targets: route.list, history: []))
no(PlannerWire.useSelection(text: "下一个标签页", targets: route.list, history: []))
no(PlannerWire.useSelection(text: "帮我看看", targets: [], history: []))
no(PlannerWire.useSelection(text: "帮我看看", targets: route.list, history: ["点击 搜索"]))
var gate = SpeechGate()
equal(gate.accept(.init(event: .began, item: "a")), .began)
equal(gate.accept(.init(event: .partial("向上"), item: "a")), .partial("向上"))
equal(gate.accept(.init(event: .began, item: "b")), .began)
isNil(gate.accept(.init(event: .final("向上"), item: "a")))
equal(gate.accept(.init(event: .final("向下"), item: "b")), .final("向下"))
isNil(gate.accept(.init(event: .final("向下"), item: "b")))
isNil(gate.accept(.init(event: .partial("向"), item: "b")))
equal(gate.accept(.init(event: .closed)), .closed)
let bailian = try PlannerConfig(
  base: "https://example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1",
  model: "deepseek-v4.1-flash-1214", key: "fixture")
let request = try PlannerWire.request(bailian, text: "test", app: "EMV", targets: [])
let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
equal(json["enable_thinking"] as? Bool, false)
isNil(json["thinking"])

if let port = ProcessInfo.processInfo.environment["EMV_FIXTURE_PORT"], let n = Int(port) {
  let config = try PlannerConfig(base: "http://127.0.0.1:\(n)/v1", model: "test", key: "dummy-only")
  let fixture = [Target(1, "first", "AXButton", .zero), Target(12, "second", "AXButton", .zero)]
  for prompt in ["normal", "retry"] {
    let step = try await Network.plan(config, text: prompt, app: "Fixture", targets: fixture)
    equal(step.action, .click(12))
  }
  for prompt in ["truncated", "redirect", "unexpected"] {
    do {
      _ = try await Network.plan(config, text: prompt, app: "Fixture", targets: fixture)
      fatalError("should have refused invalid response")
    } catch { passed += 1 }
  }
  let proposal = Proposal(text: "列出", groups: [["列出今天的安排"], ["列出昨天的安排"]], source: .branches)
  let branches = try await Network.timedPlan(
    config, proposal: proposal, app: "Fixture", targets: fixture, allowRetry: false)
  equal(branches.step, Step(nil))
  equal(branches.choices, [Step(.click(12)), Step(.click(1))])
  yes(branches.first != nil)
  yes(branches.end >= branches.first!)
  try await checkAnswerConnection(config)
}
equal(try PlannerWire.decode("T", targets: [], userText: "在搜索框输入“EMV”"), Step(.type("EMV")))
expectError(try PlannerWire.decode("T", targets: [], userText: "点击增加"))
expectError(try PlannerWire.decode("T", targets: [], userText: "输入“foo\nbar”"))
expectError(try PlannerWire.decode("T", targets: [], userText: "输入“1”和“2”"))
try await checkOverlap()
try await checkBranches()
try await checkViews()
checkPrivacyFilters()
try await checkAnticipation()
try await checkFence()
checkHistory()
print("PASS \(passed) assertions")
