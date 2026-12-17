// swift-format-ignore-file: AlwaysUseLowerCamelCase

// The stubs intentionally match macOS C symbol names.
import Foundation

/// Minimal in-memory equivalents of the macOS symbols Desktop.swift imports.
/// Nothing here can discover a process, request TCC, or send an OS event.
final class AXUIElement: NSObject {
  let name: String
  var attributes: [String: AnyObject] = [:]
  var actions = ["AXPress"]
  var batchFailure = false
  var pid: pid_t = Fixture.pid

  init(_ name: String, role: String) {
    self.name = name
    super.init()
    attributes = [
      "AXRole": role as NSString, "AXTitle": name as NSString, "AXEnabled": NSNumber(value: true),
      "AXPosition": NSValue(point: CGPoint(x: 10, y: 20)),
      "AXSize": NSValue(size: CGSize(width: 100, height: 30)),
    ]
  }

  subscript(key: String) -> AnyObject? {
    get { attributes[key] }
    set {
      attributes[key] = newValue
      if key == "AXChildren", let children = newValue as? [AXUIElement] {
        // Removing a child intentionally leaves its stale parent readable.
        for child in children { child["AXParent"] = self }
      }
    }
  }
}

enum AXError {
  case success, attributeUnsupported, notImplemented, cannotComplete, noValue
  case failure, illegalArgument, apiDisabled, invalidUIElement
}
enum AXValueType { case cgPoint, cgSize, axError, cfRange }
typealias AXValue = NSValue

final class Fixture {
  static var current = Fixture()
  static let pid: pid_t = .max

  let root = AXUIElement("Application", role: "AXApplication")
  let a = AXUIElement("A", role: "AXWindow")
  let b = AXUIElement("B", role: "AXWindow")
  let fieldA = AXUIElement("Editor A", role: "AXTextArea")
  let fieldB = AXUIElement("Editor B", role: "AXTextArea")
  let button = AXUIElement("Next", role: "AXButton")
  let sheet = AXUIElement("Save", role: "AXSheet")
  // An AXValue carrying a per-field error, rather than a transport failure.
  let errorField = NSValue(point: CGPoint(x: -1234, y: -99))
  var fieldError = AXError.cannotComplete
  var subroleRead: ((AXUIElement) -> (AXError, AnyObject?))?
  var frontBundle = "fixture"
  var frontLocation: URL?
  var ended = false
  var instance = 1
  var hit: AXUIElement?
  var hitStatus = AXError.success
  var hitPoints = [CGPoint]()
  var controlScans = 0
  var inspectScan: ((Int) -> Void)?
  var inspectFocus: (() -> (AXError, AnyObject?))?
  var inspectRoot: ((Int, [AnyObject]) -> (AXError, [AnyObject]?))?
  var onSelectionWrite: ((NSRange) -> Void)?
  var onTextWrite: ((String) -> Void)?
  var onSelectionRead: (() -> Void)?
  var inspectRead: (([String]) -> Void)?
  var front = true
  var trusted = true
  var secure = false
  var writable = true
  var settableResult = AXError.success
  var writeResult = AXError.success
  var pressResult = AXError.success
  var events: [String] = []
  var batches: [[UniChar]] = []
  var inspectWritable: (() -> Void)?
  var inspectActions: (() -> Void)?
  var inspectHit: (() -> Void)?
  var afterBatch: (() -> Void)?

  init() {
    root["AXFocusedWindow"] = b
    root["AXFocusedUIElement"] = fieldB
    b["AXSize"] = NSValue(size: CGSize(width: 500, height: 350))
    b["AXChildren"] = [button, fieldB] as NSArray
    fieldB["AXWindow"] = b
    fieldB["AXTopLevelUIElement"] = b
    fieldA["AXWindow"] = a
    fieldA["AXTopLevelUIElement"] = a
    button["AXWindow"] = b
    hit = button
  }

  var scene: Scene {
    Scene(pid: Self.pid, app: "Editor", bundle: "fixture", window: b, requiredTitle: "B")
  }

  static func reset() -> Fixture {
    current = Fixture()
    return current
  }
}

struct NSRunningApplication {
  let instance = Fixture.current.instance
  func isEqual(_ other: NSRunningApplication) -> Bool { instance == other.instance }
  let processIdentifier = Fixture.pid
  let localizedName: String? = "Editor"
  var bundleIdentifier: String? { Fixture.current.frontBundle }
  var bundleURL: URL? { Fixture.current.frontLocation }
  var isTerminated: Bool { Fixture.current.ended }
}

enum NSWorkspace {
  static let shared = Workspace()
  struct Workspace {
    var frontmostApplication: NSRunningApplication? {
      Fixture.current.front ? NSRunningApplication() : nil
    }
  }
}

func AXIsProcessTrusted() -> Bool { Fixture.current.trusted }
func IsSecureEventInputEnabled() -> Bool { Fixture.current.secure }
func AXUIElementCreateApplication(_ pid: pid_t) -> AXUIElement {
  precondition(pid == Fixture.pid)
  return Fixture.current.root
}
func AXUIElementCreateSystemWide() -> AXUIElement { Fixture.current.root }
func AXUIElementGetPid(_ node: AXUIElement, _ pid: inout pid_t) -> AXError {
  pid = node.pid
  return pid > 0 ? .success : .cannotComplete
}
func AXUIElementSetMessagingTimeout(_ node: AXUIElement, _ timeout: Float) {}
// The real frameworks expose distinct CF types. Plain NSObject and NSValue
// in a Foundation-only fixture can otherwise report the same CFTypeID.
func CFGetTypeID(_ value: AnyObject) -> CFTypeID {
  if value is AXUIElement { return AXUIElementGetTypeID() }
  if let n = value as? NSNumber, String(cString: n.objCType) == "c" { return CFBooleanGetTypeID() }
  if value is AXValue, !(value is NSNumber) { return AXValueGetTypeID() }
  return 0
}
func AXUIElementGetTypeID() -> CFTypeID { 1 }
func AXValueGetTypeID() -> CFTypeID { 2 }
func AXValueGetType(_ v: AXValue) -> AXValueType {
  if v === Fixture.current.errorField { return .axError }
  return strcmp(v.objCType, NSValue(range: NSRange()).objCType) == 0 ? .cfRange : .cgPoint
}
func AXValueGetValue(_ v: AXValue, _ type: AXValueType, _ range: inout CFRange) -> Bool {
  guard type == .cfRange && AXValueGetType(v) == .cfRange else { return false }
  range = CFRange(location: v.rangeValue.location, length: v.rangeValue.length)
  return true
}
func AXValueCreate(_ type: AXValueType, _ value: inout CFRange) -> AXValue? {
  guard type == .cfRange else { return nil }
  return NSValue(range: NSRange(location: value.location, length: value.length))
}
func AXValueGetValue(_ v: AXValue, _ type: AXValueType, _ error: inout AXError) -> Bool {
  guard type == .axError, v === Fixture.current.errorField else { return false }
  error = Fixture.current.fieldError
  return true
}
func AXValueGetValue(_ v: AXValue, _ type: AXValueType, _ point: inout CGPoint) -> Bool {
  point = v.pointValue
  return true
}
func AXValueGetValue(_ v: AXValue, _ type: AXValueType, _ size: inout CGSize) -> Bool {
  size = v.sizeValue
  return true
}
func AXUIElementCopyAttributeValue(
  _ node: AXUIElement, _ key: CFString, _ output: inout CFTypeRef?
) -> AXError {
  Fixture.current.inspectRead?([key as String])
  if node === Fixture.current.root, key as String == "AXFocusedWindow",
    let inspect = Fixture.current.inspectFocus
  {
    let (status, value) = inspect()
    output = value
    return status
  }
  if key as String == "AXSubrole", let read = Fixture.current.subroleRead {
    let (status, value) = read(node)
    output = value
    return status
  }
  output = node[key as String]
  return output == nil ? .attributeUnsupported : .success
}
func AXUIElementCopyMultipleAttributeValues(
  _ node: AXUIElement, _ keys: CFArray, _ options: [Int], _ output: inout CFArray?
) -> AXError {
  guard !node.batchFailure else { return .cannotComplete }
  Fixture.current.inspectRead?(keys as! [String])
  if (keys as! [String]).contains("AXSelectedTextRange") {
    Fixture.current.onSelectionRead?()
  }
  if node === Fixture.current.b, (keys as! [String]) == Desktop.fields {
    Fixture.current.controlScans += 1
    Fixture.current.inspectScan?(Fixture.current.controlScans)
    if let inspect = Fixture.current.inspectRoot {
      let (status, values) = inspect(
        Fixture.current.controlScans, Desktop.fields.map { node[$0] ?? NSNull() })
      output = values.map { $0 as CFArray }
      return status
    }
  }
  output = (keys as! [String]).map { node[$0] ?? NSNull() } as CFArray
  return .success
}
func AXUIElementIsAttributeSettable(
  _ node: AXUIElement, _ key: CFString, _ writable: inout DarwinBoolean
) -> AXError {
  let fixture = Fixture.current
  fixture.inspectWritable?()
  writable = DarwinBoolean(fixture.writable)
  return fixture.settableResult
}
func AXUIElementSetAttributeValue(_ node: AXUIElement, _ key: CFString, _ value: CFTypeRef)
  -> AXError
{
  let fixture = Fixture.current
  fixture.events.append("\(key):\(node.name)")
  if key as String == "AXSelectedTextRange", fixture.writeResult == .success {
    guard let v = value as? NSValue, AXValueGetType(v) == .cfRange else { return .illegalArgument }
    if let write = fixture.onSelectionWrite {
      write(v.rangeValue)
    } else {
      node["AXSelectedTextRange"] = v
    }
  }
  if key as String == "AXSelectedText", fixture.writeResult == .success {
    guard let text = value as? String else { return .illegalArgument }
    fixture.onTextWrite?(text)
  }
  return fixture.writeResult
}
func AXUIElementCopyActionNames(_ node: AXUIElement, _ names: inout CFArray?) -> AXError {
  Fixture.current.inspectActions?()
  names = node.actions as CFArray
  return .success
}
func AXUIElementPerformAction(_ node: AXUIElement, _ action: CFString) -> AXError {
  Fixture.current.events.append("\(action):\(node.name)")
  return Fixture.current.pressResult
}
func AXUIElementCopyElementAtPosition(
  _ system: AXUIElement, _ x: Float, _ y: Float, _ hit: inout AXUIElement?
) -> AXError {
  Fixture.current.hitPoints.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
  Fixture.current.inspectHit?()
  hit = Fixture.current.hit
  return Fixture.current.hitStatus
}

let kVK_ANSI_LeftBracket = 1
let kVK_ANSI_RightBracket = 2
let kVK_Tab = 3
let kVK_ANSI_T = 4
let kVK_ANSI_L = 5
let kVK_ANSI_F = 6
let kVK_UpArrow = 7
let kVK_DownArrow = 8
let kVK_ANSI_Equal = 9
let kVK_ANSI_Minus = 10
let kVK_ANSI_C = 11
let kVK_ANSI_A = 12
let kVK_Escape = 13
typealias CGKeyCode = UInt16
enum CGEventType: String { case leftMouseDown, leftMouseUp }
enum CGEventField { case mouseEventClickState, eventSourceUserData }
enum CGMouseButton { case left }
enum CGScrollEventUnit { case pixel }
struct CGEventFlags: OptionSet {
  let rawValue: Int
  static let maskCommand = Self(rawValue: 1)
  static let maskControl = Self(rawValue: 2)
  static let maskShift = Self(rawValue: 4)
}
final class CGEvent {
  var flags: CGEventFlags = []
  var location = CGPoint.zero
  var tag: Int64?
  let name: String
  var unicode = [UniChar]()
  init?(keyboardEventSource: AnyObject?, virtualKey: CGKeyCode, keyDown: Bool) {
    name = keyDown ? "keyDown" : "keyUp"
  }
  init?(
    scrollWheelEvent2Source: AnyObject?, units: CGScrollEventUnit, wheelCount: Int, wheel1: Int32,
    wheel2: Int32, wheel3: Int32
  ) {
    name = "scroll"
  }
  init?(
    mouseEventSource: AnyObject?, mouseType: CGEventType, mouseCursorPosition: CGPoint,
    mouseButton: CGMouseButton
  ) {
    name = mouseType.rawValue
  }
  func setIntegerValueField(_ field: CGEventField, value: Int64) {
    if field == .eventSourceUserData { tag = value }
  }
  func keyboardSetUnicodeString(stringLength: Int, unicodeString: [UniChar]) {
    precondition(unicodeString.count == stringLength)
    unicode = unicodeString
  }
  func postToPid(_ pid: pid_t) {
    precondition(pid == Fixture.pid && tag == Desktop.tag)
    let fixture = Fixture.current
    fixture.events.append(name)
    if !unicode.isEmpty && name == "keyUp" {
      fixture.batches.append(unicode)
      fixture.afterBatch?()
    }
  }
}
