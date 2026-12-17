import Foundation

/// Fixed responses only. No live business logic, permission checks, discovery,
/// network, screenshot or keyboard API is linked into this test executor.
@MainActor
private final class Fixture: ToolExecutor {
  private let examples: [String: ToolResult]

  init() {
    var samples = [String: ToolResult]()
    for count in [0, 160, 750] {
      let label = String(format: "EMV-%03d", count)
      let rows = (0..<count).map { index in
        let id = String(format: "%03d", index)
        return
          "[\(id)] Button \"示例操作 \(id)\" x=\(100 + 80 * (index % 10)) y=\(100 + 10 * (index / 10)) w=80 h=24"
      }
      let lines = ["State: v1", "Fixture: \(label)"] + rows
      samples[label] = ToolResult(
        text: lines.joined(separator: "\n"),
        structuredContent: [
          "tree": ["fresh_nodes": count, "cached_nodes": 0],
          "capture": false, "screenshot_attached": false,
        ])
    }
    examples = samples
  }

  func call(_ name: String, _ arguments: [String: Any]) async -> ToolResult {
    guard name == "get_app_state", let label = arguments["app"] as? String,
      let result = examples[label], arguments["screenshot"] as? Bool == false,
      arguments["ocr"] as? Bool == false
    else { return ToolResult(text: "Unknown synthetic fixture", isError: true) }
    return result
  }
}

@main
private enum TransportFixture {
  @MainActor
  static func main() {
    // The only client is the isolated parent process. EOF closes the fixture.
    let fixture = MCPServer(executor: Fixture(), browserTools: false)
    fixture.start()
    dispatchMain()
  }
}
