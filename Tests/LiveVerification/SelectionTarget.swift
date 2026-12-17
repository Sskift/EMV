import AppKit

/// Two disposable programs use the identical executable. The only behavioural
/// difference is whether the standard Select All shortcut is registered.
/// Show the field editor's real UTF-16 selection. No key monitor, clipboard,
/// desktop APIs, service or persistent log.
@main @MainActor final class SelectionTarget: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
  private let field = NSTextField()
  private let receipt = NSTextField(labelWithString: "idle")
  private let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 392, height: 124),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)

  static func main() {
    let app = NSApplication.shared
    let delegate = SelectionTarget()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
      ["EMVEditBare", "EMVEditMenu"].contains(name)
    else {
      NSApp.terminate(nil)
      return
    }
    let main = NSMenu()
    func group(_ title: String) -> NSMenu {
      let item = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
      let menu = NSMenu(title: title)
      item.submenu = menu
      return menu
    }
    group(name).addItem(
      withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = group("编辑")
    if name == "EMVEditMenu" {
      edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    }
    NSApp.mainMenu = main
    field.frame = NSRect(x: 18, y: 68, width: 356, height: 28)
    field.placeholderString = "核验输入框"
    field.setAccessibilityLabel("核验输入框")
    field.delegate = self
    receipt.frame = NSRect(x: 18, y: 24, width: 356, height: 24)
    window.title = name
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(field)
    window.contentView?.addSubview(receipt)
    NotificationCenter.default.addObserver(
      self, selector: #selector(selection(_:)),
      name: NSTextView.didChangeSelectionNotification, object: nil)
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    window.makeFirstResponder(field)
    refresh()
  }

  func controlTextDidChange(_ notification: Notification) { refresh() }
  func controlTextDidBeginEditing(_ notification: Notification) { refresh() }
  func controlTextDidEndEditing(_ notification: Notification) { receipt.stringValue = "idle" }

  @objc private func selection(_ notification: Notification) {
    guard let view = notification.object as? NSTextView, view === field.currentEditor() else {
      return
    }
    refresh()
  }

  private func refresh() {
    guard let editor = field.currentEditor() as? NSTextView else { return }
    let r = editor.selectedRange()
    receipt.stringValue = "utf16 \(editor.string.utf16.count)   range \(r.location) \(r.length)"
  }
}
