import AppKit

/// A nonactivating panel preserves the user's front application. The process is
/// checked again at submit time so a delayed text command cannot jump apps.
@MainActor final class CommandBar: NSPanel, NSWindowDelegate {
  private let field = NSTextField()
  private weak var state: Control?
  private var pid: pid_t = 0
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  init(state: Control) {
    self.state = state
    super.init(
      contentRect: CGRect(x: 0, y: 0, width: 540, height: 76),
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isReleasedWhenClosed = false
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    level = .floating
    hidesOnDeactivate = false
    appearance = NSAppearance(named: .darkAqua)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    backgroundColor = NSColor(srgbRed: 0.07, green: 0.11, blue: 0.14, alpha: 1)
    let title = NSTextField(labelWithString: "EMV")
    title.font = .boldSystemFont(ofSize: 16)
    title.textColor = .systemMint
    title.frame = NSRect(x: 14, y: 27, width: 52, height: 22)
    contentView?.addSubview(title)
    field.frame = NSRect(x: 68, y: 23, width: 452, height: 30)
    field.controlSize = .large
    field.font = .systemFont(ofSize: 16)
    field.setAccessibilityLabel("EMV 文字指令")
    field.target = self
    field.action = #selector(submit)
    contentView?.addSubview(field)
    delegate = self
  }
  func present() {
    if isVisible {
      orderOut(nil)
      return
    }
    guard let app = NSWorkspace.shared.frontmostApplication, let state else { return }
    state.stop(silent: true, clearNumbers: false)
    pid = app.processIdentifier
    field.stringValue = ""
    field.placeholderString = "\(app.localizedName ?? "当前应用") · 输入指令，回车执行，Esc 取消"
    center()
    makeKeyAndOrderFront(nil)
    makeFirstResponder(field)
  }
  @objc private func submit() {
    let text = field.stringValue
    orderOut(nil)
    guard let state, !text.isEmpty else { return }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      state.stop()
      return
    }
    state.typed(text, lab: pid == ProcessInfo.processInfo.processIdentifier)
  }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
  func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
}
