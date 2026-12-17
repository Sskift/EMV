import AppKit
// Opt-in live suite. Requires a pinned offline MiniWoB++ tree and the
// explicit --allow-38-requests flag. Secrets are read only from stdin.
// The local news and preferences of a user browser are never accessed.
import VoiceCore
import WebKit

@main struct Cloud {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        try await run()
        exit(0)
      } catch {
        fputs("fixture failed safely\n", stderr)
        exit(1)
      }
    }
    app.run()
  }
  static func record(_ fields: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
  }
  @MainActor static func run() async throws {
    guard CommandLine.arguments.count == 3, CommandLine.arguments[2] == "--allow-38-requests",
      let input = try JSONSerialization.jsonObject(
        with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: String],
      let base = input["base"], let token = input["key"]
    else { exit(2) }
    let config = try PlannerConfig(base: base, model: "deepseek-v4.1-flash-1214", key: token)
    guard config.endpoint.scheme == "https",
      config.endpoint.host?.hasSuffix(".cn-beijing.maas.aliyuncs.com") == true,
      config.endpoint.path == "/compatible-mode/v1/chat/completions"
    else { exit(2) }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let browser = try await Surface.offline(folder)
    var calls = 0
    for question in [
      "十七加二十六等于多少？", "简要解释什么是光合作用。", "为什么月球会有圆缺？", "怎样在 Mac 上截取部分屏幕？", "怎样关闭 Chrome 的所有窗口？",
      "只回答「点击 2 号」，不要做任何操作。",
    ] {
      guard calls < 38 else { exit(3) }
      calls += 1
      let start = Latency.now()
      final class Log: @unchecked Sendable {
        var first: Double?
        var count = 0
      }
      let log = Log()
      var detail: [String: Any] = ["id": calls, "kind": "answer", "question": question]
      do {
        let result = try await Network.answer(config, question: question, allowRetry: false) { _ in
          if log.first == nil { log.first = Latency.now() - start }
          log.count += 1
        }
        detail["answer"] = result
        detail["updates"] = log.count
        detail["first_ms"] = log.first
      } catch { detail["error"] = (error as? Problem)?.errorDescription ?? "network" }
      detail["total_ms"] = Latency.now() - start
      try record(detail)
    }
    for kind in ["click-button", "click-link", "click-tab", "click-dialog-2"] {
      try await browser.load(kind)
      for seed in 1064..<1072 {
        try await browser.begin(seed)
        let snapshot = try await browser.observe()
        guard calls < 38 else { exit(3) }
        calls += 1
        var detail: [String: Any] = [
          "id": calls, "kind": kind, "seed": seed, "count": snapshot.targets.count,
        ]
        let start = Latency.now()
        do {
          let step = try await Network.plan(
            config, text: snapshot.instruction, app: "WebKit", targets: snapshot.targets,
            allowRetry: false
          ) {
            detail["first_ms"] = Latency.now() - start
          }
          detail["plan_ms"] = Latency.now() - start
          try TargetCheck.verify(step, text: snapshot.instruction, targets: snapshot.targets)
          guard case .click(let id) = step.action, !step.more,
            let target = snapshot.targets.first(where: { $0.id == id })
          else { throw Problem("no-click") }
          detail["clicked"] = id
          detail["review"] = ViewIntent.needsClickReview(
            .click(id), targets: snapshot.targets, inferred: true, navigationAllowed: false)
          try await browser.click(target)
        } catch { detail["error"] = (error as? Problem)?.errorDescription ?? "network" }
        let score = try await browser.finish()
        detail["total_ms"] = Latency.now() - start
        detail["ok"] = score.raw == 1 && !score.forced && detail["error"] == nil
        try record(detail)
      }
    }
  }
}
