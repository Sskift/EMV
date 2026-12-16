import AppKit

/// A separate, disposable accessibility target. It never contacts a service,
/// requests permissions, sends keys or reads any other application's state.
@main @MainActor final class Surface: NSObject, NSApplicationDelegate {
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 540, height: 410),
    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
  private let counter = NSTextField(labelWithString: "0")
  private let status = NSTextField(labelWithString: "等待指令")
  private let field = NSTextField()
  private let scroll = NSScrollView()
  private var value = 0

  static func main() {
    let app = NSApplication.shared
    let delegate = Surface()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationDidFinishLaunching(_ aNotification: Notification) {
    window.title = "EMV · 独立测试窗口"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(srgbRed: 0.05, green: 0.1, blue: 0.12, alpha: 1)
    let title = NSTextField(labelWithString: "桌面操作练习")
    title.frame = NSRect(x: 24, y: 349, width: 350, height: 32)
    title.font = .boldSystemFont(ofSize: 22)
    title.textColor = .systemMint
    status.frame = NSRect(x: 24, y: 319, width: 480, height: 24)
    status.textColor = .secondaryLabelColor
    counter.frame = NSRect(x: 388, y: 339, width: 126, height: 48)
    counter.font = .monospacedDigitSystemFont(ofSize: 34, weight: .semibold)
    counter.textColor = .systemMint
    counter.alignment = .right
    for element in [title, status, counter] { window.contentView?.addSubview(element) }

    for (i, label) in ["增加计数", "还原", "提交示例"].enumerated() {
      let b = NSButton(title: label, target: self, action: #selector(activate))
      b.tag = i
      b.controlSize = .large
      b.bezelStyle = .rounded
      b.frame = NSRect(x: 18 + i * 168, y: 266, width: 164, height: 44)
      window.contentView?.addSubview(b)
    }
    field.frame = NSRect(x: 24, y: 217, width: 492, height: 32)
    field.controlSize = .large
    field.placeholderString = "练习输入框"
    field.setAccessibilityLabel("练习输入框")
    field.font = .systemFont(ofSize: 15)
    window.contentView?.addSubview(field)
    scroll.frame = NSRect(x: 24, y: 60, width: 492, height: 135)
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 452, height: 1080))
    let hints = [
      "按 ⌃⌥K，输入「点击增加计数」。", "输入「指向还原」，计数不应变化。",
      "说「点击练习输入框」后再说「输入 EMV」。", "将指针放在列表中，再说「向下滚动」。",
      "「点击提交示例」应该要求确认。", "点击提交示例只会在这里显示一行文字。",
    ]
    for i in 0..<30 {
      let line = NSTextField(
        labelWithString: String(format: "%02d    %@", i + 1, hints[i % hints.count]))
      line.frame = NSRect(x: 14, y: 1050 - i * 35, width: 440, height: 24)
      content.addSubview(line)
    }
    scroll.documentView = content
    scroll.contentView.scroll(
      to: NSPoint(x: 0, y: content.frame.height - scroll.contentView.bounds.height))
    scroll.reflectScrolledClipView(scroll.contentView)
    window.contentView?.addSubview(scroll)
    let note = NSTextField(labelWithString: "所有按钮仅修改本窗口，关闭后清除，不会对外提交。")
    note.frame = NSRect(x: 24, y: 18, width: 492, height: 24)
    note.textColor = .secondaryLabelColor
    window.contentView?.addSubview(note)
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeFirstResponder(nil)
  }
  @objc private func activate(_ b: NSButton) {
    switch b.tag {
    case 0: value += 1
    case 1:
      value = 0
      field.stringValue = ""
    default: break
    }
    counter.stringValue = String(value)
    status.stringValue = "已收到「" + b.title + "」"
  }
}
