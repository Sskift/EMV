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
let route = RouteTests()
let wire = ProtocolTests()
try route.testLocal()
try route.testReject()
try wire.testSpeech()
try wire.testSSE()
try wire.testNoTruncation()
try wire.testDecoder()
try wire.testEndpoint()
print("PASS \(passed) assertions")
