import AppKit

/// Disposable target process. No EMV dependency, permissions, event injection,
/// network or access to other applications. Only the optional receipts build
/// creates a private, write-only log of this process's own close callbacks.
/// Each window has one icon button with no accessibility label, on purpose.
@main @MainActor final class WindowPair: NSObject, NSApplicationDelegate {
  private var windows = [NSWindow]()
  private var counts = [0, 0]
  private var receipts = [NSTextField]()

  #if PAIR_RECEIPTS
    private let journal = PairJournal { NSApp.terminate(nil) }
  #endif

  static func main() {
    let app = NSApplication.shared
    let delegate = WindowPair()
    #if PAIR_RECEIPTS
      guard delegate.journal != nil else { exit(EXIT_FAILURE) }
    #endif
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    #if PAIR_RECEIPTS
      false
    #else
      true
    #endif
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    for (index, name) in ["晴天", "晴天归档"].enumerated() {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 324, height: 154),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
      window.title = name
      window.isReleasedWhenClosed = false
      let receipt = NSTextField(labelWithString: "\(name) · 已收到 0 次点击")
      receipt.frame = NSRect(x: 24, y: 96, width: 278, height: 27)
      receipt.font = .systemFont(ofSize: 16, weight: .medium)
      window.contentView?.addSubview(receipt)
      let button = NSButton(title: "", target: self, action: #selector(receive))
      button.image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 14, height: 14)).fill()
        return true
      }
      button.imagePosition = .imageOnly
      button.bezelStyle = .regularSquare
      button.frame = NSRect(x: 24, y: 26, width: 64, height: 50)
      button.tag = index
      window.contentView?.addSubview(button)
      #if PAIR_RECEIPTS
        journal?.watch(window, index: index)
      #endif
      windows.append(window)
      receipts.append(receipt)
      window.center()
      if let screen = window.screen, screen.visibleFrame.width > 720 {
        let delta: CGFloat = index == 0 ? -174 : 174
        window.setFrameOrigin(NSPoint(x: window.frame.minX + delta, y: window.frame.minY))
      }
      window.makeKeyAndOrderFront(nil)
    }
    NSApp.activate()
  }

  @objc private func receive(_ sender: NSButton) {
    let index = sender.tag
    guard windows.indices.contains(index), sender.window === windows[index] else { return }
    counts[index] += 1
    receipts[index].stringValue = "\(windows[index].title) · 已收到 \(counts[index]) 次点击"
  }
}
