import AppKit
import VoiceCore

/// A separate AppKit process. Buttons change a real local task-list filter or
/// counter, never files, accounts or other applications. Also used for replay.
@MainActor final class ButtonLab: NSObject, NSWindowDelegate {
  static let counterNames = ["增加", "减少", "重置"]
  static let filterNames = ["全部", "今天", "已加星标", "未完成", "已完成"]
  static let names = counterNames + filterNames
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 630, height: 434),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
  private let count = NSTextField(labelWithString: "0")
  private let heading = NSTextField(labelWithString: "全部任务")
  private let list = NSTextField(wrappingLabelWithString: "")
  private let sample = [
    ("整理访谈记录", "今天", true, false),
    ("核对产品原型", "今天", false, true),
    ("预约会议室", "明天", false, false),
    ("准备演示文稿", "周五", true, true),
  ]
  private var filters = [NSButton]()
  static let detailTitle = "查看详情"
  private lazy var details = NSButton(title: Self.detailTitle, target: self, action: #selector(hit))
  private var selected = 0
  private var visible = [(String, String, Bool, Bool)]()
  private var value = 0
  private var serial = 0
  private var interactive = false

  static func run(interactive: Bool = false) async throws {
    let lab = ButtonLab()
    lab.interactive = interactive
    lab.show()
    while lab.window.isVisible && interactive {
      try await Task.sleep(for: .milliseconds(500))
    }
    if !interactive { try await Task.sleep(for: .seconds(120)) }
    withExtendedLifetime(lab) {}
  }
  func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
  func show() {
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.title = interactive ? "EMV · 任务清单练习" : "EMV · 实时音频回放"
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(srgbRed: 0.05, green: 0.1, blue: 0.12, alpha: 1)
    let note = NSTextField(
      labelWithString: interactive
        ? "练习清单   /   开启桌面控制后直接执行 · 试试「点击今天」" : "任务清单   /   合成回放 · 没有开启麦克风")
    note.frame = NSRect(x: 26, y: 374, width: 566, height: 34)
    note.font = .systemFont(ofSize: 19, weight: .semibold)
    note.textColor = .systemMint
    heading.frame = NSRect(x: 26, y: 274, width: 414, height: 23)
    heading.font = .systemFont(ofSize: 15, weight: .semibold)
    list.frame = NSRect(x: 26, y: 113, width: 568, height: 148)
    list.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
    list.textColor = .secondaryLabelColor
    let footer = NSTextField(labelWithString: "计数器")
    footer.textColor = .secondaryLabelColor
    footer.frame = NSRect(x: 26, y: 67, width: 86, height: 23)
    count.frame = NSRect(x: 26, y: 24, width: 124, height: 38)
    count.font = .monospacedDigitSystemFont(ofSize: 27, weight: .bold)
    count.textColor = .systemMint
    for v in [note, heading, list, footer, count] { window.contentView?.addSubview(v) }
    for (i, name) in Self.names.enumerated() {
      let b = NSButton(title: name, target: self, action: #selector(hit))
      b.tag = i
      b.bezelStyle = .rounded
      b.controlSize = .large
      if i < 3 {
        b.frame = NSRect(x: 156 + 151 * i, y: 30, width: 148, height: 48)
      } else {
        b.frame = NSRect(x: 18 + (i - 3) * 119, y: 312, width: 118, height: 46)
        filters.append(b)
      }
      window.contentView?.addSubview(b)
    }
    if interactive || ProcessInfo.processInfo.environment["EMV_TEST_TWO_STEP"] == "1" {
      details.frame = NSRect(x: 468, y: 265, width: 132, height: 36)
      details.bezelStyle = .rounded
      details.isEnabled = false
      window.contentView?.addSubview(details)
    }
    filter(0)
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  private func filter(_ index: Int) {
    for (i, b) in filters.enumerated() { b.bezelColor = index == i ? .systemTeal : nil }
    let rows = sample.filter { item in
      switch index {
      case 1: return item.1 == "今天"
      case 2: return item.2
      case 3: return !item.3
      case 4: return item.3
      default: return true
      }
    }
    selected = index
    visible = rows
    heading.stringValue = Self.filterNames[index] + "  ·  " + String(rows.count) + " 项"
    list.stringValue = rows.map { item in
      (item.3 ? "✓  " : "○  ") + item.0 + "      " + item.1 + (item.2 ? "     ★" : "")
    }.joined(separator: "\n\n")
  }
  @objc private func hit(_ b: NSButton) {
    let received = Latency.now()
    serial += 1
    if b === details {
      guard details.isEnabled, let item = visible.first else { return }
      let name = Self.filterNames[selected]
      heading.stringValue = name + "  ·  首项详情"
      list.stringValue = [
        item.0, "到期日    " + item.1,
        (item.2 ? "★ 已加星标" : "☆ 无星标") + "     " + (item.3 ? "已完成" : "未完成"),
      ].joined(separator: "\n\n")
      details.isEnabled = false
      window.displayIfNeeded()
      if !interactive {
        print(serial, b.title, received, Latency.now(), name)
        fflush(stdout)
      }
      return
    } else if b.tag >= 3 {
      filter(b.tag - 3)
      if details.superview != nil { details.isEnabled = !visible.isEmpty }
    } else {
      value = b.tag == 0 ? value + 1 : b.tag == 1 ? max(0, value - 1) : 0
      count.stringValue = String(value)
    }
    if !interactive {
      print(serial, b.title, received)
      fflush(stdout)
    }
  }
}
