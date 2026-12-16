import AppKit
import SwiftUI
import VoiceCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let controller = Control()
  var shortcuts: Shortcuts?
  var item: NSStatusItem?
  var panel: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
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
      contentRect: CGRect(x: 0, y: 0, width: 628, height: 630),
      styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    w.title = "EMV · Everything My Voice"
    w.appearance = NSAppearance(named: .darkAqua)
    w.contentView = content
    w.isReleasedWhenClosed = false
    w.center()
    panel = w
    controller.mainWindow = w
    if !CommandLine.arguments.contains("--menu-only") { show() }
  }
  func icon() {
    item?.button?.image = NSImage(
      systemSymbolName: controller.listening ? "mic.fill" : "waveform",
      accessibilityDescription: "EMV")
    item?.button?.title = controller.listening ? " 录音中" : " EMV"
    item?.button?.imagePosition = .imageLeft
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    controller.refresh()
    menu.removeAllItems()
    func row(_ text: String, _ selector: Selector) {
      let i = NSMenuItem(title: text, action: selector, keyEquivalent: "")
      i.target = self
      menu.addItem(i)
    }
    row("打开 EMV", #selector(show))
    row("模型设置…", #selector(settings))
    row("打开练习任务清单", #selector(taskList))
    menu.addItem(.separator())
    row(controller.live ? "停止聆听     ⌃⌥L" : "连续聆听     ⌃⌥L", #selector(live))
    row("文字指令     ⌃⌥K", #selector(bar))
    row("显示编号     ⌃⌥N", #selector(numbers))
    row("停止操作     ⌃⌥Esc", #selector(stop))
    menu.addItem(.separator())
    row("退出 EMV", #selector(quit))
  }
  @objc func show() {
    NSApp.activate(ignoringOtherApps: true)
    panel?.makeKeyAndOrderFront(nil)
  }
  @objc func settings() {
    controller.stop(silent: true)
    controller.showSettings = true
    show()
  }
  @objc func taskList() {
    controller.stop(silent: true)
    guard let binary = Bundle.main.executableURL else { return }
    let demo = Process()
    demo.executableURL = binary
    demo.arguments = ["--task-window"]
    do { try demo.run() } catch { controller.fail(Problem("无法打开练习任务清单")) }
  }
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
  func applicationWillTerminate(_ note: Notification) { controller.stop(silent: true) }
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
            || CommandLine.arguments[1] == "--native-dry" ? .accessory : .prohibited))
      application.run()
      return
    }
    let delegate = AppDelegate()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
  }
}
