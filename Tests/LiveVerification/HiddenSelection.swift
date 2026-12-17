import AppKit
import VoiceCore

/// Real AppKit text storage, field editors and accessibility range setters.
/// The process/window lookup and AX transport are stubs from DesktopGuard.
/// No external process, visible window, input events or permission changes.
@main @MainActor private enum HiddenSelection {
  static func main() throws {
    let app = NSApplication.shared
    if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
    precondition(app.activationPolicy() == .prohibited)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 74),
      styleMask: [.titled], backing: .buffered, defer: false)
    let field = NSTextField(frame: NSRect(x: 8, y: 8, width: 350, height: 36))
    window.contentView?.addSubview(field)
    precondition(window.makeFirstResponder(field))
    let fieldEditor = field.currentEditor() as! NSTextView
    let area = NSTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 180))
    let samples = [
      "", "EMV ready", "明天下午三点", "ＡＢＣ", "🙂", "e\u{301}", "👩🏽‍💻",
      "a🚀中😀", "日本語と中文", "من اليمين", "abc\u{200f}123", String(repeating: "测试", count: 1024),
    ]
    var trials = 0
    for (role, editor) in [("AXTextField", fieldEditor), ("AXTextArea", area)] {
      for text in samples + (role == "AXTextArea" ? ["行一\n行二\n行三"] : []) {
        editor.string = text
        let n = text.utf16.count
        editor.setSelectedRange(NSRange(location: n, length: 0))
        let f = Fixture.reset()
        f.fieldB["AXRole"] = role as NSString
        var writes = 0
        f.onSelectionRead = { [unowned f] in
          f.fieldB["AXNumberOfCharacters"] = NSNumber(
            value: editor.accessibilityNumberOfCharacters())
          f.fieldB["AXSelectedTextRange"] = NSValue(range: editor.accessibilitySelectedTextRange())
        }
        f.onSelectionWrite = { range in
          writes += 1
          editor.setAccessibilitySelectedTextRange(range)
        }
        f.inspectRead = { keys in
          precondition(!keys.contains("AXValue") && !keys.contains("AXSelectedText"))
        }
        let result = try Desktop.execute(.key(.selectAll), f.scene, point: .zero)
        precondition(result.selection == (n > 0 ? .verified : .empty))
        precondition((result.sent != nil) == (n > 0))
        precondition(editor.selectedRange() == NSRange(location: 0, length: n))
        precondition(editor.string == text)
        let unchanged = try Desktop.execute(.key(.selectAll), f.scene, point: .zero)
        precondition(unchanged.sent == nil)
        precondition(unchanged.selection == (n > 0 ? .alreadySelected : .empty))
        precondition(writes == (n > 0 ? 1 : 0) && writes == f.events.count)
        if n > 0 {
          precondition(unchanged.pin != nil && result.pin != nil)
          f.onTextWrite = { text in editor.setAccessibilitySelectedText(text) }
          let replacement = try Desktop.execute(
            .type("OK"), f.scene, point: .zero, afterSelection: result.pin)
          precondition(replacement.route == "AXSelectedText" && replacement.sent != nil)
          precondition(editor.string == "OK" && f.events.count == 2)
        } else {
          precondition(result.pin == nil && unchanged.pin == nil && f.events.isEmpty)
        }
        trials += 1
      }
    }
    precondition(app.windows.allSatisfy { !$0.isVisible })
    print(
      "PASS \(trials) offscreen AppKit editor states, independent selections, idempotence and replacement"
    )
  }
}
