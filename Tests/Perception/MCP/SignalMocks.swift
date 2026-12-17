// swift-format-ignore-file: AlwaysUseLowerCamelCase
// The following stubs intentionally match the native C function spellings.
import Foundation

// All native identities are local Swift objects. No AppKit or AX client APIs.
enum Mock {
  // Tests mutate one setting at a time, await the worker and validate its result.
  static var trusted = true
  static var policy = FakePolicy.regular
  static var creationFails = false
  static var role = "AXWindow"
  static var generation = 1
  static var bundle = "local.example"
  static var unsupported = Set<String>()
  static var reject = false
  static var allUnsupported = false
  static var replaceOnAdd = false
  static var invalid = false
  static var last: AXObserver?
  static let fakePID: pid_t = 1_293_847
  static var calls = 0
  static var attempted = Set<String>()
}
enum FakePolicy { case regular, accessory }
final class NSRunningApplication: NSObject {
  let generation = Mock.generation
  let bundleIdentifier: String? = Mock.bundle
  let activationPolicy = Mock.policy
  var isTerminated = false
  let pid: pid_t
  init?(processIdentifier: pid_t) {
    guard processIdentifier == Mock.fakePID else { return nil }
    self.pid = processIdentifier
  }
  override func isEqual(_ value: Any?) -> Bool {
    guard let value = value as? NSRunningApplication else { return false }
    return pid == value.pid && generation == value.generation
  }
}
enum NSWorkspace {
  class Local { let notificationCenter = NotificationCenter() }
  static let shared = Local()
  static let applicationUserInfoKey = "local.application"
  static let didTerminateApplicationNotification = Notification.Name("local.terminated")
}
enum AXError { case success, notificationUnsupported, cannotComplete }
final class AXUIElement {
  let pid: pid_t
  init(_ pid: pid_t) { self.pid = pid }
}
typealias Handler = (AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?) -> Void
final class AXObserver {
  let handler: Handler
  let source: CFRunLoopSource
  init(_ handler: @escaping Handler) {
    self.handler = handler
    var context = CFRunLoopSourceContext()
    context.perform = { _ in }
    self.source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
    if Mock.invalid { CFRunLoopSourceInvalidate(source) }
  }
  func emit(_ name: String) {
    handler(self, AXUIElement(Mock.fakePID), name as CFString, nil)
  }
  var attached: Bool { CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes) }
}
func AXObserverGetRunLoopSource(_ o: AXObserver) -> CFRunLoopSource { o.source }
func AXIsProcessTrusted() -> Bool { Mock.trusted }
func AXUIElementGetPid(_ node: AXUIElement, _ out: inout pid_t) -> AXError {
  out = node.pid
  return .success
}
func AXUIElementCopyAttributeValue(_ node: AXUIElement, _ name: CFString, _ role: inout CFTypeRef?)
  -> AXError
{
  precondition(!Thread.isMainThread && name as String == kAXRoleAttribute)
  role = Mock.role as CFString
  return .success
}
func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement { AXUIElement(pid) }
func AXUIElementSetMessagingTimeout(_ node: AXUIElement, _ timeout: Double) {}
func AXObserverCreate(_ pid: pid_t, _ cb: @escaping Handler, _ out: inout AXObserver?) -> AXError {
  precondition(!Thread.isMainThread && pid == Mock.fakePID)
  if Mock.creationFails { return .cannotComplete }
  let observer = AXObserver(cb)
  out = observer
  Mock.last = observer
  return .success
}
func AXObserverAddNotification(
  _ o: AXObserver, _ node: AXUIElement, _ event: CFString, _ refcon: UnsafeMutableRawPointer?
) -> AXError {
  precondition(!Thread.isMainThread && node.pid == Mock.fakePID && refcon == nil)
  if Mock.replaceOnAdd { Mock.generation += 1 }
  Mock.calls += 1
  Mock.attempted.insert(event as String)
  if Mock.reject { return .cannotComplete }
  if Mock.allUnsupported || Mock.unsupported.contains(event as String) {
    return .notificationUnsupported
  }
  return .success
}
