import AppKit
import ApplicationServices

/// Inspect this process's own AppKit objects only. No AX client queries,
/// focus changes, visible windows, event posting or permission prompts.
@MainActor
enum WindowRoleChecks {
  static func run() {
    func classify(
      _ subrole: String?, _ modal: Bool?, role: String = "AXWindow",
      focused: Bool = false, main: Bool = false
    ) -> WindowRole {
      WindowRole.classify(
        role: role, subrole: subrole, modal: modal, focused: focused, main: main)
    }

    // NSLocalWindowSharingWindow can be listed beside a normal window.
    // A nonmodal helper must neither veto the target nor join close-all.
    let roles = [
      classify("AXDialog", false),
      classify("AXStandardWindow", false, focused: true, main: true),
    ]
    precondition(roles == [.auxiliary, .standard])
    precondition(classify(nil, nil) == .standard)
    precondition(classify("AXFloatingWindow", false) == .auxiliary)
    precondition(classify("AXUnknown", nil, focused: true) == .auxiliary)
    precondition(classify(nil, false, role: "AXDrawer") == .auxiliary)
    precondition(classify("AXDialog", false, role: "AXGroup") == .blocking)
    precondition(classify("AXFloatingWindow", true) == .blocking)
    precondition(classify("AXDialog", false, role: "AXSheet") == .blocking)
    // In the live fixture, the same nonresizable NSWindow reported a
    // different subrole after miniaturization. A sharing panel did not.
    for focused in [false, true] {
      for main in [false, true] {
        for modal: Bool? in [true, false, nil] {
          let result = WindowRole.classify(
            role: "AXWindow", subrole: "AXDialog", modal: modal, focused: focused,
            main: main, minimized: true)
          precondition(
            result == (!focused && !main && modal == false ? .minimizedDialog : .blocking))
        }
      }
    }
    precondition(
      WindowRole.classify(
        role: "AXWindow", subrole: "AXSystemDialog", modal: false, focused: false,
        main: false, minimized: true) == .blocking)

    // A missing AXModal value cannot establish that a dialog is nonmodal.
    var error = AXError.noValue
    let missing = AXValueCreate(.axError, &error)! as AnyObject
    precondition(missing as? Bool == nil)
    for focused in [false, true] {
      for main in [false, true] {
        for modal in [false, true, missing as? Bool] {
          let expected: WindowRole = modal == false && !focused && !main ? .auxiliary : .blocking
          precondition(classify("AXDialog", modal, focused: focused, main: main) == expected)
          precondition(classify("AXSystemDialog", modal, focused: focused, main: main) == .blocking)
          precondition(
            classify(nil, modal, role: "AXSheet", focused: focused, main: main) == .blocking)
          let normal: WindowRole = modal == true ? .blocking : .standard
          precondition(classify("AXStandardWindow", modal, focused: focused, main: main) == normal)
        }
      }
    }
    print("PASS window roles, missing AXModal, focus/main flags and blocking sheets")
    // AXWindows and AXFocusedWindow can return distinct references to one
    // element. Test Swift equality and lookup using our own process handles.
    let listed = AXUIElementCreateApplication(getpid())
    let focused = AXUIElementCreateApplication(getpid())
    precondition(CFEqual(listed, focused) && Set([listed]).contains(focused))
    let snapshot = WindowSnapshot(
      items: [ManagedWindow(id: listed, title: "Example")], focused: focused)
    precondition(snapshot.find(snapshot.focused)?.id == listed)
    checkAppKitPair()
  }

  // Never-shown NSWindows normally cannot become main. Model the capability
  // of a document window without actually showing or activating it.
  private final class DocumentWindow: NSWindow {
    override var canBecomeMain: Bool { true }
  }

  private static func checkAppKitPair() {
    guard
      NSApplication.shared.activationPolicy() == .prohibited
        || NSApplication.shared.setActivationPolicy(.prohibited)
    else {
      print("SKIP hidden window roles: test host could not suppress activation")
      return
    }
    let rect = NSRect(x: 0, y: 0, width: 240, height: 150)
    let document = DocumentWindow(
      contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    let panel = NSPanel(
      contentRect: rect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let windows: [NSWindow] = [panel, document]
    defer { for window in windows { window.close() } }
    let roles = windows.map { window in
      window.isReleasedWhenClosed = false
      precondition(!window.isVisible && !window.isAccessibilityModal())
      return WindowRole.classify(
        role: window.accessibilityRole()?.rawValue ?? "",
        subrole: window.accessibilitySubrole()?.rawValue,
        modal: window.isAccessibilityModal(), focused: window.isAccessibilityFocused(),
        main: window.isAccessibilityMain())
    }
    precondition(roles == [.auxiliary, .standard])
    print("PASS hidden AppKit panel beside a document, only the document is actionable")
  }
}
