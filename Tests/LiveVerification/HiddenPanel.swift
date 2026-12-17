@MainActor extension ReplyPanel {
  func measureHidden(_ mode: String) -> [Double] {
    func now() -> Double { ProcessInfo.processInfo.systemUptime * 1_000 }
    func checkHidden() {
      precondition(
        window?.isVisible != true && !NSApp.isActive && NSApp.activationPolicy() == .prohibited)
    }
    let start = now()
    if mode == "pre" {
      prewarmIfIdle()
      precondition(prewarmSnapshot.window != nil && !prewarmSnapshot.hasTasks)
    }
    let prime = now() - start
    checkHidden()
    let content = "正在切到TextEdit，接下来会核对目标窗口。"
    func once() -> (Double, Double, Double) {
      let t = now()
      model.text = content
      model.phase = .intent
      let panel = prepareWindow()
      let made = now()
      panel.setFrame(CGRect(x: 10, y: 10, width: 380, height: 156), display: true)
      let placed = now()
      panel.contentView?.layoutSubtreeIfNeeded()
      return (made - t, placed - t, now() - t)
    }
    let first = once()
    checkHidden()
    reset()
    let second = once()
    checkHidden()
    return [prime, first.0, first.1, first.2, second.0, second.1, second.2]
  }
}
@main @MainActor enum HiddenFixture {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let m = CommandLine.arguments[1]
    let p = ReplyPanel()
    p.reset()
    print(m, p.measureHidden(m).map { String(format: "%.4f", $0) }.joined(separator: " "))
  }
}
