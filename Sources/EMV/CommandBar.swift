import AppKit

private let commandAccent = NSColor(name: nil) { appearance in
  let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  return dark
    ? NSColor(srgbRed: 0.40, green: 0.82, blue: 0.70, alpha: 1)
    : NSColor(srgbRed: 0.08, green: 0.45, blue: 0.36, alpha: 1)
}

/// A nonactivating panel preserves the user's front application. The process is
/// checked again at submit time so a delayed text command cannot jump apps.
@MainActor final class CommandBar: NSPanel, NSWindowDelegate {
  private let field = NSTextField()
  private let appLabel = NSTextField(labelWithString: "")
  private let submitButton = NSButton(title: "", target: nil, action: nil)
  private let safety = NSTextField(labelWithString: "")
  private weak var state: Control?
  private var pid: pid_t = 0

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(state: Control) {
    self.state = state
    super.init(
      contentRect: CGRect(x: 0, y: 0, width: 620, height: 122),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    hasShadow = true
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    backgroundColor = .clear
    isOpaque = false

    let plate = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: 620, height: 122))
    plate.material = .popover
    plate.blendingMode = .withinWindow
    plate.state = .active
    plate.wantsLayer = true
    plate.layer?.cornerRadius = 15
    plate.layer?.masksToBounds = true
    plate.layer?.borderWidth = 0.7
    plate.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
    contentView = plate

    let symbolWell = NSView(frame: NSRect(x: 16, y: 80, width: 28, height: 28))
    symbolWell.wantsLayer = true
    symbolWell.layer?.cornerRadius = 8
    symbolWell.layer?.backgroundColor = commandAccent.withAlphaComponent(0.13).cgColor
    plate.addSubview(symbolWell)
    let symbol = NSImageView(frame: NSRect(x: 6, y: 6, width: 16, height: 16))
    symbol.image = NSImage(systemSymbolName: "command", accessibilityDescription: nil)
    symbol.contentTintColor = commandAccent
    symbolWell.addSubview(symbol)

    let title = NSTextField(labelWithString: "EMV · 提问或指令")
    title.font = .systemFont(ofSize: 12, weight: .semibold)
    title.textColor = .labelColor
    title.frame = NSRect(x: 54, y: 85, width: 160, height: 18)
    plate.addSubview(title)

    appLabel.font = .systemFont(ofSize: 11, weight: .regular)
    appLabel.textColor = .secondaryLabelColor
    appLabel.alignment = .right
    appLabel.lineBreakMode = .byTruncatingMiddle
    appLabel.frame = NSRect(x: 214, y: 85, width: 388, height: 18)
    plate.addSubview(appLabel)

    field.frame = NSRect(x: 16, y: 39, width: 500, height: 32)
    field.controlSize = .large
    field.bezelStyle = .roundedBezel
    field.font = .systemFont(ofSize: 14)
    field.focusRingType = .default
    field.setAccessibilityLabel("EMV 提问或指令")
    field.target = self
    field.action = #selector(submit)
    plate.addSubview(field)

    submitButton.target = self
    submitButton.action = #selector(submit)
    submitButton.frame = NSRect(x: 526, y: 39, width: 78, height: 32)
    submitButton.bezelStyle = .rounded
    submitButton.controlSize = .large
    submitButton.font = .systemFont(ofSize: 13, weight: .medium)
    submitButton.bezelColor = commandAccent
    submitButton.contentTintColor = NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
    }
    plate.addSubview(submitButton)

    safety.font = .systemFont(ofSize: 10)
    safety.textColor = .secondaryLabelColor
    safety.frame = NSRect(x: 18, y: 13, width: 584, height: 16)
    plate.addSubview(safety)
    delegate = self
  }

  func present() {
    if isVisible {
      orderOut(nil)
      return
    }
    guard let app = NSWorkspace.shared.frontmostApplication, let state else { return }
    state.stop(silent: true, clearNumbers: false)
    state.refresh()
    pid = app.processIdentifier
    let willDrive = state.canDrive && state.trusted
    let willOpenApps = !state.trusted && state.canOpenApps
    let mode = willDrive ? "真实执行" : (willOpenApps ? "仅打开或切换应用" : "仅预览")
    let desktopHint = willDrive
      ? "桌面真实执行"
      : (willOpenApps ? "仅打开或切换应用，试试「打开访达」" : "仅预览，不发送桌面事件")
    let appName = app.localizedName ?? app.bundleIdentifier ?? "进程 \(pid)"
    field.stringValue = ""
    field.placeholderString = "提问或下达指令，可指定目标应用"
    // Frontmost app is context, not a locked target; Control owns targeting and confirmation.
    appLabel.stringValue = pid == ProcessInfo.processInfo.processIdentifier
      ? "全局入口 · \(mode)" : "前台：\(appName) · \(mode)"
    submitButton.title = "提交"
    submitButton.setAccessibilityLabel("提交提问或指令")
    let answerMode = state.allowAnswers ? "问答开" : "问答关"
    safety.stringValue = "\(answerMode) · \(desktopHint) · 指令中写明应用名 · Esc 取消"
    center()
    makeKeyAndOrderFront(nil)
    makeFirstResponder(field)
  }

  @objc private func submit() {
    let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    orderOut(nil)
    guard let state, !text.isEmpty else { return }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
      state.stop()
      return
    }
    state.submitRequest(text)
  }

  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
  func windowDidResignKey(_ notification: Notification) { orderOut(nil) }
}
