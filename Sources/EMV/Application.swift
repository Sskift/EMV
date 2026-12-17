import AppKit
import SwiftUI
import VoiceCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let controller = Control()
  var shortcuts: Shortcuts?
  var item: NSStatusItem?
  var panel: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    installMenu()
    controller.observeDesktop()
    controller.loadConfigurationStatus()
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    menu.delegate = self
    item?.menu = menu
    controller.statusChanged = { [weak self] in self?.icon() }
    icon()
    shortcuts = Shortcuts(controller)
    let content = NSHostingView(rootView: Dashboard(c: controller))
    let w = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 740, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    w.title = "EMV"
    w.subtitle = "语音操作与问答"
    w.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
    w.contentMinSize = NSSize(width: 680, height: 620)
    w.tabbingMode = .disallowed
    w.contentView = content
    w.isReleasedWhenClosed = false
    _ = w.setFrameAutosaveName("EMV.MainWindow")
    if !w.setFrameUsingName("EMV.MainWindow") { w.center() }
    panel = w
    controller.mainWindow = w
    if !CommandLine.arguments.contains("--menu-only") { show() }
    // Let the dashboard launch and shortcuts register before allocating
    // the hidden response view. Skip an already active utterance.
    Task { @MainActor [weak self] in
      await Task.yield()
      self?.controller.prepareIdleReply()
    }
  }
  /// A regular app needs the standard responder-chain Edit menu, including
  /// paste for secure settings fields. Panel commands do not become key.
  private func installMenu() {
    let bar = NSMenu()
    func group(_ name: String) -> NSMenu {
      let top = NSMenuItem()
      let menu = NSMenu(title: name)
      bar.addItem(top)
      top.submenu = menu
      return menu
    }
    func item(
      _ menu: NSMenu, _ title: String, _ selector: Selector, _ key: String,
      _ target: AnyObject? = nil, shift: Bool = false
    ) {
      let row = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
      row.target = target
      if shift { row.keyEquivalentModifierMask = [.command, .shift] }
    }
    let app = group("EMV")
    item(app, "关于 EMV", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", NSApp)
    item(app, "设置…", #selector(settings), ",", self)
    app.addItem(.separator())
    item(app, "显示 EMV", #selector(show), "1", self)
    item(app, "停止聆听与操作", #selector(stop), ".", self)
    app.addItem(.separator())
    item(app, "隐藏 EMV", #selector(NSApplication.hide(_:)), "h", NSApp)
    item(app, "退出 EMV", #selector(quit), "q", self)
    let edit = group("编辑")
    item(edit, "撤销", Selector(("undo:")), "z")
    item(edit, "重做", Selector(("redo:")), "z", shift: true)
    edit.addItem(.separator())
    item(edit, "剪切", #selector(NSText.cut(_:)), "x")
    item(edit, "复制", #selector(NSText.copy(_:)), "c")
    item(edit, "粘贴", #selector(NSText.paste(_:)), "v")
    item(edit, "全选", #selector(NSText.selectAll(_:)), "a")
    let windows = group("窗口")
    item(windows, "关闭窗口", #selector(NSWindow.performClose(_:)), "w")
    item(windows, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m")
    item(windows, "缩放", #selector(NSWindow.performZoom(_:)), "")
    item(windows, "显示主窗口", #selector(show), "", self)
    NSApp.mainMenu = bar
    NSApp.windowsMenu = windows
  }
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menuNeedsUpdate(menu)
    return menu
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func icon() {
    let awaiting = controller.awaitingApproval
    let listening = controller.listening
    let symbol = awaiting ? "hand.raised.fill" : listening ? "mic.fill" : "waveform"
    item?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "EMV")
    item?.button?.title = awaiting ? " 待确认" : listening ? " 聆听中" : " EMV"
    item?.button?.imagePosition = .imageLeft
    if awaiting {
      item?.button?.toolTip =
        listening
        ? "EMV 等待操作确认，仍在聆听；按 ⌃⌥Esc 停止"
        : "EMV 等待操作确认；按 ⌃⌥Esc 停止"
    } else {
      item?.button?.toolTip = listening ? "EMV 正在聆听；按 ⌃⌥Esc 停止" : "EMV 语音操作"
    }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    controller.refresh()
    icon()
    menu.removeAllItems()
    let status = NSMenuItem(
      title: controller.awaitingApproval
        ? "等待操作确认"
        : controller.listening
          ? "正在聆听"
          : controller.working
            ? "正在执行"
            : controller.canDrive ? "桌面控制已启用" : controller.canOpenApps ? "仅允许打开或切换应用" : "当前为预览模式",
      action: nil, keyEquivalent: "")
    status.isEnabled = false
    menu.addItem(status)
    menu.addItem(.separator())
    func row(_ text: String, _ selector: Selector) {
      let i = NSMenuItem(title: text, action: selector, keyEquivalent: "")
      i.target = self
      menu.addItem(i)
    }
    row("打开 EMV", #selector(show))
    row("模型与隐私设置…", #selector(settings))
    row("打开练习任务清单", #selector(taskList))
    menu.addItem(.separator())
    row(controller.live ? "停止聆听     ⌃⌥L" : "连续聆听     ⌃⌥L", #selector(live))
    row("提问或指令     ⌃⌥K", #selector(bar))
    row("显示编号     ⌃⌥N", #selector(numbers))
    row("停止操作     ⌃⌥Esc", #selector(stop))
    menu.addItem(.separator())
    row("退出 EMV", #selector(quit))
  }
  @objc func show() {
    if NSApp.isHidden { NSApp.unhide(nil) }
    NSApp.activate(ignoringOtherApps: true)
    guard let panel else { return }
    if panel.isMiniaturized { panel.deminiaturize(nil) }
    if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) {
      panel.center()
    }
    panel.makeKeyAndOrderFront(nil)
  }
  @objc func settings() {
    controller.stop(silent: true)
    controller.showSettings = true
    show()
  }
  @objc func taskList() { controller.openTaskList() }
  @objc func stop() { controller.stop() }
  @objc func bar() { controller.commandBar.present() }
  @objc func numbers() { controller.numbers() }
  @objc func live() {
    if controller.live { controller.stop() } else { controller.start(live: true) }
  }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationWillTerminate(_ note: Notification) {
    controller.stop(silent: true)
    controller.stopObservingDesktop()
  }
}

@main enum EMV {
  @MainActor static func main() {
    let application = NSApplication.shared
    if CommandLine.arguments.count > 1, CommandLine.arguments[1].hasPrefix("--"),
      CommandLine.arguments[1] != "--menu-only"
    {
      Task { @MainActor in
        do {
          try await Probe.run(Array(CommandLine.arguments.dropFirst()))
          exit(EXIT_SUCCESS)
        } catch {
          let message =
            (error as? Problem)?.errorDescription ?? "operation failed: \((error as NSError).code)"
          FileHandle.standardError.write(Data((message + "\n").utf8))
          exit(EXIT_FAILURE)
        }
      }
      application.setActivationPolicy(
        ["--fixture-child", "--buttons-child", "--task-window"].contains(CommandLine.arguments[1])
          ? .regular
          : (CommandLine.arguments[1].hasPrefix("--native-replay")
            || CommandLine.arguments[1] == "--native-dry"
            || ["--named-editor-check", "--named-editor-cold"].contains(CommandLine.arguments[1])
            || WorkflowTrial.Mode(rawValue: CommandLine.arguments[1]) != nil
            ? .accessory : .prohibited))
      application.run()
      return
    }
    application.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  }
}
