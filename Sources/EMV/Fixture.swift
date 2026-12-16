import AppKit
import VoiceCore

/// A separate, disposable AppKit process for checking AX against real controls.
/// Only a child PID launched by this process can receive a test action.
@MainActor final class Fixture: NSObject {
  static let marker = "EMV Fixture"
  static let label = "EMV 验证按钮"
  let window = NSWindow(
    contentRect: .init(x: 0, y: 0, width: 320, height: 130), styleMask: [.titled],
    backing: .buffered, defer: false)
  let button = NSButton(title: label, target: nil, action: nil)
  let count = NSTextField(labelWithString: "0")
  var hits = 0
  func run() {
    NSApp.setActivationPolicy(.regular)
    window.title = Self.marker
    window.center()
    button.target = self
    button.action = #selector(hit)
    button.frame = .init(x: 30, y: 46, width: 176, height: 32)
    count.frame = .init(x: 225, y: 51, width: 70, height: 24)
    window.contentView?.addSubview(button)
    window.contentView?.addSubview(count)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    Task {
      try? await Task.sleep(for: .seconds(20))
      exit(EXIT_SUCCESS)
    }
  }
  @objc func hit() {
    hits += 1
    count.stringValue = String(hits)
    print(hits, Latency.now())
    fflush(stdout)
  }
  static func test() async throws {
    guard AXIsProcessTrusted() else { throw Problem("此运行宿主尚无辅助功能权限，未发出任何输入") }
    guard let path = Bundle.main.executableURL else { throw Problem("无法定位测试程序") }
    let proc = Process()
    proc.executableURL = path
    proc.arguments = ["--fixture-child"]
    let pipe = Pipe()
    proc.standardOutput = pipe
    try proc.run()
    defer { if proc.isRunning { proc.terminate() } }
    let pid = proc.processIdentifier
    var observed: Scene?
    for _ in 1...60 {
      try await Task.sleep(for: .milliseconds(50))
      guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid else {
        continue
      }
      let scene = Desktop.scan(.front(app))
      if scene.targets.contains(where: { $0.name == label && $0.role == "AXButton" }) {
        observed = scene
        break
      }
    }
    guard let scene = observed, scene.pid == pid, proc.isRunning,
      let target = scene.targets.first(where: { $0.name == label })
    else {
      throw Problem("未定位专用测试控件，未点击")
    }
    var times = [Double]()
    for _ in 0..<12 {
      guard proc.isRunning, scene.pid == pid else { throw Problem("测试窗口已退出") }
      let start = Latency.now()
      guard let action = try Router.route("点击" + label, in: scene.targets),
        action == .click(target.id)
      else { throw Problem("匹配错误") }
      _ = try Desktop.execute(action, scene, point: target.center)
      times.append(start)
    }
    try await Task.sleep(for: .milliseconds(100))
    if proc.isRunning { proc.terminate() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let replies = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
      line.split(separator: " ").last.flatMap { Double($0) }
    }
    guard replies.count == times.count else { throw Problem("控件回执数不匹配") }
    let latencies = zip(replies, times).map { $0 - $1 }
    print(
      String(
        format: "AX fixture: n=%d scan=%.2f p50=%.2f p95=%.2f ms", replies.count, scene.cost,
        Latency.percentile(latencies, 0.5), Latency.percentile(latencies, 0.95)))
  }
}
